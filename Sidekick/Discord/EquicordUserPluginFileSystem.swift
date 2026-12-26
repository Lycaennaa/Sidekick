import Darwin
import Foundation

nonisolated enum EquicordUserPluginFileSystem {
    struct DirectoryIdentity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
    }

    private struct RemovalFrame {
        let name: String
        let parentDescriptor: Int32
        let stream: UnsafeMutablePointer<DIR>
        let identity: DirectoryIdentity
    }

    static func openDirectory(
        at url: URL,
        createIntermediateDirectories: Bool = false,
        mode: mode_t = mode_t(0o755)
    ) throws -> Int32 {
        let path = url.standardizedFileURL.path
        guard path.hasPrefix("/"), !path.contains("\0") else {
            throw EquicordUserPluginStoreError.unsafePath(url.path)
        }

        var descriptor = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { throw currentPOSIXError() }

        for component in path.split(separator: "/") {
            let name = String(component)
            var nextDescriptor = name.withCString {
                openat(descriptor, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            if nextDescriptor < 0, errno == ENOENT, createIntermediateDirectories {
                let createResult = name.withCString { mkdirat(descriptor, $0, mode) }
                if createResult != 0, errno != EEXIST {
                    let error = currentPOSIXError()
                    close(descriptor)
                    throw error
                }
                nextDescriptor = name.withCString {
                    openat(descriptor, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                }
            }

            let errorCode = errno
            close(descriptor)
            guard nextDescriptor >= 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errorCode) ?? .EIO)
            }
            descriptor = nextDescriptor
        }
        return descriptor
    }
    static func openDirectoryIfPresent(at url: URL) throws -> Int32? {
        do {
            return try openDirectory(at: url)
        } catch let error as POSIXError where error.code == .ENOENT {
            return nil
        }
    }

    static func openDirectory(named name: String, relativeTo parentDescriptor: Int32) throws -> Int32 {
        guard isSinglePathComponent(name) else {
            throw EquicordUserPluginStoreError.unsafePath(name)
        }
        let descriptor = name.withCString {
            openat(parentDescriptor, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { throw currentPOSIXError() }
        return descriptor
    }

    static func createDirectory(
        named name: String,
        under parentDescriptor: Int32,
        mode: mode_t = mode_t(0o700)
    ) throws {
        guard isSinglePathComponent(name) else {
            throw EquicordUserPluginStoreError.unsafePath(name)
        }
        guard name.withCString({ mkdirat(parentDescriptor, $0, mode) }) == 0 else {
            throw currentPOSIXError()
        }
    }

    static func directoryIdentity(at url: URL) throws -> DirectoryIdentity {
        let descriptor = try openDirectory(at: url)
        defer { close(descriptor) }
        return try directoryIdentity(of: descriptor)
    }

    static func directoryIdentity(of descriptor: Int32) throws -> DirectoryIdentity {
        var info = stat()
        guard fstat(descriptor, &info) == 0,
              info.st_mode & S_IFMT == S_IFDIR else {
            throw currentPOSIXError()
        }
        return DirectoryIdentity(device: info.st_dev, inode: info.st_ino)
    }

    static func entryInfo(named name: String, in parentDescriptor: Int32) throws -> stat? {
        guard isSinglePathComponent(name) else {
            throw EquicordUserPluginStoreError.unsafePath(name)
        }
        var info = stat()
        let result = name.withCString {
            fstatat(parentDescriptor, $0, &info, AT_SYMLINK_NOFOLLOW)
        }
        if result == 0 { return info }
        if errno == ENOENT { return nil }
        throw currentPOSIXError()
    }

    private static func openDirectoryStream(in directoryDescriptor: Int32) throws -> UnsafeMutablePointer<DIR> {
        let streamDescriptor = openat(
            directoryDescriptor,
            ".",
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        )
        guard streamDescriptor >= 0 else { throw currentPOSIXError() }
        guard let stream = fdopendir(streamDescriptor) else {
            let error = currentPOSIXError()
            close(streamDescriptor)
            throw error
        }
        return stream
    }

    static func hasEntryPoint(in directoryURL: URL) -> Bool {
        ["index.ts", "index.tsx"].contains {
            fileType(at: directoryURL.appendingPathComponent($0)) == S_IFREG
        }
    }

    static func fileType(at url: URL) -> mode_t? {
        guard let info = fileInfo(at: url) else { return nil }
        return info.st_mode & S_IFMT
    }

    static func fileInfo(at url: URL) -> stat? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return info
    }

    static func containsPath(_ parent: String, _ child: String) -> Bool {
        child.hasPrefix(parent.hasSuffix("/") ? parent : parent + "/")
    }

    static func enumerateChildren(
        in directoryDescriptor: Int32,
        visit: (String, stat) throws -> Void
    ) throws {
        let stream = try openDirectoryStream(in: directoryDescriptor)
        defer { closedir(stream) }

        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw currentPOSIXError() }
                return
            }
            let childName = withUnsafePointer(to: entry.pointee.d_name) { namePointer in
                namePointer.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) {
                    String(validatingCString: $0)
                }
            }
            guard let childName else {
                throw EquicordUserPluginStoreError.unsafePath("directory entry")
            }
            if childName == "." || childName == ".." { continue }

            var info = stat()
            let result = childName.withCString {
                fstatat(directoryDescriptor, $0, &info, AT_SYMLINK_NOFOLLOW)
            }
            guard result == 0 else { throw currentPOSIXError() }
            try visit(childName, info)
        }
    }

    static func directoryNames(
        in directoryDescriptor: Int32,
        pathForErrors: String,
        maximumEntries: Int = EquicordUserPluginScanner.maximumEntriesPerPlugin
    ) throws -> [String] {
        var names = [String]()
        var visitedEntries = 0
        try enumerateChildren(in: directoryDescriptor) { name, info in
            guard visitedEntries < maximumEntries else {
                throw EquicordUserPluginStoreError.scanLimitExceeded(pathForErrors)
            }
            visitedEntries += 1
            guard !name.hasPrefix("."), info.st_mode & S_IFMT == S_IFDIR else { return }
            names.append(name)
        }
        return names
    }

    static func moveEntry(
        named sourceName: String,
        from sourceParentDescriptor: Int32,
        to destinationName: String,
        in destinationParentDescriptor: Int32
    ) throws {
        guard isSinglePathComponent(sourceName), isSinglePathComponent(destinationName) else {
            throw EquicordUserPluginStoreError.unsafePath(sourceName)
        }
        let result = sourceName.withCString { sourceCString in
            destinationName.withCString { destinationCString in
                renameatx_np(
                    sourceParentDescriptor,
                    sourceCString,
                    destinationParentDescriptor,
                    destinationCString,
                    UInt32(RENAME_EXCL)
                )
            }
        }
        guard result == 0 else { throw currentPOSIXError() }
    }

    @discardableResult
    static func removeEntry(parentDescriptor: Int32, name: String) throws -> Bool {
        guard isSinglePathComponent(name) else {
            throw EquicordUserPluginStoreError.invalidPluginName
        }
        guard let initialInfo = try entryInfo(named: name, in: parentDescriptor) else {
            return false
        }

        guard initialInfo.st_mode & S_IFMT == S_IFDIR else {
            let result = name.withCString { unlinkat(parentDescriptor, $0, 0) }
            if result == 0 || errno == ENOENT { return true }
            throw currentPOSIXError()
        }

        let rootDescriptor = try openDirectory(named: name, relativeTo: parentDescriptor)
        let rootIdentity = DirectoryIdentity(device: initialInfo.st_dev, inode: initialInfo.st_ino)
        guard try directoryIdentity(of: rootDescriptor) == rootIdentity else {
            close(rootDescriptor)
            throw EquicordUserPluginStoreError.unsafePath(name)
        }
        let rootStream: UnsafeMutablePointer<DIR>
        do {
            rootStream = try openDirectoryStream(in: rootDescriptor)
        } catch {
            close(rootDescriptor)
            throw error
        }
        close(rootDescriptor)

        var pending = [RemovalFrame(
            name: name,
            parentDescriptor: parentDescriptor,
            stream: rootStream,
            identity: rootIdentity
        )]
        defer {
            for frame in pending {
                closedir(frame.stream)
            }
        }

        while let frame = pending.last {
            let frameDescriptor = dirfd(frame.stream)
            errno = 0
            guard let entry = readdir(frame.stream) else {
                let readError = errno
                let finished = pending.removeLast()
                closedir(finished.stream)
                if readError != 0 {
                    throw POSIXError(POSIXErrorCode(rawValue: readError) ?? .EIO)
                }

                guard let currentInfo = try entryInfo(named: finished.name, in: finished.parentDescriptor) else {
                    continue
                }
                guard DirectoryIdentity(device: currentInfo.st_dev, inode: currentInfo.st_ino) == finished.identity else {
                    throw EquicordUserPluginStoreError.unsafePath(finished.name)
                }
                let result = finished.name.withCString {
                    unlinkat(finished.parentDescriptor, $0, AT_REMOVEDIR)
                }
                if result != 0, errno != ENOENT { throw currentPOSIXError() }
                continue
            }

            let childName = withUnsafePointer(to: entry.pointee.d_name) { namePointer in
                namePointer.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) {
                    String(validatingCString: $0)
                }
            }
            guard let childName else {
                throw EquicordUserPluginStoreError.unsafePath(frame.name)
            }
            if childName == "." || childName == ".." { continue }
            guard let childInfo = try entryInfo(named: childName, in: frameDescriptor) else {
                continue
            }

            if childInfo.st_mode & S_IFMT == S_IFDIR {
                let childDescriptor = try openDirectory(named: childName, relativeTo: frameDescriptor)
                let childIdentity = DirectoryIdentity(device: childInfo.st_dev, inode: childInfo.st_ino)
                guard try directoryIdentity(of: childDescriptor) == childIdentity else {
                    close(childDescriptor)
                    throw EquicordUserPluginStoreError.unsafePath(childName)
                }
                do {
                    let childStream = try openDirectoryStream(in: childDescriptor)
                    close(childDescriptor)
                    pending.append(RemovalFrame(
                        name: childName,
                        parentDescriptor: frameDescriptor,
                        stream: childStream,
                        identity: childIdentity
                    ))
                } catch {
                    close(childDescriptor)
                    throw error
                }
            } else {
                let result = childName.withCString {
                    unlinkat(frameDescriptor, $0, 0)
                }
                if result != 0, errno != ENOENT { throw currentPOSIXError() }
            }
        }
        return true
    }

    static func removeEntry(atParent parentURL: URL, named name: String) throws -> Bool {
        let parentDescriptor = try openDirectory(at: parentURL)
        defer { close(parentDescriptor) }
        return try removeEntry(parentDescriptor: parentDescriptor, name: name)
    }

    static func isSinglePathComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    static func currentPOSIXError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
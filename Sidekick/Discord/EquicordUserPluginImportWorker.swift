import Darwin
import Foundation

nonisolated enum EquicordUserPluginImportWorker {
    typealias DirectoryIdentity = EquicordUserPluginFileSystem.DirectoryIdentity

    private struct Snapshot {
        let identity: DirectoryIdentity
        let fileType: mode_t
        let permissions: mode_t
        let size: Int64
        let modifiedSeconds: Int64
        let modifiedNanoseconds: Int64
        let changedSeconds: Int64
        let changedNanoseconds: Int64

        init(_ info: stat) {
            identity = DirectoryIdentity(device: info.st_dev, inode: info.st_ino)
            fileType = info.st_mode & S_IFMT
            permissions = info.st_mode & mode_t(0o777)
            size = Int64(info.st_size)
            modifiedSeconds = Int64(info.st_mtimespec.tv_sec)
            modifiedNanoseconds = Int64(info.st_mtimespec.tv_nsec)
            changedSeconds = Int64(info.st_ctimespec.tv_sec)
            changedNanoseconds = Int64(info.st_ctimespec.tv_nsec)
        }

        func matches(_ info: stat) -> Bool {
            identity == DirectoryIdentity(device: info.st_dev, inode: info.st_ino)
                && fileType == info.st_mode & S_IFMT
                && size == Int64(info.st_size)
                && modifiedSeconds == Int64(info.st_mtimespec.tv_sec)
                && modifiedNanoseconds == Int64(info.st_mtimespec.tv_nsec)
                && changedSeconds == Int64(info.st_ctimespec.tv_sec)
                && changedNanoseconds == Int64(info.st_ctimespec.tv_nsec)
        }
    }

    private struct Entry {
        let relativePath: String
        let snapshot: Snapshot
    }

    private struct PendingDirectory {
        let url: URL
        let relativePath: String
        let depth: Int
    }

    static func directoryIdentity(at url: URL) throws -> DirectoryIdentity {
        try EquicordUserPluginFileSystem.directoryIdentity(at: url)
    }

    static func importPluginFolder(
        from sourceURL: URL,
        into parentURL: URL,
        named pluginName: String,
        stagingName: String,
        expectedParentIdentity: DirectoryIdentity
    ) throws {
        guard EquicordUserPluginScanner.isSafePluginName(pluginName),
              isSinglePathComponent(stagingName) else {
            throw EquicordUserPluginStoreError.invalidPluginName
        }

        let parentPath = parentURL.standardizedFileURL.path
        let parentDescriptor = try EquicordUserPluginFileSystem.openDirectory(at: parentURL)
        guard parentDescriptor >= 0 else { throw currentPOSIXError() }
        defer { close(parentDescriptor) }

        var parentInfo = stat()
        guard fstat(parentDescriptor, &parentInfo) == 0,
              DirectoryIdentity(device: parentInfo.st_dev, inode: parentInfo.st_ino) == expectedParentIdentity,
              try directoryIdentity(at: parentURL) == expectedParentIdentity else {
            throw EquicordUserPluginStoreError.unsafePath(parentPath)
        }

        try Task.checkCancellation()
        guard stagingName.withCString({ mkdirat(parentDescriptor, $0, mode_t(0o700)) }) == 0 else {
            throw currentPOSIXError()
        }

        do {
            let stagingDescriptor = stagingName.withCString {
                openat(parentDescriptor, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            guard stagingDescriptor >= 0 else { throw currentPOSIXError() }
            defer { close(stagingDescriptor) }

            try copyFolderContents(from: sourceURL, into: stagingDescriptor)
            try Task.checkCancellation()

            var finalParentInfo = stat()
            guard fstat(parentDescriptor, &finalParentInfo) == 0,
                  DirectoryIdentity(device: finalParentInfo.st_dev, inode: finalParentInfo.st_ino) == expectedParentIdentity,
                  try directoryIdentity(at: parentURL) == expectedParentIdentity else {
                throw EquicordUserPluginStoreError.unsafePath(parentPath)
            }

            var destinationInfo = stat()
            let destinationResult = pluginName.withCString {
                fstatat(parentDescriptor, $0, &destinationInfo, AT_SYMLINK_NOFOLLOW)
            }
            if destinationResult == 0 {
                throw EquicordUserPluginStoreError.pluginAlreadyExists(pluginName)
            }
            guard errno == ENOENT else { throw currentPOSIXError() }

            let promotionResult = stagingName.withCString { stagingCString in
                pluginName.withCString { pluginCString in
                    renameatx_np(parentDescriptor, stagingCString, parentDescriptor, pluginCString, UInt32(RENAME_EXCL))
                }
            }
            guard promotionResult == 0 else {
                if errno == EEXIST { throw EquicordUserPluginStoreError.pluginAlreadyExists(pluginName) }
                throw currentPOSIXError()
            }
        } catch {
            let importError = error
            do {
                try removeEntry(parentDescriptor: parentDescriptor, name: stagingName)
            } catch {
                throw EquicordUserPluginStoreError.pluginImportCleanupFailed(
                    stagingName,
                    importError.localizedDescription,
                    error.localizedDescription
                )
            }
            throw importError
        }
    }

    @discardableResult
    static func removeEntry(atParent parentURL: URL, named name: String) throws -> Bool {
        try EquicordUserPluginFileSystem.removeEntry(atParent: parentURL, named: name)
    }

    @discardableResult
    static func removeEntry(parentDescriptor: Int32, name: String) throws -> Bool {
        try EquicordUserPluginFileSystem.removeEntry(parentDescriptor: parentDescriptor, name: name)
    }

    static func copyFolderContents(from sourceURL: URL, into stagingDescriptor: Int32) throws {
        let sourceRootURL = sourceURL.standardizedFileURL
        var sourcePathInfo = stat()
        guard lstat(sourceRootURL.path, &sourcePathInfo) == 0,
              sourcePathInfo.st_mode & S_IFMT == S_IFDIR else {
            throw EquicordUserPluginStoreError.unsafePath(sourceRootURL.path)
        }
        let sourceRootDescriptor = open(
            sourceRootURL.path,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        )
        guard sourceRootDescriptor >= 0 else {
            throw EquicordUserPluginStoreError.unsafePath(sourceRootURL.path)
        }
        defer { close(sourceRootDescriptor) }

        var rootInfo = stat()
        guard fstat(sourceRootDescriptor, &rootInfo) == 0,
              rootInfo.st_mode & S_IFMT == S_IFDIR else {
            throw EquicordUserPluginStoreError.unsafePath(sourceRootURL.path)
        }

        try copyContents(
            from: sourceRootURL,
            sourceRootDescriptor: sourceRootDescriptor,
            rootInfo: rootInfo,
            into: stagingDescriptor
        )
    }

    private static func copyContents(
        from sourceRootURL: URL,
        sourceRootDescriptor: Int32,
        rootInfo: stat,
        into stagingDescriptor: Int32
    ) throws {
        let enumerator = EquicordFileManagerUserPluginDirectoryEnumerator(fileManager: .default)
        var pending = [PendingDirectory(url: sourceRootURL, relativePath: "", depth: 0)]
        var directories = [Entry(relativePath: "", snapshot: Snapshot(rootInfo))]
        var files = [Entry]()
        var entryCount = 0
        var expectedBytes: Int64 = 0
        var hasEntryPoint = false

        while let directory = pending.popLast() {
            try Task.checkCancellation()
            try enumerator.enumerateDirectChildren(of: directory.url, options: []) { childURL in
                try Task.checkCancellation()
                guard entryCount < EquicordUserPluginScanner.maximumEntriesPerPlugin else {
                    throw EquicordUserPluginStoreError.importLimitExceeded(childURL.path)
                }
                entryCount += 1

                let child = childURL.standardizedFileURL
                let childName = child.lastPathComponent
                guard isSinglePathComponent(childName),
                      child.deletingLastPathComponent().standardizedFileURL.path == directory.url.standardizedFileURL.path else {
                    throw EquicordUserPluginStoreError.unsafePath(child.path)
                }
                let relativePath = directory.relativePath.isEmpty
                    ? childName
                    : directory.relativePath + "/" + childName

                var info = stat()
                guard lstat(child.path, &info) == 0 else {
                    throw EquicordUserPluginStoreError.unsafePath(child.path)
                }
                let snapshot = Snapshot(info)
                switch snapshot.fileType {
                case S_IFDIR:
                    let depth = directory.depth + 1
                    guard depth <= EquicordUserPluginScanner.maximumDepth else {
                        throw EquicordUserPluginStoreError.importLimitExceeded(child.path)
                    }
                    directories.append(Entry(relativePath: relativePath, snapshot: snapshot))
                    pending.append(PendingDirectory(url: child, relativePath: relativePath, depth: depth))
                case S_IFREG:
                    let size = snapshot.size
                    guard directory.depth <= EquicordUserPluginScanner.maximumDepth,
                          size >= 0,
                          files.count < EquicordUserPluginScanner.maximumFilesPerPlugin,
                          size <= EquicordUserPluginScanner.maximumBytesPerPlugin - expectedBytes else {
                        throw EquicordUserPluginStoreError.importLimitExceeded(child.path)
                    }
                    if directory.relativePath.isEmpty, childName == "index.ts" || childName == "index.tsx" {
                        hasEntryPoint = true
                    }
                    files.append(Entry(relativePath: relativePath, snapshot: snapshot))
                    expectedBytes += size
                default:
                    throw EquicordUserPluginStoreError.unsafePath(child.path)
                }
            }
        }

        guard hasEntryPoint else { throw EquicordUserPluginStoreError.unsupportedPluginFolder }
        directories.sort {
            let leftDepth = $0.relativePath.split(separator: "/").count
            let rightDepth = $1.relativePath.split(separator: "/").count
            return leftDepth == rightDepth ? $0.relativePath < $1.relativePath : leftDepth < rightDepth
        }
        files.sort { $0.relativePath < $1.relativePath }

        for directory in directories where !directory.relativePath.isEmpty {
            try Task.checkCancellation()
            try createDirectory(directory.relativePath, under: stagingDescriptor)
        }

        var totalBytesCopied: Int64 = 0
        for file in files {
            try Task.checkCancellation()
            try copyFile(
                file,
                from: sourceRootDescriptor,
                into: stagingDescriptor,
                totalBytesCopied: &totalBytesCopied
            )
        }

        for directory in directories {
            try Task.checkCancellation()
            let descriptor = try openDirectory(directory.relativePath, under: sourceRootDescriptor)
            var finalInfo = stat()
            guard fstat(descriptor, &finalInfo) == 0,
                  directory.snapshot.matches(finalInfo) else {
                close(descriptor)
                throw EquicordUserPluginStoreError.pluginSourceChanged(sourceRootURL.path)
            }
            close(descriptor)
        }
    }

    private static func copyFile(
        _ file: Entry,
        from sourceRootDescriptor: Int32,
        into stagingDescriptor: Int32,
        totalBytesCopied: inout Int64
    ) throws {
        let components = file.relativePath.split(separator: "/")
        guard let filename = components.last.map(String.init) else {
            throw EquicordUserPluginStoreError.unsafePath(file.relativePath)
        }
        let parentPath = components.dropLast().joined(separator: "/")
        let sourceParent = try openDirectory(parentPath, under: sourceRootDescriptor)
        defer { close(sourceParent) }

        var listedInfo = stat()
        let statResult = filename.withCString {
            fstatat(sourceParent, $0, &listedInfo, AT_SYMLINK_NOFOLLOW)
        }
        guard statResult == 0, file.snapshot.matches(listedInfo) else {
            throw EquicordUserPluginStoreError.pluginSourceChanged(file.relativePath)
        }
        let sourceFile = filename.withCString {
            openat(sourceParent, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard sourceFile >= 0 else { throw EquicordUserPluginStoreError.unsafePath(file.relativePath) }
        defer { close(sourceFile) }

        var openedInfo = stat()
        guard fstat(sourceFile, &openedInfo) == 0,
              file.snapshot.matches(openedInfo) else {
            throw EquicordUserPluginStoreError.pluginSourceChanged(file.relativePath)
        }

        let destinationParent = try openDirectory(parentPath, under: stagingDescriptor)
        defer { close(destinationParent) }
        let destinationFile = filename.withCString {
            openat(
                destinationParent,
                $0,
                O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                mode_t(0o600)
            )
        }
        guard destinationFile >= 0 else { throw currentPOSIXError() }
        defer { close(destinationFile) }

        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var bytesInFile: Int64 = 0
        while true {
            try Task.checkCancellation()
            let readResult = buffer.withUnsafeMutableBufferPointer { storage -> Int in
                guard let baseAddress = storage.baseAddress else { return -2 }
                return Darwin.read(sourceFile, baseAddress, storage.count)
            }
            if readResult < 0 {
                if readResult == -1, errno == EINTR { continue }
                if readResult == -2 { throw POSIXError(.ENOMEM) }
                throw currentPOSIXError()
            }
            if readResult == 0 { break }

            let amount = Int64(readResult)
            guard amount <= file.snapshot.size - bytesInFile,
                  amount <= EquicordUserPluginScanner.maximumBytesPerPlugin - totalBytesCopied else {
                throw EquicordUserPluginStoreError.importLimitExceeded(file.relativePath)
            }
            try write(buffer, count: readResult, to: destinationFile)
            bytesInFile += amount
            totalBytesCopied += amount
        }

        var finalInfo = stat()
        guard bytesInFile == file.snapshot.size,
              fstat(sourceFile, &finalInfo) == 0,
              file.snapshot.matches(finalInfo) else {
            throw EquicordUserPluginStoreError.pluginSourceChanged(file.relativePath)
        }
        guard fsync(destinationFile) == 0 else { throw currentPOSIXError() }
    }

    private static func write(_ buffer: [UInt8], count: Int, to descriptor: Int32) throws {
        var offset = 0
        while offset < count {
            try Task.checkCancellation()
            let writeResult = buffer.withUnsafeBufferPointer { storage -> Int in
                guard let baseAddress = storage.baseAddress else { return -2 }
                return Darwin.write(descriptor, baseAddress.advanced(by: offset), count - offset)
            }
            if writeResult < 0 {
                if writeResult == -1, errno == EINTR { continue }
                if writeResult == -2 { throw POSIXError(.ENOMEM) }
                throw currentPOSIXError()
            }
            guard writeResult > 0 else { throw POSIXError(.EIO) }
            offset += writeResult
        }
    }

    private static func createDirectory(_ relativePath: String, under rootDescriptor: Int32) throws {
        let components = relativePath.split(separator: "/")
        guard let name = components.last.map(String.init) else {
            throw EquicordUserPluginStoreError.unsafePath(relativePath)
        }
        let parentPath = components.dropLast().joined(separator: "/")
        let parentDescriptor = try openDirectory(parentPath, under: rootDescriptor)
        defer { close(parentDescriptor) }
        let result = name.withCString { mkdirat(parentDescriptor, $0, mode_t(0o700)) }
        guard result == 0 else { throw currentPOSIXError() }
    }

    private static func openDirectory(_ relativePath: String, under rootDescriptor: Int32) throws -> Int32 {
        var descriptor = dup(rootDescriptor)
        guard descriptor >= 0 else { throw currentPOSIXError() }
        for component in relativePath.split(separator: "/") {
            let name = String(component)
            let nextDescriptor = name.withCString {
                openat(descriptor, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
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


    private static func isSinglePathComponent(_ name: String) -> Bool {
        EquicordUserPluginFileSystem.isSinglePathComponent(name)
    }

    private static func currentPOSIXError() -> POSIXError {
        EquicordUserPluginFileSystem.currentPOSIXError()
    }
}

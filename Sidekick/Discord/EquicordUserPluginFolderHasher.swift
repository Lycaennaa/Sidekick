import CryptoKit
import Darwin
import Foundation

nonisolated enum EquicordUserPluginFolderHasher {
    private struct Snapshot {
        let identity: EquicordUserPluginFileSystem.DirectoryIdentity
        let fileType: mode_t
        let size: Int64
        let modifiedSeconds: Int64
        let modifiedNanoseconds: Int64
        let changedSeconds: Int64
        let changedNanoseconds: Int64

        init(_ info: stat) {
            identity = EquicordUserPluginFileSystem.DirectoryIdentity(device: info.st_dev, inode: info.st_ino)
            fileType = info.st_mode & S_IFMT
            size = Int64(info.st_size)
            modifiedSeconds = Int64(info.st_mtimespec.tv_sec)
            modifiedNanoseconds = Int64(info.st_mtimespec.tv_nsec)
            changedSeconds = Int64(info.st_ctimespec.tv_sec)
            changedNanoseconds = Int64(info.st_ctimespec.tv_nsec)
        }

        func matches(_ info: stat) -> Bool {
            identity == EquicordUserPluginFileSystem.DirectoryIdentity(device: info.st_dev, inode: info.st_ino)
                && fileType == info.st_mode & S_IFMT
                && size == Int64(info.st_size)
                && modifiedSeconds == Int64(info.st_mtimespec.tv_sec)
                && modifiedNanoseconds == Int64(info.st_mtimespec.tv_nsec)
                && changedSeconds == Int64(info.st_ctimespec.tv_sec)
                && changedNanoseconds == Int64(info.st_ctimespec.tv_nsec)
        }
    }

    private struct FolderEntry {
        let relativePath: String
        let parentPath: String
        let name: String
        let snapshot: Snapshot
    }

    private struct PendingDirectory {
        let relativePath: String
        let depth: Int
    }

    static func fingerprint(at rootURL: URL) throws -> String {
        var totalBytesHashed: Int64 = 0
        var totalEntriesVisited = 0
        return try fingerprint(
            at: rootURL,
            totalBytesHashed: &totalBytesHashed,
            totalEntriesVisited: &totalEntriesVisited
        )
    }

    static func fingerprint(
        at rootURL: URL,
        totalBytesHashed: inout Int64,
        totalEntriesVisited: inout Int
    ) throws -> String {
        let root = rootURL.standardizedFileURL
        let descriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw EquicordUserPluginStoreError.unsafePath(root.path)
        }
        defer { close(descriptor) }
        return try fingerprint(
            directoryDescriptor: descriptor,
            pathForErrors: root.path,
            totalBytesHashed: &totalBytesHashed,
            totalEntriesVisited: &totalEntriesVisited
        )
    }

    static func fingerprint(directoryDescriptor: Int32, pathForErrors: String) throws -> String {
        var totalBytesHashed: Int64 = 0
        var totalEntriesVisited = 0
        return try fingerprint(
            directoryDescriptor: directoryDescriptor,
            pathForErrors: pathForErrors,
            totalBytesHashed: &totalBytesHashed,
            totalEntriesVisited: &totalEntriesVisited
        )
    }

    static func fingerprint(
        directoryDescriptor rootDescriptor: Int32,
        pathForErrors: String,
        totalBytesHashed: inout Int64,
        totalEntriesVisited: inout Int,
        maximumBytesPerScan: Int64 = EquicordUserPluginScanner.maximumBytesPerScan,
        maximumEntriesPerScan: Int = EquicordUserPluginScanner.maximumEntriesPerScan
    ) throws -> String {
        var rootInfo = stat()
        guard fstat(rootDescriptor, &rootInfo) == 0,
              rootInfo.st_mode & S_IFMT == S_IFDIR else {
            throw EquicordUserPluginStoreError.unsafePath(pathForErrors)
        }

        var pending = [PendingDirectory(relativePath: "", depth: 0)]
        var directories = [FolderEntry(
            relativePath: "",
            parentPath: "",
            name: "",
            snapshot: Snapshot(rootInfo)
        )]
        var files = [FolderEntry]()
        var pluginEntriesVisited = 0
        var expectedFolderBytes: Int64 = 0

        while let directory = pending.popLast() {
            if Task.isCancelled { throw CancellationError() }
            let directoryDescriptor = try openDirectory(directory.relativePath, under: rootDescriptor)
            do {
                try EquicordUserPluginFileSystem.enumerateChildren(in: directoryDescriptor) { name, info in
                    if Task.isCancelled { throw CancellationError() }
                    guard pluginEntriesVisited < EquicordUserPluginScanner.maximumEntriesPerPlugin,
                          totalEntriesVisited < maximumEntriesPerScan else {
                        throw EquicordUserPluginStoreError.hashLimitExceeded(pathForErrors)
                    }
                    pluginEntriesVisited += 1
                    totalEntriesVisited += 1

                    guard EquicordUserPluginFileSystem.isSinglePathComponent(name) else {
                        throw EquicordUserPluginStoreError.unsafePath(pathForErrors)
                    }
                    let relativePath = directory.relativePath.isEmpty
                        ? name
                        : directory.relativePath + "/" + name
                    let snapshot = Snapshot(info)
                    switch snapshot.fileType {
                    case S_IFDIR:
                        let depth = directory.depth + 1
                        guard depth <= EquicordUserPluginScanner.maximumDepth else {
                            throw EquicordUserPluginStoreError.hashLimitExceeded(pathForErrors)
                        }
                        directories.append(FolderEntry(
                            relativePath: relativePath,
                            parentPath: directory.relativePath,
                            name: name,
                            snapshot: snapshot
                        ))
                        pending.append(PendingDirectory(relativePath: relativePath, depth: depth))
                    case S_IFREG:
                        let size = snapshot.size
                        guard size >= 0,
                              files.count < EquicordUserPluginScanner.maximumFilesPerPlugin,
                              size <= EquicordUserPluginScanner.maximumBytesPerPlugin - expectedFolderBytes,
                              size <= maximumBytesPerScan - totalBytesHashed - expectedFolderBytes else {
                            throw EquicordUserPluginStoreError.hashLimitExceeded(pathForErrors)
                        }
                        files.append(FolderEntry(
                            relativePath: relativePath,
                            parentPath: directory.relativePath,
                            name: name,
                            snapshot: snapshot
                        ))
                        expectedFolderBytes += size
                    default:
                        throw EquicordUserPluginStoreError.unsafePath(pathForErrors + "/" + relativePath)
                    }
                }
            } catch {
                close(directoryDescriptor)
                throw error
            }
            close(directoryDescriptor)
        }

        files.sort { $0.relativePath < $1.relativePath }
        var hasher = SHA256()
        hasher.update(data: Data("Sidekick Equicord userplugin SHA-256 v1\0".utf8))

        var folderBytesHashed: Int64 = 0
        for file in files {
            if Task.isCancelled { throw CancellationError() }
            let pathData = Data(file.relativePath.utf8)
            hasher.update(data: pathData)
            hasher.update(data: Data([0]))
            hasher.update(data: Data(String(file.snapshot.size).utf8))
            hasher.update(data: Data([0]))
            try hashFile(
                file,
                from: rootDescriptor,
                pathForErrors: pathForErrors,
                hasher: &hasher,
                folderBytesHashed: &folderBytesHashed,
                totalBytesHashed: &totalBytesHashed,
                maximumBytesPerScan: maximumBytesPerScan
            )
        }

        for directory in directories {
            if Task.isCancelled { throw CancellationError() }
            let descriptor = try openDirectory(directory.relativePath, under: rootDescriptor)
            defer { close(descriptor) }
            var finalInfo = stat()
            guard fstat(descriptor, &finalInfo) == 0,
                  directory.snapshot.matches(finalInfo) else {
                throw EquicordUserPluginStoreError.pluginSourceChanged(pathForErrors)
            }
        }

        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func hashFile(
        _ file: FolderEntry,
        from rootDescriptor: Int32,
        pathForErrors: String,
        hasher: inout SHA256,
        folderBytesHashed: inout Int64,
        totalBytesHashed: inout Int64,
        maximumBytesPerScan: Int64
    ) throws {
        let parentDescriptor = try openDirectory(file.parentPath, under: rootDescriptor)
        defer { close(parentDescriptor) }

        guard let listedInfo = try EquicordUserPluginFileSystem.entryInfo(named: file.name, in: parentDescriptor),
              file.snapshot.matches(listedInfo) else {
            throw EquicordUserPluginStoreError.pluginSourceChanged(pathForErrors)
        }
        let fileDescriptor = file.name.withCString {
            openat(parentDescriptor, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fileDescriptor >= 0 else {
            throw EquicordUserPluginStoreError.unsafePath(pathForErrors + "/" + file.relativePath)
        }
        defer { close(fileDescriptor) }

        var openedInfo = stat()
        guard fstat(fileDescriptor, &openedInfo) == 0,
              file.snapshot.matches(openedInfo) else {
            throw EquicordUserPluginStoreError.pluginSourceChanged(pathForErrors)
        }

        var buffer = [UInt8](repeating: 0, count: EquicordUserPluginScanner.readChunkSize)
        var bytesRead: Int64 = 0
        while true {
            if Task.isCancelled { throw CancellationError() }
            let readResult = buffer.withUnsafeMutableBufferPointer { storage -> Int in
                guard let baseAddress = storage.baseAddress else { return -2 }
                return Darwin.read(fileDescriptor, baseAddress, storage.count)
            }
            if readResult < 0 {
                if readResult == -1, errno == EINTR { continue }
                if readResult == -2 { throw POSIXError(.ENOMEM) }
                throw EquicordUserPluginFileSystem.currentPOSIXError()
            }
            if readResult == 0 { break }

            let amount = Int64(readResult)
            guard amount <= file.snapshot.size - bytesRead,
                  amount <= EquicordUserPluginScanner.maximumBytesPerPlugin - folderBytesHashed,
                  amount <= maximumBytesPerScan - totalBytesHashed else {
                throw EquicordUserPluginStoreError.hashLimitExceeded(pathForErrors)
            }
            hasher.update(data: Data(buffer[0..<readResult]))
            bytesRead += amount
            folderBytesHashed += amount
            totalBytesHashed += amount
        }

        var finalInfo = stat()
        guard bytesRead == file.snapshot.size,
              fstat(fileDescriptor, &finalInfo) == 0,
              file.snapshot.matches(finalInfo) else {
            throw EquicordUserPluginStoreError.pluginSourceChanged(pathForErrors)
        }
    }

    private static func openDirectory(_ relativePath: String, under rootDescriptor: Int32) throws -> Int32 {
        var descriptor = dup(rootDescriptor)
        guard descriptor >= 0 else { throw EquicordUserPluginFileSystem.currentPOSIXError() }
        for component in relativePath.split(separator: "/") {
            let nextDescriptor: Int32
            do {
                nextDescriptor = try EquicordUserPluginFileSystem.openDirectory(
                    named: String(component),
                    relativeTo: descriptor
                )
            } catch {
                close(descriptor)
                throw error
            }
            close(descriptor)
            descriptor = nextDescriptor
        }
        return descriptor
    }
}
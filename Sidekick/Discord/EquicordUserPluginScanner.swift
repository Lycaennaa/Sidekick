import Darwin
import Foundation

struct EquicordUserPluginCandidate: Equatable, Sendable {
    let name: String
    let sourceURL: URL
    let sha256: String
}

struct EquicordUserPluginManagedFolder: Equatable, Sendable {
    let name: String
    let directoryURL: URL
}

struct EquicordUserPluginScanResult: Equatable, Sendable {
    let candidates: [EquicordUserPluginCandidate]
    let managedSHA256ByName: [String: String]
}
nonisolated protocol EquicordUserPluginDirectoryEnumerating {
    func enumerateDirectChildren(
        of directoryURL: URL,
        options: FileManager.DirectoryEnumerationOptions,
        visit: (URL) throws -> Void
    ) throws
}

nonisolated struct EquicordFileManagerUserPluginDirectoryEnumerator: EquicordUserPluginDirectoryEnumerating {
    let fileManager: FileManager

    func enumerateDirectChildren(
        of directoryURL: URL,
        options: FileManager.DirectoryEnumerationOptions,
        visit: (URL) throws -> Void
    ) throws {
        var enumerationError: Error?
        guard let enumerator = fileManager.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: nil,
            options: options,
            errorHandler: { _, error in
                enumerationError = error
                return false
            }
        ) else {
            throw enumerationError ?? EquicordUserPluginStoreError.unsafePath(directoryURL.path)
        }

        while let childURL = enumerator.nextObject() as? URL {
            try visit(childURL)
            enumerator.skipDescendants()
        }
        if let enumerationError {
            throw enumerationError
        }
    }
}
enum EquicordUserPluginScanner {
    nonisolated static let maximumWatchedRoots = 64
    nonisolated static let maximumDepth = 12
    nonisolated static let maximumEntriesPerScan = 20_000
    nonisolated static let maximumEntriesPerPlugin = 20_000
    nonisolated static let maximumFilesPerPlugin = 2_000
    nonisolated static let maximumBytesPerPlugin: Int64 = 50 * 1024 * 1024
    nonisolated static let maximumBytesPerScan: Int64 = 256 * 1024 * 1024
    nonisolated static let readChunkSize = 64 * 1024

    nonisolated static func isWatchableDirectory(at url: URL) -> Bool {
        fileType(at: url.standardizedFileURL) == S_IFDIR
    }

    nonisolated static func scan(
        in roots: [URL],
        managedFolders: [EquicordUserPluginManagedFolder],
        fileManager: FileManager = .default,
        directoryEnumerator: (any EquicordUserPluginDirectoryEnumerating)? = nil
    ) throws -> EquicordUserPluginScanResult {
        guard roots.count <= maximumWatchedRoots else {
            throw EquicordUserPluginStoreError.scanLimitExceeded(roots.first?.standardizedFileURL.path ?? "")
        }

        let normalizedRoots = normalizedWatchedRoots(roots)
        let entryEnumerator = directoryEnumerator
            ?? EquicordFileManagerUserPluginDirectoryEnumerator(fileManager: fileManager)
        var candidatesByPath = [String: EquicordUserPluginCandidate]()
        var hashesByPath = [String: String]()
        var totalBytesHashed: Int64 = 0
        var totalEntriesVisited = 0

        func fingerprint(_ folderURL: URL) throws -> String {
            let folder = folderURL.standardizedFileURL
            if let existing = hashesByPath[folder.path] { return existing }
            let hash = try hashPluginFolder(
                at: folder,
                totalBytesHashed: &totalBytesHashed,
                totalEntriesVisited: &totalEntriesVisited
            )
            hashesByPath[folder.path] = hash
            return hash
        }

        for root in normalizedRoots {
            var pendingDirectories: [(url: URL, depth: Int)] = [(root, 0)]

            while let (directoryURL, depth) = pendingDirectories.popLast() {
                if Task.isCancelled { throw CancellationError() }
                guard fileType(at: directoryURL) == S_IFDIR else { continue }

                if hasEntryPoint(in: directoryURL) {
                    let name = directoryURL.lastPathComponent
                    if isSafePluginName(name) {
                        candidatesByPath[directoryURL.path] = EquicordUserPluginCandidate(
                            name: name,
                            sourceURL: directoryURL,
                            sha256: try fingerprint(directoryURL)
                        )
                    }
                    continue
                }

                if depth >= maximumDepth { continue }
                try entryEnumerator.enumerateDirectChildren(
                    of: directoryURL,
                    options: [.skipsHiddenFiles]
                ) { childURL in
                    if Task.isCancelled { throw CancellationError() }
                    guard totalEntriesVisited < maximumEntriesPerScan else {
                        throw EquicordUserPluginStoreError.scanLimitExceeded(root.path)
                    }
                    totalEntriesVisited += 1
                    if fileType(at: childURL) == S_IFDIR {
                        pendingDirectories.append((childURL.standardizedFileURL, depth + 1))
                    }
                }
            }
        }

        var managedHashes = [String: String]()
        for managedFolder in managedFolders {
            if Task.isCancelled { throw CancellationError() }
            managedHashes[managedFolder.name.lowercased()] = try fingerprint(managedFolder.directoryURL)
        }

        let candidates = candidatesByPath.values.sorted {
            let nameOrder = $0.name.localizedStandardCompare($1.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return $0.sourceURL.path.localizedStandardCompare($1.sourceURL.path) == .orderedAscending
        }
        return EquicordUserPluginScanResult(candidates: candidates, managedSHA256ByName: managedHashes)
    }
    nonisolated private static func normalizedWatchedRoots(_ roots: [URL]) -> [URL] {
        let directories = roots.map(\.standardizedFileURL).filter { fileType(at: $0) == S_IFDIR }
        let ordered = directories.sorted {
            if $0.pathComponents.count != $1.pathComponents.count {
                return $0.pathComponents.count < $1.pathComponents.count
            }
            return $0.path < $1.path
        }
        var selected = [URL]()
        for root in ordered where !selected.contains(where: {
            $0.path == root.path || containsPath($0.path, root.path)
        }) {
            selected.append(root)
        }
        return selected
    }

    nonisolated static func isSafePluginName(_ name: String) -> Bool {
        !name.isEmpty &&
            name.count <= 200 &&
            !name.hasPrefix(".") &&
            name != ".." &&
            !name.contains("/") &&
            !name.contains("\\") &&
            name.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }

    nonisolated static func validatedEnabledPluginNames(
        at directoryURL: URL,
        maximumEntries: Int = maximumEntriesPerScan,
        maximumBytes: Int64 = maximumBytesPerScan
    ) throws -> [String] {
        let directory = directoryURL.standardizedFileURL
        guard let directoryDescriptor = try EquicordUserPluginFileSystem.openDirectoryIfPresent(at: directory) else {
            return []
        }
        defer { close(directoryDescriptor) }

        var totalBytesHashed: Int64 = 0
        var totalEntriesVisited = 0
        var names = [String]()
        try EquicordUserPluginFileSystem.enumerateChildren(in: directoryDescriptor) { name, info in
            if Task.isCancelled { throw CancellationError() }
            guard totalEntriesVisited < maximumEntries else {
                throw EquicordUserPluginStoreError.hashLimitExceeded(directory.path)
            }
            totalEntriesVisited += 1
            guard !name.hasPrefix("."),
                  isSafePluginName(name),
                  info.st_mode & S_IFMT == S_IFDIR else {
                return
            }

            let pluginDescriptor = try EquicordUserPluginFileSystem.openDirectory(
                named: name,
                relativeTo: directoryDescriptor
            )
            defer { close(pluginDescriptor) }
            let pluginPath = directory.appendingPathComponent(name, isDirectory: true).path
            var hasEntryPoint = false
            for entryPoint in ["index.ts", "index.tsx"] {
                guard let entryInfo = try EquicordUserPluginFileSystem.entryInfo(
                    named: entryPoint,
                    in: pluginDescriptor
                ) else {
                    continue
                }
                let fileType = entryInfo.st_mode & S_IFMT
                if fileType == S_IFLNK {
                    throw EquicordUserPluginStoreError.unsafePath(pluginPath + "/" + entryPoint)
                }
                if fileType == S_IFREG { hasEntryPoint = true }
            }
            guard hasEntryPoint else { throw EquicordUserPluginStoreError.unsupportedPluginFolder }

            _ = try EquicordUserPluginFolderHasher.fingerprint(
                directoryDescriptor: pluginDescriptor,
                pathForErrors: pluginPath,
                totalBytesHashed: &totalBytesHashed,
                totalEntriesVisited: &totalEntriesVisited,
                maximumBytesPerScan: maximumBytes,
                maximumEntriesPerScan: maximumEntries
            )
            names.append(name)
        }
        return names.sorted()
    }

    nonisolated static func fingerprintPluginFolder(at url: URL) throws -> String {
        try EquicordUserPluginFolderHasher.fingerprint(at: url)
    }

    nonisolated static func fingerprintPluginFolder(
        directoryDescriptor: Int32,
        pathForErrors: String
    ) throws -> String {
        try EquicordUserPluginFolderHasher.fingerprint(
            directoryDescriptor: directoryDescriptor,
            pathForErrors: pathForErrors
        )
    }

    nonisolated private static func hashPluginFolder(
        at rootURL: URL,
        totalBytesHashed: inout Int64,
        totalEntriesVisited: inout Int
    ) throws -> String {
        try EquicordUserPluginFolderHasher.fingerprint(
            at: rootURL,
            totalBytesHashed: &totalBytesHashed,
            totalEntriesVisited: &totalEntriesVisited
        )
    }

    nonisolated private static func hasEntryPoint(in directoryURL: URL) -> Bool {
        ["index.ts", "index.tsx"].contains { name in
            fileType(at: directoryURL.appendingPathComponent(name)) == S_IFREG
        }
    }

    nonisolated private static func fileType(at url: URL) -> mode_t? {
        guard let info = fileInfo(at: url) else { return nil }
        return info.st_mode & S_IFMT
    }

    nonisolated private static func fileInfo(at url: URL) -> stat? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return info
    }
    nonisolated private static func containsPath(_ parent: String, _ child: String) -> Bool {
        child.hasPrefix(parent.hasSuffix("/") ? parent : parent + "/")
    }

}

import Darwin
import Foundation

enum FinderImageBackgroundRemovalRequestStore {
    private struct StoredRequest: Codable {
        let imagePaths: [String]
    }

    private enum StoreError: Error {
        case invalidDirectory
        case lockUnavailable
    }

    static let maximumImageCount = 512
    private static let maximumPendingRequestCount = 64
    private static let maximumRecordSize = 256 * 1024
    private static let recordExtension = "json"
    static let appGroupIdentifierInfoKey = "FinderImageBackgroundRemovalAppGroupIdentifier"
    private static let lockFileName = ".lock"
    private static let processLock = NSLock()

    static var defaultDirectoryURL: URL? {
        guard let appGroupIdentifier = Bundle.main.object(
            forInfoDictionaryKey: appGroupIdentifierInfoKey
        ) as? String,
        !appGroupIdentifier.isEmpty,
        let groupContainerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupIdentifier
        ) else {
            return nil
        }
        return resolvedRequestDirectoryURL(in: groupContainerURL)
    }

    static func resolvedRequestDirectoryURL(in groupContainerURL: URL) -> URL {
        groupContainerURL.appendingPathComponent(
            "FinderBackgroundRemovalRequests",
            isDirectory: true
        )
    }

    static func createRequest(
        for imageURLs: [URL],
        requestDirectoryURL: URL
    ) -> String? {
        let standardizedURLs = imageURLs.map(\.standardizedFileURL)
        guard !standardizedURLs.isEmpty,
              standardizedURLs.count <= maximumImageCount,
              Set(standardizedURLs.map(\.path)).count == standardizedURLs.count,
              standardizedURLs.allSatisfy({ $0.isFileURL && $0.path.hasPrefix("/") }) else {
            return nil
        }

        let recordData: Data
        do {
            recordData = try JSONEncoder().encode(
                StoredRequest(imagePaths: standardizedURLs.map(\.path))
            )
        } catch {
            return nil
        }
        guard !recordData.isEmpty, recordData.count <= maximumRecordSize else {
            return nil
        }

        do {
            try prepareDirectory(requestDirectoryURL)
            return try withExclusiveLock(in: requestDirectoryURL) {
                try prunePendingRequests(
                    in: requestDirectoryURL,
                    keeping: maximumPendingRequestCount - 1
                )
                let requestID = UUID().uuidString.lowercased()
                let recordURL = recordURL(for: requestID, in: requestDirectoryURL)
                do {
                    try recordData.write(to: recordURL, options: .atomic)
                    try FileManager.default.setAttributes(
                        [.posixPermissions: 0o600],
                        ofItemAtPath: recordURL.path
                    )
                } catch {
                    try? FileManager.default.removeItem(at: recordURL)
                    throw error
                }
                return requestID
            }
        } catch {
            return nil
        }
    }

    static func consumeRequest(
        withID requestID: String,
        requestDirectoryURL: URL
    ) -> [URL]? {
        guard let uuid = UUID(uuidString: requestID),
              uuid.uuidString.caseInsensitiveCompare(requestID) == .orderedSame else {
            return nil
        }

        let normalizedID = uuid.uuidString.lowercased()
        let pendingURL = recordURL(for: normalizedID, in: requestDirectoryURL)
        let claimedURL = requestDirectoryURL
            .appendingPathComponent("\(normalizedID).\(UUID().uuidString.lowercased())")
            .appendingPathExtension("claim")

        do {
            return try withExclusiveLock(in: requestDirectoryURL) {
                let fileManager = FileManager.default
                try fileManager.moveItem(at: pendingURL, to: claimedURL)
                defer { try? fileManager.removeItem(at: claimedURL) }

                let values = try claimedURL.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
                )
                guard values.isRegularFile == true,
                      values.isSymbolicLink != true,
                      let fileSize = values.fileSize,
                      fileSize > 0,
                      fileSize <= maximumRecordSize else {
                    return nil
                }

                let record = try JSONDecoder().decode(
                    StoredRequest.self,
                    from: Data(contentsOf: claimedURL, options: .mappedIfSafe)
                )
                guard !record.imagePaths.isEmpty,
                      record.imagePaths.count <= maximumImageCount,
                      record.imagePaths.allSatisfy({ $0.hasPrefix("/") }),
                      Set(record.imagePaths).count == record.imagePaths.count else {
                    return nil
                }
                return record.imagePaths.map { URL(fileURLWithPath: $0).standardizedFileURL }
            }
        } catch {
            return nil
        }
    }

    private static func recordURL(for requestID: String, in directoryURL: URL) -> URL {
        directoryURL
            .appendingPathComponent(requestID)
            .appendingPathExtension(recordExtension)
    }

    private static func prepareDirectory(_ directoryURL: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let values = try directoryURL.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
        )
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw StoreError.invalidDirectory
        }
        try fileManager.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directoryURL.path
        )
    }

    private static func withExclusiveLock<Result>(
        in directoryURL: URL,
        operation: () throws -> Result
    ) throws -> Result {
        processLock.lock()
        defer { processLock.unlock() }

        let lockURL = directoryURL.appendingPathComponent(lockFileName)
        let descriptor = Darwin.open(
            lockURL.path,
            O_CREAT | O_RDWR | O_NOFOLLOW,
            mode_t(0o600)
        )
        guard descriptor >= 0 else { throw StoreError.lockUnavailable }
        defer { _ = Darwin.close(descriptor) }

        var fileLock = Darwin.flock()
        fileLock.l_type = Int16(F_WRLCK)
        fileLock.l_whence = Int16(SEEK_SET)
        fileLock.l_start = 0
        fileLock.l_len = 0
        guard Darwin.fchmod(descriptor, mode_t(0o600)) == 0,
              Darwin.fcntl(descriptor, F_SETLKW, &fileLock) == 0 else {
            throw StoreError.lockUnavailable
        }
        defer {
            var unlock = fileLock
            unlock.l_type = Int16(F_UNLCK)
            _ = Darwin.fcntl(descriptor, F_SETLK, &unlock)
        }
        return try operation()
    }

    private static func prunePendingRequests(
        in directoryURL: URL,
        keeping maximumCount: Int
    ) throws {
        let fileManager = FileManager.default
        let entries = try fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: []
        )
        let removableEntries = entries.filter { $0.lastPathComponent != lockFileName }
        let excessCount = removableEntries.count - maximumCount
        guard excessCount > 0 else { return }

        let oldestEntries = removableEntries.sorted { first, second in
            let firstValues = try? first.resourceValues(forKeys: [.contentModificationDateKey])
            let firstDate = firstValues?.contentModificationDate ?? .distantPast
            let secondValues = try? second.resourceValues(forKeys: [.contentModificationDateKey])
            let secondDate = secondValues?.contentModificationDate ?? .distantPast
            return firstDate < secondDate
        }
        for entry in oldestEntries.prefix(excessCount) {
            try fileManager.removeItem(at: entry)
        }
    }
}

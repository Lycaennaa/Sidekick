import Darwin
import Foundation

nonisolated enum FinderRequestRecordStore {
    private enum RequestPayload: Codable {
        case images(filePaths: [String])
        case voiceIsolation(action: String, filePath: String)

        private enum CodingKeys: String, CodingKey {
            case kind
            case filePaths
            case action
            case filePath
        }

        private enum Kind: String, Codable {
            case images
            case voiceIsolation
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            switch try container.decode(Kind.self, forKey: .kind) {
            case .images:
                guard !container.contains(.action), !container.contains(.filePath) else {
                    throw DecodingError.dataCorrupted(.init(
                        codingPath: decoder.codingPath,
                        debugDescription: "Image requests cannot contain voice fields"
                    ))
                }
                self = .images(filePaths: try container.decode([String].self, forKey: .filePaths))
            case .voiceIsolation:
                guard !container.contains(.filePaths) else {
                    throw DecodingError.dataCorrupted(.init(
                        codingPath: decoder.codingPath,
                        debugDescription: "Voice requests cannot contain image fields"
                    ))
                }
                self = .voiceIsolation(
                    action: try container.decode(String.self, forKey: .action),
                    filePath: try container.decode(String.self, forKey: .filePath)
                )
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case let .images(filePaths):
                try container.encode(Kind.images, forKey: .kind)
                try container.encode(filePaths, forKey: .filePaths)
            case let .voiceIsolation(action, filePath):
                try container.encode(Kind.voiceIsolation, forKey: .kind)
                try container.encode(action, forKey: .action)
                try container.encode(filePath, forKey: .filePath)
            }
        }
    }

    private struct StoredRequest: Codable {
        let payload: RequestPayload

        private enum CodingKeys: String, CodingKey {
            case payload
            case imagePaths
        }

        init(payload: RequestPayload) {
            self.payload = payload
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if container.contains(.payload) {
                guard !container.contains(.imagePaths) else {
                    throw DecodingError.dataCorrupted(.init(
                        codingPath: decoder.codingPath,
                        debugDescription: "Request cannot contain both tagged and legacy payloads"
                    ))
                }
                payload = try container.decode(RequestPayload.self, forKey: .payload)
            } else {
                payload = .images(filePaths: try container.decode([String].self, forKey: .imagePaths))
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(payload, forKey: .payload)
        }
    }

    struct VoiceIsolationRequestRecord: Equatable {
        let action: String
        let sourceURL: URL
    }

    private enum StoreError: Error {
        case invalidDirectory
        case lockUnavailable
    }

    static let maximumImageCount = 512
    static let maximumPendingRequestCount = 64
    private static let maximumRecordSize = 256 * 1024
    static let maximumPendingRequestAge: TimeInterval = 24 * 60 * 60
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
    static func cleanupStaleRequests(requestDirectoryURL: URL? = nil) {
        guard let directoryURL = requestDirectoryURL ?? defaultDirectoryURL else { return }
        do {
            try prepareDirectory(directoryURL)
            try withExclusiveLock(in: directoryURL) {
                try prunePendingRequests(in: directoryURL, keeping: maximumPendingRequestCount)
            }
        } catch {
            return
        }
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
        guard let record = imageRequestRecord(for: imageURLs) else { return nil }
        return writeRequestRecord(record, requestDirectoryURL: requestDirectoryURL)
    }

    static func canCreateRequest(
        for imageURLs: [URL],
        requestDirectoryURL: URL? = nil
    ) -> Bool {
        guard requestDirectoryURL ?? defaultDirectoryURL != nil,
              let record = imageRequestRecord(for: imageURLs),
              encodedRecordData(for: record) != nil else {
            return false
        }
        return true
    }

    static func createVoiceIsolationRequest(
        action: String,
        for sourceURL: URL,
        requestDirectoryURL: URL
    ) -> String? {
        let standardizedURL = sourceURL.standardizedFileURL
        guard !action.isEmpty,
              standardizedURL.isFileURL,
              standardizedURL.path.hasPrefix("/") else {
            return nil
        }
        let record = StoredRequest(
            payload: .voiceIsolation(action: action, filePath: standardizedURL.path)
        )
        return writeRequestRecord(record, requestDirectoryURL: requestDirectoryURL)
    }

    private static func imageRequestRecord(for imageURLs: [URL]) -> StoredRequest? {
        let standardizedURLs = imageURLs.map(\.standardizedFileURL)
        guard !standardizedURLs.isEmpty,
              standardizedURLs.count <= maximumImageCount,
              Set(standardizedURLs.map(\.path)).count == standardizedURLs.count,
              standardizedURLs.allSatisfy({ $0.isFileURL && $0.path.hasPrefix("/") }) else {
            return nil
        }
        return StoredRequest(payload: .images(filePaths: standardizedURLs.map(\.path)))
    }

    private static func encodedRecordData(for record: StoredRequest) -> Data? {
        guard let recordData = try? JSONEncoder().encode(record),
              !recordData.isEmpty,
              recordData.count <= maximumRecordSize else {
            return nil
        }
        return recordData
    }

    private static func writeRequestRecord(
        _ record: StoredRequest,
        requestDirectoryURL: URL
    ) -> String? {
        guard let recordData = encodedRecordData(for: record) else { return nil }
        do {
            try prepareDirectory(requestDirectoryURL)
            return try withExclusiveLock(in: requestDirectoryURL) {
                try prunePendingRequests(
                    in: requestDirectoryURL,
                    keeping: maximumPendingRequestCount - 1
                )
                let requestID = UUID().uuidString.lowercased()
                let requestFileURL = recordURL(for: requestID, in: requestDirectoryURL)
                do {
                    try recordData.write(to: requestFileURL, options: .atomic)
                    try FileManager.default.setAttributes(
                        [.posixPermissions: 0o600],
                        ofItemAtPath: requestFileURL.path
                    )
                } catch {
                    try? FileManager.default.removeItem(at: requestFileURL)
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
        guard let record = consumeStoredRequest(
            withID: requestID,
            requestDirectoryURL: requestDirectoryURL
        ),
        case let .images(filePaths: requestPaths) = record.payload,
        !requestPaths.isEmpty,
        requestPaths.count <= maximumImageCount,
        requestPaths.allSatisfy({ $0.hasPrefix("/") }),
        Set(requestPaths).count == requestPaths.count else {
            return nil
        }
        return requestPaths.map { URL(fileURLWithPath: $0).standardizedFileURL }
    }

    static func consumeVoiceIsolationRequest(
        withID requestID: String,
        requestDirectoryURL: URL
    ) -> VoiceIsolationRequestRecord? {
        guard let record = consumeStoredRequest(
            withID: requestID,
            requestDirectoryURL: requestDirectoryURL
        ),
        case let .voiceIsolation(action: action, filePath: path) = record.payload,
        !action.isEmpty,
        path.hasPrefix("/") else {
            return nil
        }
        return VoiceIsolationRequestRecord(
            action: action,
            sourceURL: URL(fileURLWithPath: path).standardizedFileURL
        )
    }

    private static func consumeStoredRequest(
        withID requestID: String,
        requestDirectoryURL: URL
    ) -> StoredRequest? {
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
                return try JSONDecoder().decode(
                    StoredRequest.self,
                    from: Data(contentsOf: claimedURL, options: .mappedIfSafe)
                )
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
        let managedEntries = entries.filter {
            $0.pathExtension == recordExtension || $0.pathExtension == "claim"
        }
        let staleDate = Date().addingTimeInterval(-maximumPendingRequestAge)
        var pendingEntries: [(url: URL, date: Date)] = []
        for entry in managedEntries {
            if entry.pathExtension == "claim" {
                // A claim visible while this lock is held was left by a terminated process.
                try fileManager.removeItem(at: entry)
                continue
            }

            let values = try? entry.resourceValues(forKeys: [.contentModificationDateKey])
            let modificationDate = values?.contentModificationDate ?? .distantPast
            if modificationDate < staleDate {
                try fileManager.removeItem(at: entry)
            } else {
                pendingEntries.append((entry, modificationDate))
            }
        }

        let excessCount = pendingEntries.count - maximumCount
        guard excessCount > 0 else { return }

        let oldestEntries = pendingEntries.sorted { $0.date < $1.date }
        for entry in oldestEntries.prefix(excessCount) {
            try fileManager.removeItem(at: entry.url)
        }
    }
}

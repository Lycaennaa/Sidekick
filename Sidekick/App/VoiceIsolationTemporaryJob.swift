import Darwin
import Foundation
import OSLog

nonisolated private enum VoiceIsolationTemporaryRootError: Error {
    case unavailable
}

nonisolated private struct VoiceIsolationTemporaryRoot {
    let url: URL
    var availabilityProbeURL: URL { url.deletingLastPathComponent().standardizedFileURL }
    let isOwned: Bool

    private static let logger = Logger(subsystem: "Sidekick", category: "VoiceIsolation")

    static func create(
        appropriateFor sourceURL: URL,
        overrideURL: URL?,
        fileManager: FileManager
    ) throws -> Self {
        let url: URL
        if let overrideURL {
            url = overrideURL
            try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        } else {
            url = try fileManager.url(
                for: .itemReplacementDirectory,
                in: .userDomainMask,
                appropriateFor: sourceURL,
                create: true
            )
        }
        let isOwned = overrideURL == nil
        return Self(url: url, isOwned: isOwned)
    }

    static func isAvailableDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        guard fileManager.fileExists(atPath: url.path),
              let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
            return false
        }
        return values.isDirectory == true && values.isSymbolicLink != true
    }
    func isAvailable(fileManager: FileManager) -> Bool {
        Self.isAvailableDirectory(url, fileManager: fileManager) ||
            isAvailabilityProbeAvailable(fileManager: fileManager)
    }

    private func isAvailabilityProbeAvailable(fileManager: FileManager) -> Bool {
        fileManager.fileExists(atPath: availabilityProbeURL.path)
    }

    func removeIfEmpty(fileManager: FileManager) throws -> Bool {
        guard isOwned else { return true }
        var rootInfo = stat()
        guard lstat(url.path, &rootInfo) == 0 else {
            let errorCode = errno
            if errorCode == ENOENT {
                guard isAvailabilityProbeAvailable(fileManager: fileManager) else {
                    throw VoiceIsolationTemporaryRootError.unavailable
                }
                return true
            }
            throw POSIXError(POSIXErrorCode(rawValue: errorCode) ?? .EIO)
        }
        guard (rootInfo.st_mode & S_IFMT) == S_IFDIR else {
            throw VoiceIsolationTemporaryRootError.unavailable
        }
        if Darwin.rmdir(url.path) == 0 { return true }

        let errorCode = errno
        if errorCode == ENOTEMPTY || errorCode == EEXIST { return false }
        if errorCode == ENOENT {
            guard isAvailabilityProbeAvailable(fileManager: fileManager) else {
                throw VoiceIsolationTemporaryRootError.unavailable
            }
            return true
        }
        throw POSIXError(POSIXErrorCode(rawValue: errorCode) ?? .EIO)
    }
    func rollbackAfterSetupFailure(fileManager: FileManager) {
        guard isOwned else { return }
        do {
            let removed = try removeIfEmpty(fileManager: fileManager)
            if !removed {
                Self.logger.error("Could not remove a nonempty temp root after setup failed.")
            }
        } catch {
            Self.logger.error("Could not remove a temp root after setup failed.")
        }
    }
}

nonisolated struct VoiceIsolationTemporaryJob {
    private struct Manifest: Codable {
        let identifier: String
        let directoryPath: String
        let temporaryRootPath: String
        let ownsTemporaryRoot: Bool?
    }

    private enum CleanupError: Error {
        case invalidJob
        case missingApplicationSupportDirectory
    }

    private final class OwnerLock: Sendable {
        let fileDescriptor: Int32

        init(fileDescriptor: Int32) {
            self.fileDescriptor = fileDescriptor
        }

        deinit {
            _ = Darwin.close(fileDescriptor)
        }
    }

    private static let directoryPrefix = ".sidekick-voice-isolation-"
    private static let markerName = ".sidekick-voice-isolation-owner"
    static let registryLockFileName = ".voice-isolation-registry.lock"
    private static let logger = Logger(subsystem: "Sidekick", category: "VoiceIsolation")

    let identifier: UUID
    let directoryURL: URL
    private let temporaryRoot: VoiceIsolationTemporaryRoot
    private let manifestURL: URL
    private let lockURL: URL
    private let fileManager: FileManager
    private let ownerLock: OwnerLock

    init(
        sourceURL: URL,
        registryRoot: URL? = nil,
        temporaryDirectoryURL: URL? = nil,
        fileManager: FileManager = .default
    ) throws {
        let identifier = UUID()
        let temporaryRoot = try VoiceIsolationTemporaryRoot.create(
            appropriateFor: sourceURL,
            overrideURL: temporaryDirectoryURL,
            fileManager: fileManager
        )
        let temporaryRootURL = temporaryRoot.url
        var setupCommitted = false
        defer { if !setupCommitted { temporaryRoot.rollbackAfterSetupFailure(fileManager: fileManager) } }

        let directoryURL = temporaryRootURL.appendingPathComponent(
            Self.directoryName(for: identifier),
            isDirectory: true
        )
        let resolvedRegistryRoot = try registryRoot ?? Self.defaultRegistryRoot(using: fileManager)
        try fileManager.createDirectory(at: resolvedRegistryRoot, withIntermediateDirectories: true)
        let manifestURL = Self.manifestURL(for: identifier, in: resolvedRegistryRoot)
        let lockURL = Self.lockURL(for: identifier, in: resolvedRegistryRoot)
        let manifestData = try Self.encodeManifest(
            for: identifier,
            directoryURL: directoryURL,
            temporaryRootURL: temporaryRootURL,
            ownsTemporaryRoot: temporaryRoot.isOwned
        )
        let ownerLock = try Self.withRegistryLock(in: resolvedRegistryRoot, fileManager: fileManager) {
            let ownerLock = try Self.createOwnerLock(at: lockURL)
            do {
                try manifestData.write(to: manifestURL, options: .atomic)
                try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: false)
                try Data(identifier.uuidString.utf8).write(
                    to: directoryURL.appendingPathComponent(Self.markerName),
                    options: .atomic
                )
            } catch {
                try? Self.removeJobDirectory(
                    directoryURL,
                    expectedIdentifier: identifier,
                    temporaryRoot: temporaryRoot,
                    fileManager: fileManager
                )
                if !fileManager.fileExists(atPath: directoryURL.path),
                   temporaryRoot.isAvailable(fileManager: fileManager),
                   (try? temporaryRoot.removeIfEmpty(fileManager: fileManager)) == true {
                    try? fileManager.removeItem(at: manifestURL)
                    try? fileManager.removeItem(at: lockURL)
                }
                throw error
            }
            return ownerLock
        }

        self.identifier = identifier
        self.directoryURL = directoryURL
        self.temporaryRoot = temporaryRoot
        self.manifestURL = manifestURL
        self.lockURL = lockURL
        self.fileManager = fileManager
        self.ownerLock = ownerLock
        setupCommitted = true
    }

    func cleanup() throws {
        try withExtendedLifetime(ownerLock) {
            try Self.withRegistryLock(
                in: manifestURL.deletingLastPathComponent(),
                fileManager: fileManager
            ) {
                guard temporaryRoot.isAvailable(fileManager: fileManager) else {
                    throw VoiceIsolationTemporaryRootError.unavailable
                }
                try Self.removeJobDirectory(
                    directoryURL,
                    expectedIdentifier: identifier,
                    temporaryRoot: temporaryRoot,
                    fileManager: fileManager
                )
                guard try temporaryRoot.removeIfEmpty(fileManager: fileManager) else { return }
                if fileManager.fileExists(atPath: manifestURL.path) {
                    try fileManager.removeItem(at: manifestURL)
                }
                if fileManager.fileExists(atPath: lockURL.path) {
                    try fileManager.removeItem(at: lockURL)
                }
            }
        }
    }

    static func cleanupInterruptedJobs(
        in registryRoot: URL? = nil,
        fileManager: FileManager = .default
    ) throws {
        let resolvedRegistryRoot = try registryRoot ?? defaultRegistryRoot(using: fileManager)
        guard fileManager.fileExists(atPath: resolvedRegistryRoot.path) else { return }
        try withRegistryLock(in: resolvedRegistryRoot, fileManager: fileManager) {
            let entries = try fileManager.contentsOfDirectory(
                at: resolvedRegistryRoot,
                includingPropertiesForKeys: nil,
                options: []
            )

            for manifestURL in entries where manifestURL.pathExtension == "plist" {
                guard let expectedIdentifier = UUID(
                    uuidString: manifestURL.deletingPathExtension().lastPathComponent
                ) else {
                    continue
                }
                let lockURL = Self.lockURL(for: expectedIdentifier, in: resolvedRegistryRoot)
                guard let lockDescriptor = Self.acquireCleanupLock(at: lockURL) else { continue }
                defer { _ = Darwin.close(lockDescriptor) }

                do {
                    let data = try Data(contentsOf: manifestURL)
                    let manifest = try PropertyListDecoder().decode(Manifest.self, from: data)
                    guard manifest.identifier == expectedIdentifier.uuidString else {
                        throw CleanupError.invalidJob
                    }
                    let directoryURL = URL(
                        fileURLWithPath: manifest.directoryPath,
                        isDirectory: true
                    ).standardizedFileURL
                    let temporaryRoot = VoiceIsolationTemporaryRoot(
                        url: URL(
                            fileURLWithPath: manifest.temporaryRootPath,
                            isDirectory: true
                        ).standardizedFileURL,
                        isOwned: manifest.ownsTemporaryRoot == true
                    )
                    guard directoryURL.lastPathComponent == directoryName(for: expectedIdentifier),
                          directoryURL.deletingLastPathComponent() == temporaryRoot.url else {
                        throw CleanupError.invalidJob
                    }
                    try removeJobDirectory(
                        directoryURL,
                        expectedIdentifier: expectedIdentifier,
                        temporaryRoot: temporaryRoot,
                        fileManager: fileManager
                    )
                    guard try temporaryRoot.removeIfEmpty(fileManager: fileManager) else { continue }
                    try fileManager.removeItem(at: manifestURL)
                    try fileManager.removeItem(at: lockURL)
                } catch {
                    logger.error("Could not remove an interrupted voice isolation job.")
                }
            }

            try cleanupOrphanedLocks(in: resolvedRegistryRoot, fileManager: fileManager)
        }
    }

    static func withRegistryLock<Result>(
        in registryRoot: URL,
        fileManager: FileManager,
        operation: () throws -> Result
    ) throws -> Result {
        guard VoiceIsolationTemporaryRoot.isAvailableDirectory(registryRoot, fileManager: fileManager) else {
            throw CleanupError.invalidJob
        }
        let lockURL = registryRoot.appendingPathComponent(registryLockFileName)
        let descriptor = Darwin.open(
            lockURL.path,
            O_CREAT | O_RDWR | O_NOFOLLOW,
            mode_t(S_IRUSR | S_IWUSR)
        )
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let lock = OwnerLock(fileDescriptor: descriptor)
        while flock(descriptor, LOCK_EX) != 0 {
            let errorCode = errno
            guard errorCode == EINTR else {
                throw POSIXError(POSIXErrorCode(rawValue: errorCode) ?? .EIO)
            }
        }
        return try withExtendedLifetime(lock) {
            try operation()
        }
    }

    private static func encodeManifest(
        for identifier: UUID,
        directoryURL: URL,
        temporaryRootURL: URL,
        ownsTemporaryRoot: Bool
    ) throws -> Data {
        try PropertyListEncoder().encode(
            Manifest(
                identifier: identifier.uuidString,
                directoryPath: directoryURL.path,
                temporaryRootPath: temporaryRootURL.path,
                ownsTemporaryRoot: ownsTemporaryRoot
            )
        )
    }

    private static func defaultRegistryRoot(using fileManager: FileManager) throws -> URL {
        guard let applicationSupportURL = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            throw CleanupError.missingApplicationSupportDirectory
        }
        let applicationName = Bundle.main.bundleIdentifier ?? "Sidekick"
        return applicationSupportURL
            .appendingPathComponent(applicationName, isDirectory: true)
            .appendingPathComponent("VoiceIsolationJobs", isDirectory: true)
    }

    private static func directoryName(for identifier: UUID) -> String {
        directoryPrefix + identifier.uuidString
    }

    private static func manifestURL(for identifier: UUID, in registryRoot: URL) -> URL {
        registryRoot
            .appendingPathComponent(identifier.uuidString)
            .appendingPathExtension("plist")
    }

    private static func lockURL(for identifier: UUID, in registryRoot: URL) -> URL {
        registryRoot
            .appendingPathComponent(identifier.uuidString)
            .appendingPathExtension("lock")
    }

    private static func createOwnerLock(at url: URL) throws -> OwnerLock {
        let descriptor = Darwin.open(
            url.path,
            O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW,
            mode_t(S_IRUSR | S_IWUSR)
        )
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let errorCode = errno
            _ = Darwin.close(descriptor)
            _ = Darwin.unlink(url.path)
            throw POSIXError(POSIXErrorCode(rawValue: errorCode) ?? .EIO)
        }
        return OwnerLock(fileDescriptor: descriptor)
    }

    private static func acquireCleanupLock(at url: URL) -> Int32? {
        let descriptor = Darwin.open(url.path, O_RDWR | O_NOFOLLOW)
        guard descriptor >= 0 else { return nil }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            _ = Darwin.close(descriptor)
            return nil
        }
        return descriptor
    }

    private static func cleanupOrphanedLocks(
        in registryRoot: URL,
        fileManager: FileManager
    ) throws {
        let entries = try fileManager.contentsOfDirectory(
            at: registryRoot,
            includingPropertiesForKeys: nil,
            options: []
        )
        let manifestIdentifiers = Set(
            entries
                .filter { $0.pathExtension == "plist" }
                .map { $0.deletingPathExtension().lastPathComponent }
        )
        for lockURL in entries where lockURL.pathExtension == "lock" {
            let identifier = lockURL.deletingPathExtension().lastPathComponent
            guard UUID(uuidString: identifier) != nil,
                  !manifestIdentifiers.contains(identifier),
                  let lockDescriptor = acquireCleanupLock(at: lockURL) else {
                continue
            }
            defer { _ = Darwin.close(lockDescriptor) }
            try fileManager.removeItem(at: lockURL)
        }
    }

    private static func removeJobDirectory(
        _ directoryURL: URL,
        expectedIdentifier: UUID,
        temporaryRoot: VoiceIsolationTemporaryRoot,
        fileManager: FileManager
    ) throws {
        guard fileManager.fileExists(atPath: directoryURL.path) else {
            guard temporaryRoot.isAvailable(fileManager: fileManager) else {
                throw VoiceIsolationTemporaryRootError.unavailable
            }
            return
        }
        let values = try directoryURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw CleanupError.invalidJob
        }

        let markerURL = directoryURL.appendingPathComponent(markerName)
        if fileManager.fileExists(atPath: markerURL.path) {
            let markerIdentifier = try String(contentsOf: markerURL, encoding: .utf8)
            guard markerIdentifier == expectedIdentifier.uuidString else {
                throw CleanupError.invalidJob
            }
        } else {
            let contents = try fileManager.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: nil,
                options: []
            )
            guard contents.isEmpty else { throw CleanupError.invalidJob }
        }
        try fileManager.removeItem(at: directoryURL)
    }
}

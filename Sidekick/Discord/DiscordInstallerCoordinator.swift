import CryptoKit
import Foundation

enum DiscordInstallerCoordinatorError: LocalizedError {
    case temporaryDownloadCleanupFailed(path: String, operation: String)
    case installationRecordSaveFailed
    case watchedFolderLimitReached(Int)

    var errorDescription: String? {
        switch self {
        case .temporaryDownloadCleanupFailed(let path, let operation):
            "The temporary Equicord download remains at \(path). \(operation)"
        case .installationRecordSaveFailed:
            "Equicord was installed, but Sidekick could not save its version and installation date."
        case .watchedFolderLimitReached(let limit):
            "You can watch up to \(limit) folders. Remove a watched folder before adding another."
        }
    }
}

enum EquicordBuildChannel: String, Codable, Equatable, Sendable {
    case release
    case development
}

struct EquicordInstallationRecord: Codable, Equatable, Sendable {
    let channel: EquicordBuildChannel
    let version: String
    let installedAt: Date
    let releasePublishedAt: Date?
    let verifiedSHA256: String?
    let attestationStatus: EquicordReleaseAttestationStatus?
    let sourceCommit: String?
    let sourceCommitDate: Date?
}

private struct EquicordInstallationManifest: Codable {
    let formatVersion: Int
    let record: EquicordInstallationRecord

    init(record: EquicordInstallationRecord) {
        formatVersion = 1
        self.record = record
    }
}

@MainActor
final class DiscordInstallerCoordinator {
    typealias DownloadLatest = @Sendable () async throws -> EquicordReleaseArtifact
    typealias ApplyPatch = @Sendable (
        DiscordInstallTarget,
        EquicordReleaseArtifact,
        DiscordPatchOperation
    ) throws -> Void

    private struct ActivePatch {
        let generation: UInt64
        let operation: DiscordPatchOperation
        let task: Task<Date, Error>
    }

    private struct CompletedPatch {
        let date: Date
        let operation: DiscordPatchOperation
    }

    private let downloadLatest: DownloadLatest
    private let applyPatch: ApplyPatch
    private let sourceBuilder: EquicordSourceBuilder
    private let userDefaults: UserDefaults
    private var operationGeneration: UInt64 = 0
    private var patchTask: ActivePatch?

    init(
        downloadLatest: @escaping DownloadLatest = {
            try await EquicordReleaseDownloader().downloadLatest()
        },
        applyPatch: @escaping ApplyPatch = { target, artifact, operation in
            try DiscordAppPatcher.install(target: target, artifact: artifact, operation: operation)
        },
        sourceBuilder: EquicordSourceBuilder = EquicordSourceBuilder(),
        userDefaults: UserDefaults = .standard
    ) {
        self.downloadLatest = downloadLatest
        self.applyPatch = applyPatch
        self.sourceBuilder = sourceBuilder
        self.userDefaults = userDefaults
    }

    var sourceDirectoryURL: URL { sourceBuilder.sourceDirectoryURL }
    var commandLogURL: URL { sourceBuilder.commandLogURL }
    var hasRetainedSource: Bool { sourceBuilder.hasSource }
    var hasCommandLog: Bool { sourceBuilder.hasCommandLog }
    var canUseCorepackPnpm: Bool { sourceBuilder.canUseCorepackPnpm }

    func retainedUserPluginNames() throws -> [String] {
        try sourceBuilder.retainedUserPluginNames()
    }
    func userPlugins() throws -> [EquicordUserPlugin] {
        try sourceBuilder.userPlugins()
    }

    @discardableResult
    func importUserPlugin(from sourceURL: URL) async throws -> EquicordUserPlugin {
        try await sourceBuilder.importUserPlugin(from: sourceURL)
    }

    func setUserPluginEnabled(_ isEnabled: Bool, for plugin: EquicordUserPlugin) throws {
        try sourceBuilder.setUserPluginEnabled(isEnabled, for: plugin)
    }

    func removeUserPlugin(_ plugin: EquicordUserPlugin) async throws {
        try await sourceBuilder.removeUserPlugin(plugin)
    }


    func userPluginFolderURL(for plugin: EquicordUserPlugin) throws -> URL {
        try sourceBuilder.userPluginFolderURL(for: plugin)
    }

    func scanUserPlugins(
        in roots: [URL],
        managedPlugins: [EquicordUserPlugin]
    ) async throws -> EquicordUserPluginScanResult {
        let managedFolders = try managedPlugins.map { plugin in
            EquicordUserPluginManagedFolder(
                name: plugin.name,
                directoryURL: try sourceBuilder.userPluginFolderURL(for: plugin)
            )
        }
        return try await sourceBuilder.scanUserPlugins(in: roots, managedFolders: managedFolders)
    }

    func synchronizeUserPlugins(
        _ selections: [EquicordUserPluginSyncSelection]
    ) async throws -> [EquicordUserPluginSyncOutcome] {
        try await sourceBuilder.synchronizeUserPlugins(selections)
    }

    func watchedUserPluginFolders() -> [URL] {
        let paths = userDefaults.stringArray(forKey: Self.userPluginWatchFoldersKey) ?? []
        var seenPaths = Set<String>()
        var folders = [URL]()
        for path in paths where path.hasPrefix("/") {
            let folder = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            guard seenPaths.insert(folder.path).inserted else { continue }
            folders.append(folder)
            if folders.count == EquicordUserPluginScanner.maximumWatchedRoots { break }
        }
        return folders.sorted {
            $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }
    }

    func addWatchedUserPluginFolder(_ folderURL: URL) throws {
        let folder = folderURL.standardizedFileURL
        guard EquicordUserPluginScanner.isWatchableDirectory(at: folder) else {
            throw EquicordUserPluginStoreError.unsafePath(folder.path)
        }
        var paths = watchedUserPluginFolders().map(\.path)
        guard !paths.contains(folder.path) else { return }
        guard paths.count < EquicordUserPluginScanner.maximumWatchedRoots else {
            throw DiscordInstallerCoordinatorError.watchedFolderLimitReached(
                EquicordUserPluginScanner.maximumWatchedRoots
            )
        }
        paths.append(folder.path)
        userDefaults.set(paths, forKey: Self.userPluginWatchFoldersKey)
    }

    func removeWatchedUserPluginFolder(_ folderURL: URL) {
        let path = folderURL.standardizedFileURL.path
        let paths = watchedUserPluginFolders().map(\.path).filter { $0 != path }
        userDefaults.set(paths, forKey: Self.userPluginWatchFoldersKey)
    }

    func installationRecord(for target: DiscordInstallTarget) -> EquicordInstallationRecord? {
        if let snapshot = try? DiscordRestoreCleanup.FileSnapshot.read(target.installationMetadataURL),
           snapshot.size > 0,
           snapshot.size <= 64 * 1024,
           let data = try? Data(contentsOf: target.installationMetadataURL),
           let manifest = try? JSONDecoder().decode(EquicordInstallationManifest.self, from: data),
           manifest.formatVersion == 1 {
            return manifest.record
        }
        guard let data = userDefaults.data(forKey: Self.recordKey(for: target)) else { return nil }
        return try? JSONDecoder().decode(EquicordInstallationRecord.self, from: data)
    }

    func install(
        target: DiscordInstallTarget,
        channel: EquicordBuildChannel = .release,
        useCorepackPnpm: Bool = false,
        progress: @escaping (String) -> Void = { _ in }
    ) async throws -> String {
        try await performInstall(
            target: target,
            channel: channel,
            progress: progress,
            createArtifact: {
                switch channel {
                case .release:
                    try await downloadLatest()
                case .development:
                    try await sourceBuilder.build(
                        useCorepackPnpm: useCorepackPnpm,
                        progress: progress
                    )
                }
            }
        )
    }

    private func performInstall(
        target: DiscordInstallTarget,
        channel: EquicordBuildChannel,
        progress: @escaping (String) -> Void,
        createArtifact: () async throws -> EquicordReleaseArtifact
    ) async throws -> String {
        let generation = try await beginOperation()
        try Task.checkCancellation()
        guard generation == operationGeneration else { throw CancellationError() }
        guard let resolvedTarget = try? DiscordInstallTarget.resolve(target.applicationURL),
              resolvedTarget == target else {
            throw DiscordAppPatcherError.applicationChanged
        }

        let artifact: EquicordReleaseArtifact
        do {
            artifact = try await createArtifact()
        } catch {
            guard !Task.isCancelled, generation == operationGeneration else {
                throw CancellationError()
            }
            throw error
        }

        do {
            try Task.checkCancellation()
            guard generation == operationGeneration else { throw CancellationError() }
            progress("Installing Equicord into Discord…")
            let applyPatch = self.applyPatch
            let completion = try await runPatch(generation: generation) { operation in
                try applyPatch(target, artifact, operation)
            }
            try saveInstallationRecord(
                target: target,
                artifact: artifact,
                channel: channel,
                completion: completion,
                generation: generation
            )
        } catch {
            try await removeTemporaryArtifact(
                artifact,
                operation: "The installation failed: \(error.localizedDescription)"
            )
            throw error
        }

        try await removeTemporaryArtifact(
            artifact,
            operation: "Equicord was installed, but temporary download cleanup failed."
        )
        return artifact.version
    }

    func repairBackupName(target: DiscordInstallTarget) async throws {
        let generation = try await beginOperation()
        try Task.checkCancellation()
        _ = try await runPatch(generation: generation) { operation in
            try DiscordAppPatcher.repairBackupName(target: target, operation: operation)
        }
    }

    func uninstall(target: DiscordInstallTarget) async throws {
        let generation = try await beginOperation()
        try Task.checkCancellation()
        _ = try await runPatch(generation: generation) { operation in
            try DiscordAppPatcher.uninstall(target: target, operation: operation)
        }
        if DiscordAppPatcher.state(for: target) == .ready {
            userDefaults.removeObject(forKey: Self.recordKey(for: target))
        }
    }

    func pullLatestSource(progress: @escaping (String) -> Void = { _ in }) async throws -> EquicordSourceRevision {
        let generation = try await beginOperation()
        try Task.checkCancellation()
        guard generation == operationGeneration else { throw CancellationError() }
        let revision = try await sourceBuilder.pullLatestSource(progress: progress)
        try Task.checkCancellation()
        guard generation == operationGeneration else { throw CancellationError() }
        return revision
    }

    func cancelActiveOperation() {
        operationGeneration &+= 1
        if let patchTask, patchTask.operation.requestCancellation() {
            patchTask.task.cancel()
        }
        sourceBuilder.cancel()
    }

    private func beginOperation() async throws -> UInt64 {
        operationGeneration &+= 1
        let generation = operationGeneration
        if let currentPatch = patchTask {
            if currentPatch.operation.requestCancellation() {
                currentPatch.task.cancel()
            }
            _ = try? await currentPatch.task.value
            guard !Task.isCancelled, operationGeneration == generation else {
                throw CancellationError()
            }
            if patchTask?.generation == currentPatch.generation {
                patchTask = nil
            }
        }
        return generation
    }

    private func runPatch(
        generation: UInt64,
        operation: @escaping @Sendable (DiscordPatchOperation) throws -> Void
    ) async throws -> CompletedPatch {
        guard !Task.isCancelled, operationGeneration == generation else {
            throw CancellationError()
        }
        let patchOperation = DiscordPatchOperation()
        let worker = Task.detached(priority: .userInitiated) {
            try operation(patchOperation)
            return Date()
        }
        patchTask = ActivePatch(generation: generation, operation: patchOperation, task: worker)
        let completionDate: Date
        do {
            completionDate = try await worker.value
        } catch {
            if patchTask?.generation == generation {
                patchTask = nil
            }
            throw error
        }
        if patchTask?.generation == generation {
            patchTask = nil
        }
        return CompletedPatch(date: completionDate, operation: patchOperation)
    }

    private func saveInstallationRecord(
        target: DiscordInstallTarget,
        artifact: EquicordReleaseArtifact,
        channel: EquicordBuildChannel,
        completion: CompletedPatch,
        generation: UInt64
    ) throws {
        guard generation == operationGeneration || completion.operation.isCommitAdmitted,
              let currentTarget = try? DiscordInstallTarget.resolve(target.applicationURL),
              currentTarget == target,
              DiscordAppPatcher.state(for: target) == .installed else {
            throw CancellationError()
        }
        let key = Self.recordKey(for: target)
        if let existingData = userDefaults.data(forKey: key),
           let existing = try? JSONDecoder().decode(EquicordInstallationRecord.self, from: existingData),
           existing.installedAt > completion.date {
            return
        }
        let record = EquicordInstallationRecord(
            channel: channel,
            version: artifact.version,
            installedAt: completion.date,
            releasePublishedAt: artifact.releasePublishedAt,
            verifiedSHA256: artifact.verifiedSHA256,
            attestationStatus: artifact.attestationStatus,
            sourceCommit: artifact.sourceCommit,
            sourceCommitDate: artifact.sourceCommitDate
        )
        do {
            let recordData = try JSONEncoder().encode(record)
            let manifestData = try JSONEncoder().encode(EquicordInstallationManifest(record: record))
            try manifestData.write(to: target.installationMetadataURL, options: .atomic)
            userDefaults.set(recordData, forKey: key)
        } catch {
            throw DiscordInstallerCoordinatorError.installationRecordSaveFailed
        }

    }
    static let userPluginWatchFoldersKey = "Equicord.userPluginWatchFolders"

    private static func recordKey(for target: DiscordInstallTarget) -> String {
        let identity = "\(target.bundleIdentifier)\n\(target.applicationURL.standardizedFileURL.path)"
        let digest = SHA256.hash(data: Data(identity.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return "Equicord.installation.\(digest)"
    }

    private func removeTemporaryArtifact(_ artifact: EquicordReleaseArtifact, operation: String) async throws {
        guard case .temporary = artifact.lifetime else { return }
        do {
            try await Task.detached(priority: .utility) {
                guard FileManager.default.fileExists(atPath: artifact.fileURL.path) else { return }
                try FileManager.default.removeItem(at: artifact.fileURL)
            }.value
        } catch {
            throw DiscordInstallerCoordinatorError.temporaryDownloadCleanupFailed(
                path: artifact.fileURL.path,
                operation: operation
            )
        }
    }
}

import Foundation

@MainActor
final class DiscordInstallerUserPluginLifecycle {
    private let taskOwner: DiscordInstallerTaskOwner
    private let isShuttingDown: () -> Bool
    private let selectedTarget: () -> DiscordInstallTarget?
    private let canReinstallDevelopment: (DiscordInstallTarget) -> Bool
    private let onStatus: (String) -> Void
    private let clearCompletionStatus: () -> Void
    private let onError: (Error) -> Void
    private let performDevelopmentInstall: (DiscordInstallTarget) async -> Error?
    private var isTrackingSynchronization = false

    init(
        taskOwner: DiscordInstallerTaskOwner,
        isShuttingDown: @escaping () -> Bool,
        selectedTarget: @escaping () -> DiscordInstallTarget?,
        canReinstallDevelopment: @escaping (DiscordInstallTarget) -> Bool,
        onStatus: @escaping (String) -> Void,
        clearCompletionStatus: @escaping () -> Void,
        onError: @escaping (Error) -> Void,
        performDevelopmentInstall: @escaping (DiscordInstallTarget) async -> Error?
    ) {
        self.taskOwner = taskOwner
        self.isShuttingDown = isShuttingDown
        self.selectedTarget = selectedTarget
        self.canReinstallDevelopment = canReinstallDevelopment
        self.onStatus = onStatus
        self.clearCompletionStatus = clearCompletionStatus
        self.onError = onError
        self.performDevelopmentInstall = performDevelopmentInstall
    }

    func runTrackedSynchronization(
        _ operation: DiscordUserPluginSynchronization
    ) async throws -> EquicordUserPluginAutoSyncSummary {
        guard !isShuttingDown() else { throw CancellationError() }
        guard !taskOwner.isBusy else { throw EquicordSourceBuildError.sourceOperationInProgress }

        clearCompletionStatus()
        onStatus("Syncing watched userplugin changes…")
        isTrackingSynchronization = true
        defer { isTrackingSynchronization = false }

        return try await taskOwner.run(terminationBehavior: .finish) {
            do {
                return try await operation.run()
            } catch {
                self.onError(error)
                throw error
            }
        }
    }

    func runTrackedImport(
        _ operation: @escaping @MainActor () async throws -> EquicordUserPlugin
    ) async throws -> EquicordUserPlugin {
        guard !isShuttingDown() else { throw CancellationError() }
        guard !taskOwner.isBusy else { throw EquicordSourceBuildError.sourceOperationInProgress }

        clearCompletionStatus()
        onStatus("Adding userplugin…")
        return try await taskOwner.run(terminationBehavior: .cancel, operation: operation)
    }

    func runTrackedRemoval(
        of plugin: EquicordUserPlugin,
        operation: @escaping @MainActor () async throws -> Void
    ) async throws {
        guard !isShuttingDown() else { throw CancellationError() }
        guard !taskOwner.isBusy else { throw EquicordSourceBuildError.sourceOperationInProgress }

        clearCompletionStatus()
        onStatus("Removing userplugin \(plugin.name)…")
        try await taskOwner.run(terminationBehavior: .finish, operation: operation)
    }

    func automaticallyReinstallDevelopmentIfInstalled() async throws -> Bool {
        guard !isShuttingDown(),
              let target = selectedTarget(),
              canReinstallDevelopment(target) else {
            return false
        }

        if isTrackingSynchronization {
            try await reinstallDevelopment(for: target)
            return true
        }
        guard !taskOwner.isBusy else { return false }

        clearCompletionStatus()
        onStatus("Rebuilding Equicord Dev after watched userplugin changes…")
        let installTask = taskOwner.start(terminationBehavior: .finish) {
            do {
                try await self.reinstallDevelopment(for: target)
                return nil
            } catch {
                return error
            }
        }
        if let error = await installTask.value {
            throw error
        }
        return true
    }

    private func reinstallDevelopment(for target: DiscordInstallTarget) async throws {
        onStatus("Rebuilding Equicord Dev after watched userplugin changes…")
        if let error = await performDevelopmentInstall(target) {
            throw error
        }
    }
}
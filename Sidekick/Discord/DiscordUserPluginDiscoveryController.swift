import Foundation

@MainActor
final class EquicordUserPluginDiscoveryController {
    struct State {
        var candidates = [EquicordUserPluginCandidate]()
        var managedSHA256ByName = [String: String]()
        var statusMessage = ""
    }

    var onStateChange: ((State) -> Void)?
    var isSynchronizing: Bool { isSynchronizingChanges }
    private(set) var state = State()

    private let coordinator: DiscordInstallerCoordinator
    private let autoSynchronizer: EquicordUserPluginAutoSynchronizer
    private let onAutomaticDevReinstall: DiscordAutomaticDevReinstall
    private let runTrackedSynchronization: DiscordUserPluginSynchronizationRunner
    private var watchedFolders = [URL]()
    private var managedPlugins = [EquicordUserPlugin]()
    private var discoveryTask: Task<Void, Never>?
    private var discoveryGeneration: UInt64 = 0
    private var discoveryDebounceTask: Task<Void, Never>?
    private var isSynchronizingChanges = false
    private var synchronizationGeneration: UInt64?
    private var refreshPendingAfterSync = false
    private var isStopped = false

    init(
        coordinator: DiscordInstallerCoordinator,
        onAutomaticDevReinstall: @escaping DiscordAutomaticDevReinstall,
        runTrackedSynchronization: @escaping DiscordUserPluginSynchronizationRunner = { operation in
            try await operation.run()
        }
    ) {
        self.coordinator = coordinator
        autoSynchronizer = EquicordUserPluginAutoSynchronizer(coordinator: coordinator)
        self.onAutomaticDevReinstall = onAutomaticDevReinstall
        self.runTrackedSynchronization = runTrackedSynchronization
    }

    func refresh(roots: [URL], managedPlugins: [EquicordUserPlugin]) {
        watchedFolders = roots
        self.managedPlugins = managedPlugins
        isStopped = false
        refreshDiscovery()
    }

    func resetFailures() {
        autoSynchronizer.resetFailures()
    }

    func scheduleRefresh() {
        guard !isStopped else { return }
        guard !isSynchronizingChanges else {
            refreshPendingAfterSync = true
            return
        }
        discoveryDebounceTask?.cancel()
        discoveryDebounceTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(500))
            } catch {
                return
            }
            self?.refreshDiscovery()
        }
    }

    func stop() {
        isStopped = true
        refreshPendingAfterSync = false
        discoveryDebounceTask?.cancel()
        guard !isSynchronizingChanges else { return }
        discoveryGeneration &+= 1
        discoveryTask?.cancel()
    }

    private func refreshDiscovery() {
        guard !isStopped else { return }
        guard !isSynchronizingChanges else {
            refreshPendingAfterSync = true
            return
        }
        discoveryGeneration &+= 1
        let generation = discoveryGeneration
        discoveryTask?.cancel()
        let roots = watchedFolders
        let managedPlugins = managedPlugins
        state.statusMessage = "Checking plugin folders…"
        onStateChange?(state)

        let coordinator = self.coordinator
        discoveryTask = Task { [weak self, coordinator] in
            do {
                let result = try await coordinator.scanUserPlugins(in: roots, managedPlugins: managedPlugins)
                guard let self, self.isCurrent(generation), !Task.isCancelled else { return }
                await self.applyScanResult(
                    result,
                    roots: roots,
                    managedPlugins: managedPlugins,
                    generation: generation
                )
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.isCurrent(generation), !Task.isCancelled else { return }
                self.state.candidates = []
                self.state.managedSHA256ByName = [:]
                self.state.statusMessage = error.localizedDescription
                self.onStateChange?(self.state)
            }
        }
    }

    private func applyScanResult(
        _ result: EquicordUserPluginScanResult,
        roots: [URL],
        managedPlugins: [EquicordUserPlugin],
        generation: UInt64
    ) async {
        guard isCurrent(generation), !Task.isCancelled else { return }
        state.candidates = result.candidates
        state.managedSHA256ByName = result.managedSHA256ByName
        state.statusMessage = roots.isEmpty
            ? "No watched folders. Add one to detect changes."
            : result.candidates.isEmpty
                ? "No plugin folders found."
                : "Found \(result.candidates.count) plugin folders."
        onStateChange?(state)

        isSynchronizingChanges = true
        synchronizationGeneration = generation
        defer {
            if synchronizationGeneration == generation {
                synchronizationGeneration = nil
                isSynchronizingChanges = false
                if refreshPendingAfterSync {
                    refreshPendingAfterSync = false
                    refreshDiscovery()
                }
            }
        }

        do {
            let summary = try await runTrackedSynchronization(DiscordUserPluginSynchronization {
                try await self.autoSynchronizer.synchronize(
                    candidates: result.candidates,
                    plugins: managedPlugins,
                    managedSHA256ByName: result.managedSHA256ByName,
                    isCurrent: { self.isCurrent(generation) },
                    onAutomaticDevReinstall: self.onAutomaticDevReinstall
                )
            })
            guard isCurrent(generation), !Task.isCancelled else { return }
            for outcome in summary.synchronized {
                state.managedSHA256ByName[outcome.name.lowercased()] = outcome.sha256
            }
            if !summary.messages.isEmpty {
                state.statusMessage = summary.messages.joined(separator: " ")
            }
        } catch {
            guard isCurrent(generation), !Task.isCancelled else { return }
            state.statusMessage = "Could not sync watched userplugin changes: \(error.localizedDescription)"
        }
        onStateChange?(state)
    }

    private func isCurrent(_ generation: UInt64) -> Bool {
        discoveryGeneration == generation && (!isStopped || synchronizationGeneration == generation)
    }
}

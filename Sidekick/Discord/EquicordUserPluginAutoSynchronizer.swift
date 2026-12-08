import Foundation

struct EquicordUserPluginSyncSelection: Sendable {
    let plugin: EquicordUserPlugin
    let candidate: EquicordUserPluginCandidate
    let expectedManagedSHA256: String
}

struct EquicordUserPluginAutoSyncSummary {
    let synchronized: [EquicordUserPluginSyncOutcome]
    let messages: [String]

    var enabledPluginNames: [String] {
        synchronized.filter(\.isEnabled).map(\.name)
    }
}
struct DiscordUserPluginSynchronization {
    private let operation: @MainActor () async throws -> EquicordUserPluginAutoSyncSummary

    init(_ operation: @escaping @MainActor () async throws -> EquicordUserPluginAutoSyncSummary) {
        self.operation = operation
    }

    func run() async throws -> EquicordUserPluginAutoSyncSummary {
        try await operation()
    }
}

typealias DiscordUserPluginSynchronizationRunner = @MainActor (DiscordUserPluginSynchronization) async throws -> EquicordUserPluginAutoSyncSummary

@MainActor
final class EquicordUserPluginAutoSynchronizer {
    private let coordinator: DiscordInstallerCoordinator
    private var failedSHA256BySourcePath = [String: String]()

    init(coordinator: DiscordInstallerCoordinator) {
        self.coordinator = coordinator
    }

    func resetFailures() {
        failedSHA256BySourcePath.removeAll()
    }

    private struct SynchronizationPlan {
        let selections: [EquicordUserPluginSyncSelection]
        var messages: [String]
    }

    func synchronize(
        candidates: [EquicordUserPluginCandidate],
        plugins: [EquicordUserPlugin],
        managedSHA256ByName: [String: String],
        isCurrent: @MainActor () -> Bool,
        onAutomaticDevReinstall: @MainActor () async throws -> Bool
    ) async throws -> EquicordUserPluginAutoSyncSummary {
        let plan = makePlan(
            candidates: candidates,
            plugins: plugins,
            managedSHA256ByName: managedSHA256ByName
        )
        guard !plan.selections.isEmpty else {
            return EquicordUserPluginAutoSyncSummary(synchronized: [], messages: plan.messages)
        }

        let outcomes = try await coordinator.synchronizeUserPlugins(plan.selections)
        guard isCurrent(), !Task.isCancelled else { throw CancellationError() }
        var messages = plan.messages
        let synchronized = recordOutcomes(
            outcomes,
            selections: plan.selections,
            messages: &messages
        )
        try await appendDevReinstallMessage(
            synchronized,
            messages: &messages,
            isCurrent: isCurrent,
            onAutomaticDevReinstall: onAutomaticDevReinstall
        )
        return EquicordUserPluginAutoSyncSummary(synchronized: synchronized, messages: messages)
    }

    private func makePlan(
        candidates: [EquicordUserPluginCandidate],
        plugins: [EquicordUserPlugin],
        managedSHA256ByName: [String: String]
    ) -> SynchronizationPlan {
        let candidatesByName = Dictionary(grouping: candidates) { $0.name.lowercased() }
        var selections = [EquicordUserPluginSyncSelection]()
        var messages = [String]()

        for plugin in plugins {
            let key = plugin.name.lowercased()
            guard let managedHash = managedSHA256ByName[key],
                  let matches = candidatesByName[key],
                  !matches.isEmpty else {
                continue
            }
            guard Set(matches.map(\.sha256)).count == 1 else {
                messages.append(
                    "\(plugin.name) has multiple watched sources with different hashes; no source was copied."
                )
                continue
            }
            guard let candidate = matches.min(by: {
                $0.sourceURL.path.localizedStandardCompare($1.sourceURL.path) == .orderedAscending
            }), candidate.sha256 != managedHash else {
                continue
            }

            let sourcePath = candidate.sourceURL.standardizedFileURL.path
            if failedSHA256BySourcePath[sourcePath] == candidate.sha256 {
                messages.append(
                    "\(plugin.name) still differs from its managed copy. Change the source or choose Resync to retry."
                )
                continue
            }
            selections.append(EquicordUserPluginSyncSelection(
                plugin: plugin,
                candidate: candidate,
                expectedManagedSHA256: managedHash
            ))
        }
        return SynchronizationPlan(selections: selections, messages: messages)
    }

    private func recordOutcomes(
        _ outcomes: [EquicordUserPluginSyncOutcome],
        selections: [EquicordUserPluginSyncSelection],
        messages: inout [String]
    ) -> [EquicordUserPluginSyncOutcome] {
        for outcome in outcomes {
            guard let selection = selections.first(where: { $0.plugin.name == outcome.name }) else { continue }
            let sourcePath = selection.candidate.sourceURL.standardizedFileURL.path
            switch outcome.completion {
            case .synchronized(let cleanupWarning):
                if let cleanupWarning {
                    messages.append("\(outcome.name) synced with a cleanup warning: \(cleanupWarning)")
                }
                failedSHA256BySourcePath.removeValue(forKey: sourcePath)
            case .failed(let message):
                failedSHA256BySourcePath[sourcePath] = outcome.sha256
                messages.append("\(outcome.name) was not synced: \(message)")
            }
        }
        return outcomes.filter(\.didSynchronize)
    }

    private func appendDevReinstallMessage(
        _ synchronized: [EquicordUserPluginSyncOutcome],
        messages: inout [String],
        isCurrent: @MainActor () -> Bool,
        onAutomaticDevReinstall: @MainActor () async throws -> Bool
    ) async throws {
        guard !synchronized.isEmpty else { return }
        let names = synchronized.map(\.name).joined(separator: ", ")
        messages.insert("Updated Sidekick’s copy: \(names).", at: 0)
        guard synchronized.contains(where: \.isEnabled) else { return }
        do {
            if try await onAutomaticDevReinstall() {
                messages.append("Dev build updated.")
            } else {
                messages.append("Dev reinstall skipped: the selected app has no Dev install, or Sidekick is busy.")
            }
        } catch is CancellationError {
            messages.append("Dev reinstall was cancelled; synced changes are ready.")
        } catch {
            messages.append("Dev reinstall failed: \(error.localizedDescription)")
        }
        guard isCurrent(), !Task.isCancelled else { throw CancellationError() }
    }
}

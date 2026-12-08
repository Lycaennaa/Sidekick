import AppKit

@MainActor
final class DiscordInstallerSourceControls: NSObject {
    private let coordinator: DiscordInstallerCoordinator
    private let onPullLatestSource: () -> Void
    private let onStatusMessage: (String) -> Void
    let openSourceButton = NSButton(title: "Open Source Folder", target: nil, action: nil)
    private let pullSourceButton = NSButton(title: "Pull Latest Source", target: nil, action: nil)
    let openLogButton = NSButton(title: "Open Source Log", target: nil, action: nil)
    private let userPluginManagerLauncher: DiscordUserPluginManagerLauncher
    let updateAndManagerRow = NSStackView()
    var isEnabled = false {
        didSet { updateControls() }
    }

    init(
        coordinator: DiscordInstallerCoordinator,
        onAutomaticDevReinstall: @escaping DiscordAutomaticDevReinstall,
        runTrackedSynchronization: @escaping DiscordUserPluginSynchronizationRunner,
        runTrackedImport: @escaping DiscordUserPluginImportRunner,
        runTrackedRemoval: @escaping DiscordUserPluginRemovalRunner,
        onPullLatestSource: @escaping () -> Void,
        onStatusMessage: @escaping (String) -> Void
    ) {
        self.coordinator = coordinator
        self.onPullLatestSource = onPullLatestSource
        self.onStatusMessage = onStatusMessage
        userPluginManagerLauncher = DiscordUserPluginManagerLauncher(
            coordinator: coordinator,
            onAutomaticDevReinstall: onAutomaticDevReinstall,
            runTrackedSynchronization: runTrackedSynchronization,
            runTrackedImport: runTrackedImport,
            runTrackedRemoval: runTrackedRemoval
        )
        super.init()

        openSourceButton.target = self
        openSourceButton.action = #selector(openSource)
        pullSourceButton.target = self
        pullSourceButton.action = #selector(pullSource)
        openLogButton.target = self
        openLogButton.action = #selector(openLog)

        updateAndManagerRow.addArrangedSubview(pullSourceButton)
        updateAndManagerRow.addArrangedSubview(userPluginManagerLauncher.button)
        updateAndManagerRow.orientation = .horizontal
        updateAndManagerRow.alignment = .centerY
        updateAndManagerRow.distribution = .fillEqually
        updateAndManagerRow.spacing = 8
    }

    private func updateControls() {
        openSourceButton.isEnabled = coordinator.hasRetainedSource && isEnabled
        pullSourceButton.isEnabled = coordinator.hasRetainedSource && isEnabled
        openLogButton.isEnabled = coordinator.hasCommandLog && isEnabled
        userPluginManagerLauncher.isEnabled = coordinator.hasRetainedSource && isEnabled
    }

    @objc private func openSource() {
        guard isEnabled, coordinator.hasRetainedSource else { return }
        if !NSWorkspace.shared.open(coordinator.sourceDirectoryURL) {
            onStatusMessage("Could not open the retained Equicord source folder.")
        }
    }

    @objc private func pullSource() {
        guard isEnabled, coordinator.hasRetainedSource else { return }
        onPullLatestSource()
    }

    @objc private func openLog() {
        guard isEnabled, coordinator.hasCommandLog else { return }
        if !NSWorkspace.shared.open(coordinator.commandLogURL) {
            onStatusMessage("Could not open the Equicord source command log.")
        }
    }
}

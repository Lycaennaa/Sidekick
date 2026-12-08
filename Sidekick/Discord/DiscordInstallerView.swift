import AppKit

@MainActor
final class DiscordInstallerView: NSView {
    private let coordinator = DiscordInstallerCoordinator()
    private lazy var sourceControls = DiscordInstallerSourceControls(
        coordinator: coordinator,
        onAutomaticDevReinstall: { [weak self] in
            guard let self else { return false }
            return try await self.userPluginLifecycle.automaticallyReinstallDevelopmentIfInstalled()
        },
        runTrackedSynchronization: { [weak self] operation in
            guard let self else { throw CancellationError() }
            return try await self.userPluginLifecycle.runTrackedSynchronization(operation)
        },
        runTrackedImport: { [weak self] sourceURL in
            guard let self else { throw CancellationError() }
            return try await self.userPluginLifecycle.runTrackedImport {
                try await self.coordinator.importUserPlugin(from: sourceURL)
            }
        },
        runTrackedRemoval: { [weak self] plugin in
            guard let self else { throw CancellationError() }
            try await self.userPluginLifecycle.runTrackedRemoval(of: plugin) {
                try await self.coordinator.removeUserPlugin(plugin)
            }
        },
        onPullLatestSource: { [weak self] in self?.pullLatestSource() },
        onStatusMessage: { [weak self] in self?.statusLabel.stringValue = $0 }
    )
    private let targetLabel = NSTextField(wrappingLabelWithString: "No Discord-compatible app selected.")
    private let statusLabel = NSTextField(wrappingLabelWithString: "Choose a Discord-compatible app.")
    private let appPicker = DiscordTargetPickerView()
    private let installButton = NSButton(title: "Install Equicord", target: nil, action: nil)
    private let restoreButton = NSButton(title: "Restore Discord", target: nil, action: nil)
    private let buildChannelPicker = NSSegmentedControl(
        labels: ["Release", "Dev"],
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)

    private var selectedTarget: DiscordInstallTarget? { appPicker.selectedTarget }
    private var selectedBuildChannel: EquicordBuildChannel {
        buildChannelPicker.selectedSegment == 1 ? .development : .release
    }
    private let operationOwner = DiscordInstallerTaskOwner()
    private lazy var userPluginLifecycle = DiscordInstallerUserPluginLifecycle(
        taskOwner: operationOwner,
        isShuttingDown: { [weak self] in self?.isShuttingDown ?? true },
        selectedTarget: { [weak self] in self?.selectedTarget },
        canReinstallDevelopment: { [weak self] target in
            guard let self,
                  DiscordAppPatcher.state(for: target) == .installed,
                  self.coordinator.installationRecord(for: target)?.channel == .development else {
                return false
            }
            return true
        },
        onStatus: { [weak self] in self?.statusLabel.stringValue = $0 },
        clearCompletionStatus: { [weak self] in self?.operationCompletionStatus = nil },
        onError: { [weak self] error in self?.finishOperation(error: error) },
        performDevelopmentInstall: { [weak self] target in
            guard let self else { return CancellationError() }
            return await self.performInstall(
                target: target,
                channel: .development,
                successMessage: "Equicord Dev was automatically rebuilt after watched userplugin changes.",
                cancellationMessage: "Automatic Dev reinstall was cancelled."
            )
        }
    )
    private var operationCompletionStatus: String?
    private var isBusy: Bool { operationOwner.isBusy }
    private var isShuttingDown = false
    private var canChooseBuildChannel = false
    private var buildChannelTargetURL: URL?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        operationOwner.onStateChange = { [weak self] in self?.operationDidChangeState() }
        buildView()
        appPicker.onSelectionChanged = { [weak self] in
            self?.selectInstalledBuildChannelForSelection()
            self?.refreshState()
        }
        appPicker.onError = { [weak self] error in self?.showError(error) }
        selectInstalledBuildChannelForSelection()
        refreshState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func refresh() {
        appPicker.refresh()
    }
    var hasActiveOperation: Bool {
        operationOwner.isBusy
    }
    var onOperationFinished: (() -> Void)?

    func cancelForApplicationTermination() -> Task<Error?, Never>? {
        isShuttingDown = true
        updateControls()
        guard let termination = operationOwner.prepareForTermination() else { return nil }
        if termination.shouldCancelCoordinatorOperation {
            coordinator.cancelActiveOperation()
        }
        return termination.task
    }

    private func buildView() {
        let title = NSTextField(labelWithString: "Discord")
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        title.alignment = .left

        let explanation = NSTextField(wrappingLabelWithString: """
            Choose Release for the prebuilt bundle or Dev to build from retained source.
            Dev source and dependencies stay in Application Support for editing and rebuilds.
            """)
        explanation.textColor = .secondaryLabelColor
        explanation.alignment = .left

        targetLabel.alignment = .left
        statusLabel.alignment = .left
        statusLabel.textColor = .secondaryLabelColor

        buildChannelPicker.selectedSegment = 0
        buildChannelPicker.segmentStyle = .rounded
        buildChannelPicker.setWidth(82, forSegment: 0)
        buildChannelPicker.setWidth(82, forSegment: 1)
        buildChannelPicker.target = self
        buildChannelPicker.action = #selector(selectBuildChannel)

        configureButtonActions()
        let sourceRow = NSStackView(views: [appPicker, sourceControls.openSourceButton, sourceControls.openLogButton])
        let sourceUpdateRow = sourceControls.updateAndManagerRow
        let buildRow = NSStackView(views: [
            NSTextField(labelWithString: "Build:"),
            buildChannelPicker
        ])
        let restoreRow = NSStackView(views: [restoreButton, cancelButton])
        for row in [sourceRow, sourceUpdateRow, restoreRow] {
            row.orientation = .horizontal
            row.alignment = .centerY
            row.distribution = .fillEqually
            row.spacing = 8
        }
        buildRow.orientation = .horizontal
        buildRow.alignment = .centerY
        buildRow.spacing = 8

        let stack = NSStackView(views: [
            title, explanation, targetLabel, sourceRow, sourceUpdateRow, buildRow,
            installButton, restoreRow, statusLabel
        ])
        stack.orientation = .vertical
        configureSettingsPageStack(stack)
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    private func configureButtonActions() {
        installButton.target = self
        installButton.action = #selector(installEquicord)
        restoreButton.target = self
        restoreButton.action = #selector(restoreDiscord)
        cancelButton.target = self
        cancelButton.action = #selector(cancelDownload)
        cancelButton.isHidden = true
    }
    @objc private func installEquicord() {
        guard !isShuttingDown, let selectedTarget else { return }
        if DiscordAppPatcher.state(for: selectedTarget) == .backupNameRepairRequired {
            guard confirmBackupNameRepair() else { return }
            let coordinator = self.coordinator
            _ = startTrackedOperation(status: "Repairing Equicord's original archive path…") { [weak self, coordinator] in
                do {
                    try await coordinator.repairBackupName(target: selectedTarget)
                    self?.finishOperation(message: "Equicord is repaired. Relaunch Discord to load it.")
                    return nil
                } catch {
                    self?.finishOperation(error: error)
                    return error
                }
            }
            return
        }

        installSelectedBuild(channel: selectedBuildChannel, target: selectedTarget)
    }

    private func installSelectedBuild(channel: EquicordBuildChannel, target: DiscordInstallTarget) {
        let confirmed: Bool
        let installedChannel = DiscordAppPatcher.state(for: target) == .installed
            ? coordinator.installationRecord(for: target)?.channel
            : nil
        switch channel {
        case .release:
            do {
                let userPluginNames = try coordinator.retainedUserPluginNames()
                confirmed = DiscordInstallerDialogs.confirmInstall(
                    target: target,
                    userPluginNames: userPluginNames,
                    installedChannel: installedChannel
                )
            } catch {
                showError(error)
                return
            }
        case .development:
            confirmed = DiscordInstallerDialogs.confirmSourceBuild(
                target: target,
                installedChannel: installedChannel
            )
        }
        guard confirmed else { return }

        let status = channel == .release
            ? "Downloading and validating the official Equicord release…"
            : "Preparing Equicord source build…"
        _ = startTrackedOperation(status: status) { [weak self] in
            guard let self else { return nil }
            return await self.performInstall(target: target, channel: channel)
        }
    }

    @objc private func selectBuildChannel() {
        guard !isBusy, !isShuttingDown else { return }
        refreshState()
    }


    @objc private func pullLatestSource() {
        guard !isShuttingDown, coordinator.hasRetainedSource, DiscordInstallerDialogs.confirmSourcePull() else { return }
        let coordinator = self.coordinator
        _ = startTrackedOperation(status: "Updating retained Equicord source…") { [weak self, coordinator] in
            do {
                let revision = try await coordinator.pullLatestSource { [weak self] stage in
                    self?.statusLabel.stringValue = stage
                }
                let date = DateFormatter.localizedString(
                    from: revision.date,
                    dateStyle: .medium,
                    timeStyle: .short
                )
                let message = "Source updated to \(revision.commit.prefix(12)) (\(date))."
                self?.finishOperation(message: message + " Choose Dev and install to build it.")
                return nil
            } catch {
                self?.finishOperation(error: error)
                return error
            }
        }
    }

    @objc private func restoreDiscord() {
        guard !isShuttingDown, let selectedTarget else { return }
        let cleanupOnly = DiscordAppPatcher.state(for: selectedTarget) == .restoredCleanupRequired
        guard confirmRestore(cleanupOnly: cleanupOnly) else { return }
        let coordinator = self.coordinator
        _ = startTrackedOperation(
            status: cleanupOnly ? "Finishing Equicord cleanup…" : "Restoring the saved Discord archive…"
        ) { [weak self, coordinator] in
            do {
                try await coordinator.uninstall(target: selectedTarget)
                self?.finishOperation(message: cleanupOnly
                    ? "Equicord cleanup completed."
                    : "Discord restored. The saved Equicord payload was removed.")
                return nil
            } catch {
                self?.finishOperation(error: error)
                return error
            }
        }
    }

    @objc private func cancelDownload() {
        guard operationOwner.canCancel else { return }
        operationOwner.cancel()
        coordinator.cancelActiveOperation()
        statusLabel.stringValue = "Cancelling the current operation…"
    }

    private func finishOperation(message: String?) {
        operationCompletionStatus = message
    }

    private func finishOperation(error: Error) {
        operationCompletionStatus = error.localizedDescription
    }

    private func operationDidChangeState() {
        guard !operationOwner.isBusy else {
            updateControls()
            return
        }
        refreshState()
        if let operationCompletionStatus {
            statusLabel.stringValue = operationCompletionStatus
            self.operationCompletionStatus = nil
        }
        onOperationFinished?()
    }

    private func startTrackedOperation(
        status: String,
        terminationBehavior: DiscordInstallerTaskOwner.TerminationBehavior = .cancel,
        operation: @escaping @MainActor () async -> Error?
    ) -> Task<Error?, Never> {
        operationCompletionStatus = nil
        statusLabel.stringValue = status
        return operationOwner.start(
            terminationBehavior: terminationBehavior,
            operation: operation
        )
    }

    private func performInstall(
        target: DiscordInstallTarget,
        channel: EquicordBuildChannel,
        successMessage: String? = nil,
        cancellationMessage: String? = nil
    ) async -> Error? {
        let useCorepackPnpm = channel == .development && coordinator.canUseCorepackPnpm
        do {
            _ = try await coordinator.install(
                target: target,
                channel: channel,
                useCorepackPnpm: useCorepackPnpm
            ) { [weak self] stage in
                self?.statusLabel.stringValue = stage
            }
            finishOperation(message: successMessage)
            return nil
        } catch is CancellationError {
            let message = cancellationMessage ?? (channel == .release
                ? "Installation cancelled; Discord was not patched."
                : "Source build cancelled. The retained checkout is available for retry.")
            finishOperation(message: message)
            return CancellationError()
        } catch {
            finishOperation(error: error)
            return error
        }
    }


    private func selectInstalledBuildChannelForSelection() {
        guard let target = selectedTarget else {
            buildChannelTargetURL = nil
            return
        }
        guard buildChannelTargetURL != target.applicationURL else { return }
        buildChannelTargetURL = target.applicationURL
        buildChannelPicker.selectedSegment = coordinator.installationRecord(for: target)?.channel == .development ? 1 : 0
    }

    private func refreshState() {
        canChooseBuildChannel = false
        if let selectedTarget {
            targetLabel.stringValue = """
                Selected: \(selectedTarget.displayName)
                \(selectedTarget.applicationURL.path)
                """
            restoreButton.title = selectedTarget.channel == DiscordInstallTarget.Channel.custom
                ? "Restore App"
                : "Restore Discord"
            switch DiscordAppPatcher.state(for: selectedTarget) {
            case .ready:
                canChooseBuildChannel = true
                statusLabel.stringValue = selectedBuildChannel == .release
                    ? "Ready to install the latest prebuilt release."
                    : "Ready to build the development version from retained source."
                installButton.title = DiscordInstallerDialogs.actionButtonTitle(
                    for: selectedBuildChannel,
                    installedChannel: nil
                )
                installButton.isEnabled = !isBusy
                restoreButton.isEnabled = false
            case .installed:
                canChooseBuildChannel = true
                let installationRecord = coordinator.installationRecord(for: selectedTarget)
                statusLabel.stringValue = installationRecord
                    .map { DiscordInstallerDialogs.installedStatus($0) }
                    ?? "Equicord is installed, but its build is unknown. The selected channel will be installed when you continue."
                installButton.title = DiscordInstallerDialogs.actionButtonTitle(
                    for: selectedBuildChannel,
                    installedChannel: installationRecord?.channel
                )
                installButton.isEnabled = !isBusy
                restoreButton.isEnabled = !isBusy
            case .backupNameRepairRequired:
                statusLabel.stringValue = "Repair the selected app's original archive path so Equicord can load."
                installButton.title = "Repair Equicord"
                installButton.isEnabled = !isBusy
                restoreButton.isEnabled = !isBusy
            case .restoredCleanupRequired:
                statusLabel.stringValue = "Discord is restored. Retry to remove Equicord's remaining backup files."
                installButton.isEnabled = false
                restoreButton.title = "Finish Cleanup"
                restoreButton.isEnabled = !isBusy
            case .repairRequired:
                statusLabel.stringValue = "Install state is incomplete. Inspect saved files; no action is available."
                installButton.isEnabled = false
                restoreButton.isEnabled = false
            case .anotherModificationDetected:
                statusLabel.stringValue = "Another app mod or backup is present. Restore the selected app first."
                installButton.isEnabled = false
                restoreButton.isEnabled = false
            }
        } else {
            targetLabel.stringValue = "No Discord-compatible app selected."
            statusLabel.stringValue = "Select an installed Discord app or choose another app bundle."
            installButton.isEnabled = false
            restoreButton.isEnabled = false
        }
        updateControls()
    }

    private func updateControls() {
        let canOperate = !isBusy && !isShuttingDown
        appPicker.isEnabled = canOperate
        buildChannelPicker.isEnabled = canOperate && canChooseBuildChannel
        sourceControls.isEnabled = canOperate
        if !canOperate {
            installButton.isEnabled = false
            restoreButton.isEnabled = false
        }
        cancelButton.isHidden = !isBusy
        cancelButton.isEnabled = operationOwner.canCancel && !isShuttingDown
    }

}
private extension DiscordInstallerView {

    func confirmBackupNameRepair() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Repair the Equicord install?"
        alert.informativeText = """
            Equicord loads Discord from `Contents/Resources/_app.asar/package.json`.
            Sidekick copies the saved original archive to `_app.asar` and keeps the old backup until restore.
            Quit Discord completely before repairing.
            """
        alert.addButton(withTitle: "Repair Equicord")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func confirmRestore(cleanupOnly: Bool) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        if cleanupOnly {
            alert.messageText = "Finish Equicord cleanup?"
            alert.informativeText = """
                Discord's original archive is already restored.
                Quit Discord completely; Sidekick will remove only the remaining Equicord files.
                """
            alert.addButton(withTitle: "Finish Cleanup")
        } else {
            alert.messageText = "Restore the original Discord app.asar?"
            alert.informativeText = """
                Discord must be fully quit.
                Sidekick will replace its loader with the saved original archive.
                """
            alert.addButton(withTitle: "Restore Discord")
        }
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func showError(_ error: Error) {
        let alert = NSAlert(error: error)
        alert.runModal()
    }
}

import AppKit
typealias DiscordAutomaticDevReinstall = @MainActor () async throws -> Bool
typealias DiscordUserPluginImportRunner = @MainActor (URL) async throws -> EquicordUserPlugin
typealias DiscordUserPluginRemovalRunner = @MainActor (EquicordUserPlugin) async throws -> Void

@MainActor
final class DiscordUserPluginManagerLauncher: NSObject {
    let button = NSButton(title: "Manage Userplugins", target: nil, action: nil)
    private let coordinator: DiscordInstallerCoordinator
    private let onAutomaticDevReinstall: DiscordAutomaticDevReinstall
    private let runTrackedSynchronization: DiscordUserPluginSynchronizationRunner
    private let runTrackedImport: DiscordUserPluginImportRunner
    private let runTrackedRemoval: DiscordUserPluginRemovalRunner
    private var managerWindow: NSWindow?

    var isEnabled: Bool {
        get { button.isEnabled }
        set { button.isEnabled = newValue }
    }

    init(
        coordinator: DiscordInstallerCoordinator,
        onAutomaticDevReinstall: @escaping DiscordAutomaticDevReinstall,
        runTrackedSynchronization: @escaping DiscordUserPluginSynchronizationRunner,
        runTrackedImport: @escaping DiscordUserPluginImportRunner,
        runTrackedRemoval: @escaping DiscordUserPluginRemovalRunner
    ) {
        self.coordinator = coordinator
        self.onAutomaticDevReinstall = onAutomaticDevReinstall
        self.runTrackedSynchronization = runTrackedSynchronization
        self.runTrackedImport = runTrackedImport
        self.runTrackedRemoval = runTrackedRemoval
        super.init()
        button.target = self
        button.action = #selector(openManager)
    }

    @objc private func openManager() {
        guard managerWindow == nil, let parentWindow = button.window else { return }
        let managerView = DiscordUserPluginManagerView(
            coordinator: coordinator,
            onAutomaticDevReinstall: onAutomaticDevReinstall,
            runTrackedSynchronization: runTrackedSynchronization,
            runTrackedImport: runTrackedImport,
            runTrackedRemoval: runTrackedRemoval
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Dev Userplugins"
        window.backgroundColor = AppTheme.surface
        window.minSize = NSSize(width: 640, height: 460)
        window.contentView = managerView
        managerWindow = window
        parentWindow.beginSheet(window) { [weak self] _ in
            (window.contentView as? DiscordUserPluginManagerView)?.stopWatching()
            self?.managerWindow = nil
        }
    }
}

@MainActor
private final class DiscordUserPluginManagerView: NSView {
    private let coordinator: DiscordInstallerCoordinator
    private let discoveryController: EquicordUserPluginDiscoveryController
    private let runTrackedImport: DiscordUserPluginImportRunner
    private let runTrackedRemoval: DiscordUserPluginRemovalRunner
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let discoveryStatusLabel = NSTextField(wrappingLabelWithString: "")
    private let pluginList = NSStackView()
    private let scrollView = NSScrollView()
    private let closeButton = NSButton(title: "Close", target: nil, action: nil)
    private let fileWatcher = MacArtifactFileWatcher()
    private var plugins = [EquicordUserPlugin]()
    private var watchedFolders = [URL]()
    private var discoveredPlugins: [EquicordUserPluginCandidate] { discoveryController.state.candidates }
    private var managedSHA256ByName: [String: String] { discoveryController.state.managedSHA256ByName }

    init(
        coordinator: DiscordInstallerCoordinator,
        onAutomaticDevReinstall: @escaping DiscordAutomaticDevReinstall,
        runTrackedSynchronization: @escaping DiscordUserPluginSynchronizationRunner,
        runTrackedImport: @escaping DiscordUserPluginImportRunner,
        runTrackedRemoval: @escaping DiscordUserPluginRemovalRunner
    ) {
        self.coordinator = coordinator
        self.runTrackedImport = runTrackedImport
        self.runTrackedRemoval = runTrackedRemoval
        discoveryController = EquicordUserPluginDiscoveryController(
            coordinator: coordinator,
            onAutomaticDevReinstall: onAutomaticDevReinstall,
            runTrackedSynchronization: runTrackedSynchronization
        )
        watchedFolders = coordinator.watchedUserPluginFolders()
        super.init(frame: .zero)
        discoveryController.onStateChange = { [weak self] state in
            guard let self else { return }
            discoveryStatusLabel.stringValue = state.statusMessage
            rebuildPluginList()
        }
        fileWatcher.onEvents = { [weak self] _ in self?.discoveryController.scheduleRefresh() }
        buildView()
        refresh()
        restartWatcher()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        DiscordUserPluginPathHashRow.applyAppearance(to: self, scrollView: scrollView)
    }

    fileprivate func stopWatching() {
        discoveryController.stop()
        fileWatcher.stop()
    }


    private func buildView() {
        let title = NSTextField(labelWithString: "Dev Userplugins")
        title.font = .systemFont(ofSize: 20, weight: .semibold)

        let explanation = NSTextField(wrappingLabelWithString: """
            Enabled plugins go into Dev. Watched changes sync and rebuild Dev only if this app has it installed.
            Close Discord first. Release is unchanged; new plugins need importing.
            """)
        explanation.textColor = AppTheme.secondaryText

        let sourceHeading = NSTextField(labelWithString: "Equicord source checkout")
        sourceHeading.font = .systemFont(ofSize: 12, weight: .semibold)
        let sourcePath = DiscordUserPluginPathHashRow.path(
            coordinator.sourceDirectoryURL.path,
            target: self,
            openAction: #selector(openPath(_:)),
            copyAction: #selector(copyValue(_:))
        )

        statusLabel.textColor = AppTheme.primaryText
        discoveryStatusLabel.textColor = AppTheme.secondaryText

        pluginList.orientation = .vertical
        pluginList.alignment = .leading
        pluginList.spacing = 8
        pluginList.translatesAutoresizingMaskIntoConstraints = false

        let documentView = NSView()
        documentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = documentView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = true
        scrollView.borderType = .noBorder
        documentView.addSubview(pluginList)

        NSLayoutConstraint.activate([
            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            pluginList.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: 8),
            pluginList.trailingAnchor.constraint(equalTo: documentView.trailingAnchor, constant: -8),
            pluginList.topAnchor.constraint(equalTo: documentView.topAnchor, constant: 8),
            pluginList.bottomAnchor.constraint(equalTo: documentView.bottomAnchor, constant: -8)
        ])

        let watchButton = NSButton(title: "Watch Folder…", target: self, action: #selector(watchFolder))
        let addButton = NSButton(title: "Add Plugin…", target: self, action: #selector(addPluginFolder))
        let refreshButton = NSButton(title: "Refresh", target: self, action: #selector(refresh))
        closeButton.target = self
        closeButton.action = #selector(closeManager)
        let resyncButton = NSButton(title: "Resync", target: self, action: #selector(resync))
        resyncButton.toolTip = "Retry failed plugin changes from watched folders."
        let buttonRow = NSStackView(views: [watchButton, addButton, refreshButton, resyncButton, closeButton])
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.distribution = .fillEqually
        buttonRow.spacing = 8

        let stack = NSStackView(views: [
            title,
            explanation,
            sourceHeading,
            sourcePath,
            statusLabel,
            discoveryStatusLabel,
            scrollView,
            buttonRow
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
            sourcePath.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scrollView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttonRow.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        stack.setCustomSpacing(2, after: title)
        stack.setCustomSpacing(2, after: sourceHeading)
        stack.setCustomSpacing(4, after: discoveryStatusLabel)
        DiscordUserPluginPathHashRow.applyAppearance(to: self, scrollView: scrollView)
    }

    @objc private func refresh() {
        do {
            plugins = try coordinator.userPlugins()
            statusLabel.stringValue = "\(plugins.filter(\.isEnabled).count) enabled, \(plugins.filter { !$0.isEnabled }.count) disabled."
        } catch {
            plugins = []
            statusLabel.stringValue = error.localizedDescription
        }
        rebuildPluginList()
        discoveryController.refresh(roots: watchedFolders, managedPlugins: plugins)
    }
    @objc private func resync() {
        guard !discoveryController.isSynchronizing else {
            discoveryStatusLabel.stringValue = "A plugin sync is already running."
            return
        }
        discoveryController.resetFailures()
        refresh()
    }

    private func restartWatcher() {
        watchedFolders = coordinator.watchedUserPluginFolders()
        let availableFolders = watchedFolders.filter(EquicordUserPluginScanner.isWatchableDirectory(at:))
        fileWatcher.start(watching: availableFolders)
        rebuildPluginList()
        discoveryController.refresh(roots: watchedFolders, managedPlugins: plugins)
    }

    private func rebuildPluginList() {
        for view in pluginList.arrangedSubviews {
            pluginList.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        appendSection("Watched folders")
        if watchedFolders.isEmpty {
            appendMessage("Choose a folder to find plugins.")
        }
        for (index, folder) in watchedFolders.enumerated() {
            appendRow(DiscordUserPluginPathHashRow.watchedFolder(
                folder,
                available: EquicordUserPluginScanner.isWatchableDirectory(at: folder),
                index: index,
                target: self,
                openAction: #selector(openPath(_:)),
                stopWatchingAction: #selector(removeWatchedFolder(_:)),
                copyAction: #selector(copyValue(_:))
            ))
        }

        appendSection("Detected plugin folders")
        if discoveredPlugins.isEmpty {
            appendMessage(watchedFolders.isEmpty ? "No detected folders." : "No plugin folders found.")
        }
        for (index, candidate) in discoveredPlugins.enumerated() {
            appendRow(DiscordUserPluginPathHashRow.candidate(
                candidate,
                managedHash: managedSHA256ByName[candidate.name.lowercased()],
                index: index,
                target: self,
                openAction: #selector(openPath(_:)),
                importAction: #selector(importCandidate(_:)),
                copyAction: #selector(copyValue(_:))
            ))
        }

        appendSection("Managed Dev userplugins")
        if plugins.isEmpty {
            appendMessage("Import or add a plugin folder to get started.")
        }
        for (index, plugin) in plugins.enumerated() {
            let path = try? coordinator.userPluginFolderURL(for: plugin).path
            appendRow(DiscordUserPluginPathHashRow.managedPlugin(
                plugin,
                path: path,
                index: index,
                target: self,
                openAction: #selector(openPath(_:)),
                toggleAction: #selector(togglePlugin(_:)),
                removeAction: #selector(removePlugin(_:)),
                copyAction: #selector(copyValue(_:))
            ))
        }
    }


    private func appendSection(_ title: String) {
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        appendRow(heading)
    }

    private func appendMessage(_ message: String) {
        let label = NSTextField(wrappingLabelWithString: message)
        label.textColor = AppTheme.secondaryText
        appendRow(label)
    }

    private func appendRow(_ row: NSView) {
        row.translatesAutoresizingMaskIntoConstraints = false
        pluginList.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: pluginList.widthAnchor).isActive = true
    }


    @objc private func copyValue(_ sender: NSButton) {
        guard let value = sender.identifier?.rawValue else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        discoveryStatusLabel.stringValue = "Path copied."
    }

    @objc private func openPath(_ sender: NSButton) {
        guard let path = sender.identifier?.rawValue,
              NSWorkspace.shared.open(URL(fileURLWithPath: path)) else {
            discoveryStatusLabel.stringValue = "Could not open that folder."
            return
        }
        discoveryStatusLabel.stringValue = "Opened in Finder."
    }

    @objc private func watchFolder() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Watch Folder"
        panel.message = "Choose a folder to scan recursively for plugin folders with index.ts or index.tsx."
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let folderURL = panel.url else { return }
            do {
                try self.coordinator.addWatchedUserPluginFolder(folderURL)
                self.restartWatcher()
            } catch {
                self.showError(error)
            }
        }
    }

    @objc private func removeWatchedFolder(_ sender: NSButton) {
        guard watchedFolders.indices.contains(sender.tag) else { return }
        coordinator.removeWatchedUserPluginFolder(watchedFolders[sender.tag])
        restartWatcher()
    }

    @objc private func addPluginFolder() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose Plugin Folder"
        panel.message = "Choose one plugin folder with index.ts or index.tsx at its root."
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let sourceURL = panel.url else { return }
            self.confirmImport(from: sourceURL)
        }
    }

    @objc private func importCandidate(_ sender: NSButton) {
        guard discoveredPlugins.indices.contains(sender.tag) else { return }
        confirmImport(from: discoveredPlugins[sender.tag].sourceURL)
    }

    private func confirmImport(from sourceURL: URL) {
        guard let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Add \(sourceURL.lastPathComponent) to Dev userplugins?"
        alert.informativeText = """
            This copies the selected source folder into Sidekick’s retained Equicord checkout.
            Its code will be included in Dev builds and can run inside Discord with your account permissions.
            Only add code from developers you trust.
            """
        alert.addButton(withTitle: "Add Plugin")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    _ = try await self.runTrackedImport(sourceURL)
                    self.refresh()
                } catch is CancellationError {
                } catch {
                    self.showError(error)
                }
            }
        }
    }

    @objc private func togglePlugin(_ sender: NSButton) {
        guard plugins.indices.contains(sender.tag) else { return }
        let plugin = plugins[sender.tag]
        do {
            try coordinator.setUserPluginEnabled(!plugin.isEnabled, for: plugin)
            refresh()
        } catch {
            showError(error)
        }
    }

    @objc private func removePlugin(_ sender: NSButton) {
        guard plugins.indices.contains(sender.tag) else { return }
        let plugin = plugins[sender.tag]
        guard let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Remove \(plugin.name)?"
        alert.informativeText = "This permanently deletes the plugin’s source folder from Sidekick’s managed userplugins."
        alert.addButton(withTitle: "Remove Plugin")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await self.runTrackedRemoval(plugin)
                    self.refresh()
                } catch is CancellationError {
                } catch {
                    self.showError(error)
                }
            }
        }
    }

    private func showError(_ error: Error) {
        guard let window else { return }
        let alert = NSAlert(error: error)
        alert.beginSheetModal(for: window)
    }

    @objc private func closeManager() {
        stopWatching()
        guard let window else { return }
        if let parent = window.sheetParent {
            parent.endSheet(window, returnCode: .cancel)
        } else {
            window.close()
        }
    }
}

import AppKit

@MainActor
final class AppLauncherFeature: NSObject {
    private let settings: AppSettings
    private let catalog: AppLauncherCatalog
    private let panelController: AppLauncherPanelController
    private let opener: any AppLauncherApplicationOpening
    private var globalHotKey: GlobalHotKey?
    private var shortcutsEnabled = false
    private var lastUnavailableShortcut: GlobalHotKey.Shortcut?
    private var launchGeneration: UInt64 = 0
    private var launchTask: Task<Void, Never>?
    private var activeLaunchApplicationID: String?

    var onShortcutUnavailable: (() -> Void)?
    var onCatalogUnavailable: (() -> Void)?
    var onLaunchFailure: ((String) -> Void)?
    var onOpenClipboardHistory: (() -> Void)?

    init(
        settings: AppSettings,
        opener: any AppLauncherApplicationOpening = WorkspaceAppLauncherApplicationOpener()
    ) {
        self.settings = settings
        self.opener = opener
        catalog = AppLauncherCatalog()
        panelController = AppLauncherPanelController()
        super.init()

        panelController.onHiddenApplicationPathsChange = { [weak self] paths in
            self?.settings.appLauncherHiddenApplicationPaths = paths
        }
        panelController.updateHiddenApplicationPaths(settings.appLauncherHiddenApplicationPaths)

        catalog.onApplicationsChanged = { [weak self] applications in
            guard let self else { return }
            self.panelController.updateApplications(
                applications,
                includingClipboardHistoryCommand: self.settings.clipboardHistoryEnabled
            )
        }
        catalog.onUnavailable = { [weak self] in
            self?.onCatalogUnavailable?()
        }
        panelController.onLaunchApplication = { [weak self] application in
            self?.launch(application)
        }
        panelController.onLaunchCommand = { [weak self] command in
            switch command {
            case .clipboardHistory:
                self?.onOpenClipboardHistory?()
            }
        }
    }

    func applySettings(shortcutsEnabled: Bool) {
        self.shortcutsEnabled = shortcutsEnabled
        guard settings.appLauncherEnabled else {
            stop()
            return
        }

        catalog.start()
        panelController.updateApplications(
            catalog.applications,
            includingClipboardHistoryCommand: settings.clipboardHistoryEnabled
        )
        guard shortcutsEnabled else {
            globalHotKey?.stop()
            globalHotKey = nil
            return
        }
        synchronizeShortcut()
    }

    func updateShortcut(_ shortcut: GlobalHotKey.Shortcut) -> Bool {
        guard !settings.shortcutConflictsWithSidekickShortcut(
            shortcut,
            excluding: .appLauncher
        ) else { return false }
        if globalHotKey?.hasShortcut(shortcut) == true {
            settings.appLauncherShortcut = shortcut
            return true
        }

        let replacement = makeHotKey(shortcut)
        guard replacement.start() == noErr else { return false }

        if settings.appLauncherEnabled && shortcutsEnabled {
            globalHotKey?.stop()
            globalHotKey = replacement
        } else {
            replacement.stop()
        }
        settings.appLauncherShortcut = shortcut
        lastUnavailableShortcut = nil
        return true
    }

    @objc
    func toggleFromMenu(_ sender: Any?) {
        guard settings.appLauncherEnabled else { return }
        panelController.toggle(
            applications: catalog.applications,
            includingClipboardHistoryCommand: settings.clipboardHistoryEnabled
        )
    }

    func refreshAppearance() {
        panelController.refreshAppearance()
    }

    func stop() {
        shortcutsEnabled = false
        globalHotKey?.stop()
        globalHotKey = nil
        catalog.stop()
        panelController.closePalette()
        launchGeneration &+= 1
        launchTask?.cancel()
        launchTask = nil
        activeLaunchApplicationID = nil
    }

    private func synchronizeShortcut() {
        let configuredShortcut = settings.appLauncherShortcut
        if globalHotKey?.hasShortcut(configuredShortcut) == true { return }

        let replacement = makeHotKey(configuredShortcut)
        guard replacement.start() == noErr else {
            if globalHotKey != nil { return }
            if lastUnavailableShortcut != configuredShortcut {
                lastUnavailableShortcut = configuredShortcut
                onShortcutUnavailable?()
            }
            return
        }

        globalHotKey?.stop()
        globalHotKey = replacement
        lastUnavailableShortcut = nil
    }


    private func makeHotKey(_ shortcut: GlobalHotKey.Shortcut) -> GlobalHotKey {
        GlobalHotKey(shortcut: shortcut) { [weak self] in
            guard let self else { return }
            panelController.toggle(
                applications: catalog.applications,
                includingClipboardHistoryCommand: settings.clipboardHistoryEnabled
            )
        }
    }


    func launch(_ application: AppLauncherApplication) {
        guard settings.appLauncherEnabled else { return }
        launchGeneration &+= 1
        let requestGeneration = launchGeneration
        activeLaunchApplicationID = application.id
        launchTask?.cancel()
        let opener = self.opener

        launchTask = Task { @MainActor [weak self] in
            do {
                try await opener.open(application)
            } catch {
                guard let self,
                      !Task.isCancelled,
                      self.launchGeneration == requestGeneration,
                      self.settings.appLauncherEnabled,
                      self.activeLaunchApplicationID == application.id else {
                    return
                }
                self.launchGeneration &+= 1
                self.launchTask = nil
                self.activeLaunchApplicationID = nil
                self.onLaunchFailure?(application.name)
                return
            }

            guard let self,
                  !Task.isCancelled,
                  self.launchGeneration == requestGeneration,
                  self.settings.appLauncherEnabled,
                  self.activeLaunchApplicationID == application.id else {
                return
            }
            self.launchGeneration &+= 1
            self.launchTask = nil
            self.activeLaunchApplicationID = nil
        }
    }
}

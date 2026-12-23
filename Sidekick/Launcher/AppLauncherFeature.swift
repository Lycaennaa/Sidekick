import AppKit

@MainActor
final class AppLauncherFeature: NSObject {
    private let settings: AppSettings
    private let catalog: AppLauncherCatalog
    private let panelController: AppLauncherPanelController
    private let opener: any AppLauncherApplicationOpening
    private let androidEmulatorManager: AppLauncherAndroidEmulatorManager
    private let androidEmulatorCatalog: AppLauncherAndroidEmulatorCatalog
    private var globalHotKey: GlobalHotKey?
    private var shortcutsEnabled = false
    private var lastUnavailableShortcut: GlobalHotKey.Shortcut?
    private var launchGeneration: UInt64 = 0
    private var launchTask: Task<Void, Never>?
    private var activeLaunchItemID: String?

    var onShortcutUnavailable: (() -> Void)?
    var onCatalogUnavailable: (() -> Void)?
    var onOpenClipboardHistory: (() -> Void)?
    var onAndroidCatalogUnavailable: (() -> Void)?
    var androidEmulators: [AppLauncherAndroidEmulator] { androidEmulatorCatalog.emulators }

    var onLaunchFailure: ((String) -> Void)?
    var onLaunchProgress: ((String) -> Void)?
    var onLaunchSuccess: ((String) -> Void)?
    init(
        settings: AppSettings,
        opener: any AppLauncherApplicationOpening = WorkspaceAppLauncherApplicationOpener(),
        androidEmulatorManager: AppLauncherAndroidEmulatorManager? = nil
    ) {
        self.settings = settings
        self.opener = opener
        catalog = AppLauncherCatalog()
        let androidManager = androidEmulatorManager ?? AppLauncherAndroidEmulatorManager()
        self.androidEmulatorManager = androidManager
        androidEmulatorCatalog = AppLauncherAndroidEmulatorCatalog(
            sdkPath: settings.appLauncherAndroidSDKPath?.path,
            discover: { sdkPath in
                await androidManager.availableEmulators(sdkPath: sdkPath)
            }
        )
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
                includingClipboardHistoryCommand: self.settings.clipboardHistoryAvailable
            )
        }
        androidEmulatorCatalog.onEmulatorsChanged = { [weak self] emulators in
            self?.panelController.updateAndroidEmulators(emulators)
        }
        androidEmulatorCatalog.onUnavailable = { [weak self] in
            self?.onAndroidCatalogUnavailable?()
        }
        catalog.onUnavailable = { [weak self] in
            self?.onCatalogUnavailable?()
        }
        panelController.onPanelVisibilityChanged = { [weak self] visible in
            self?.catalog.setPanelVisible(visible)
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
        panelController.onActivateAndroidEmulator = { [weak self] emulator in
            self?.activateAndroidEmulator(emulator)
        }
    }

    func applySettings(shortcutsEnabled: Bool) {
        self.shortcutsEnabled = shortcutsEnabled
        guard settings.appLauncherEnabled else {
            stop()
            return
        }

        androidEmulatorCatalog.updateSDKPath(settings.appLauncherAndroidSDKPath?.path)
        catalog.start()
        panelController.updateApplications(
            catalog.applications,
            includingClipboardHistoryCommand: settings.clipboardHistoryAvailable
        )
        androidEmulatorCatalog.start()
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
            includingClipboardHistoryCommand: settings.clipboardHistoryAvailable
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
        androidEmulatorCatalog.stop()
        panelController.closePalette()
        launchGeneration &+= 1
        launchTask?.cancel()
        launchTask = nil
        activeLaunchItemID = nil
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
                includingClipboardHistoryCommand: settings.clipboardHistoryAvailable
            )
        }
    }


    func launch(_ application: AppLauncherApplication) {
        let opener = self.opener
        performLaunch(id: application.id, name: application.name) {
            try await opener.open(application)
        }
    }

    func activateAndroidEmulator(_ emulator: AppLauncherAndroidEmulator) {
        let isRunning: Bool
        if case .running = emulator.status {
            isRunning = true
        } else {
            isRunning = false
        }
        let activity = isRunning ? "Stopping" : "Starting"
        let action = isRunning ? "stop" : "start"
        let successMessage: String
        if isRunning {
            successMessage = "Shutdown requested for Android AVD \(emulator.name)."
        } else if emulator.adbURL == nil {
            successMessage = "Launch requested for Android AVD \(emulator.name); boot status is unverified because ADB is unavailable."
        } else {
            successMessage = "Android AVD \(emulator.name) booted."
        }
        let manager = androidEmulatorManager
        performLaunch(
            id: "android:\(emulator.id)",
            name: emulator.name,
            progressMessage: "\(activity) Android AVD \(emulator.name)…",
            successMessage: successMessage,
            failureMessage: "Couldn’t \(action) Android AVD \(emulator.name)."
        ) {
            try await manager.activate(emulator)
        }
    }

    private func performLaunch(
        id: String,
        name: String,
        progressMessage: String? = nil,
        successMessage: String? = nil,
        failureMessage: String? = nil,
        operation: @escaping @MainActor () async throws -> Void
    ) {
        guard settings.appLauncherEnabled else { return }
        launchGeneration &+= 1
        let requestGeneration = launchGeneration
        activeLaunchItemID = id
        launchTask?.cancel()

        launchTask = Task { @MainActor [weak self] in
            do {
                try await operation()
            } catch {
                guard let self,
                      !Task.isCancelled,
                      self.launchGeneration == requestGeneration,
                      self.settings.appLauncherEnabled,
                      self.activeLaunchItemID == id else {
                    return
                }
                self.launchGeneration &+= 1
                self.launchTask = nil
                self.activeLaunchItemID = nil
                let reportedFailure: String
                if let commandError = error as? AppLauncherAndroidEmulatorCommandError {
                    switch commandError {
                    case .bootConfirmationTimedOut:
                        reportedFailure = "Android AVD \(name) is still starting; Sidekick couldn’t confirm boot."
                    case .emulatorExited(let status):
                        reportedFailure = "Android AVD \(name) exited before boot completed (status \(status))."
                    default:
                        reportedFailure = failureMessage ?? "Couldn’t open \(name)."
                    }
                } else {
                    reportedFailure = failureMessage ?? "Couldn’t open \(name)."
                }
                self.onLaunchFailure?(reportedFailure)
                return
            }

            guard let self,
                  !Task.isCancelled,
                  self.launchGeneration == requestGeneration,
                  self.settings.appLauncherEnabled,
                  self.activeLaunchItemID == id else {
                return
            }
            self.launchGeneration &+= 1
            self.launchTask = nil
            self.activeLaunchItemID = nil
            if let successMessage {
                self.onLaunchSuccess?(successMessage)
            }
        }
        if let progressMessage {
            onLaunchProgress?(progressMessage)
        }
    }
}

import AppKit
import CoreAudio

@MainActor
final class StatusMenuController: NSObject {
    enum ToolState {
        case active
        case paused
        case disabled
    }

    private let settings: AppSettings
    private let appLauncherFeature: AppLauncherFeature
    private let appLauncherItem = NSMenuItem(title: "Open App Launcher", action: nil, keyEquivalent: "")
    private let androidAVDsItem = NSMenuItem(title: "Android AVDs", action: nil, keyEquivalent: "")
    private let androidAVDsMenu: AppLauncherAndroidEmulatorMenu

    private let screenshotCaptureMenu: ScreenshotCaptureMenu
    private let onCleanMarkdown: () -> Void
    private let onPause: (TimeInterval?) -> Void
    private let onResume: () -> Void
    private let onShowTools: () -> Void
    private let onShowAutoQuit: () -> Void
    private let onQuit: () -> Void
    private let temporaryVolumeFeature: TemporaryVolumeFeature
    private let twitchLiveItem = NSMenuItem(
        title: "Twitch Live",
        action: nil,
        keyEquivalent: ""
    )
    private let twitchLiveMenu: TwitchLiveMenu
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

    private let microphoneToastMenu: MicrophoneToastMenu
    private let temporaryVolumeItem = NSMenuItem(
        title: "Mute",
        action: nil,
        keyEquivalent: ""
    )
    private let resetVolumeItem = NSMenuItem(
        title: "Reset Volume",
        action: nil,
        keyEquivalent: ""
    )
    private let pauseItem = NSMenuItem(title: "Pause", action: nil, keyEquivalent: "")
    private let resumeItem = NSMenuItem(title: "Resume", action: nil, keyEquivalent: "")
    private let cleanMarkdownNowItem = NSMenuItem(
        title: "Clean Markdown Clipboard Now",
        action: nil,
        keyEquivalent: ""
    )
    private var pauseOptionItems: [NSMenuItem] = []

    init(
        settings: AppSettings,
        appLauncherFeature: AppLauncherFeature,
        onShowTools: @escaping () -> Void,
        onShowAutoQuit: @escaping () -> Void,
        onCleanMarkdown: @escaping () -> Void,
        onPause: @escaping (TimeInterval?) -> Void,
        onResume: @escaping () -> Void,
        onCaptureScreen: @escaping () -> Void,
        onHideMicrophoneToast: @escaping (TimeInterval?) -> Void,
        onShowMicrophoneToast: @escaping () -> Void,
        temporaryVolumeFeature: TemporaryVolumeFeature,
        onQuit: @escaping () -> Void
    ) {
        self.settings = settings
        self.appLauncherFeature = appLauncherFeature
        self.androidAVDsMenu = AppLauncherAndroidEmulatorMenu(
            emulators: { appLauncherFeature.androidEmulators },
            onActivate: { appLauncherFeature.activateAndroidEmulator($0) }
        )
        self.screenshotCaptureMenu = ScreenshotCaptureMenu(onCaptureScreen: onCaptureScreen)
        self.onShowTools = onShowTools
        self.onCleanMarkdown = onCleanMarkdown
        self.onPause = onPause
        self.onResume = onResume
        self.onShowAutoQuit = onShowAutoQuit
        self.microphoneToastMenu = MicrophoneToastMenu(
            onHide: onHideMicrophoneToast,
            onShow: onShowMicrophoneToast
        )
        self.temporaryVolumeFeature = temporaryVolumeFeature
        self.twitchLiveMenu = TwitchLiveMenu()
        self.onQuit = onQuit
        super.init()
        installMenu()
        refresh(toolState: settings.clipboardToastAvailable ? .active : .disabled)
    }

    func refresh(toolState: ToolState) {
        screenshotCaptureMenu.refresh(isEnabled: settings.screenshotCaptureEnabled)
        appLauncherItem.isHidden = !settings.appLauncherEnabled
        androidAVDsItem.isHidden = !settings.appLauncherEnabled
        cleanMarkdownNowItem.isEnabled = settings.markdownCleanupAvailable
        pauseItem.isEnabled = toolState != .disabled
        for item in pauseOptionItems {
            item.isEnabled = toolState != .disabled
        }
        resumeItem.isHidden = toolState != .paused
        resumeItem.isEnabled = toolState == .paused
        refreshTemporaryVolumeMenu()
        refreshStatusIcon(for: toolState)
    }

    private func refreshStatusIcon(for toolState: ToolState) {
        let symbolName = toolState == .paused ? "pause.circle" : "wrench.and.screwdriver"
        if let button = statusItem.button {
            button.image = NSImage(
                systemSymbolName: symbolName,
                accessibilityDescription: "Sidekick"
            )
            button.image?.isTemplate = true
            button.imagePosition = .imageLeading
            button.title = "\(twitchLiveMenu.liveCount)"
            button.alphaValue = 1
        }
    }


    func refreshTemporaryVolumeMenu() {
        temporaryVolumeFeature.refresh()
        temporaryVolumeItem.isHidden = !settings.temporaryVolumeControlsEnabled
        let volumeIsActive = settings.temporaryVolumeControlsEnabled && temporaryVolumeFeature.hasActiveTimers()
        resetVolumeItem.isHidden = !volumeIsActive
        resetVolumeItem.isEnabled = volumeIsActive
    }

    func refreshTwitchStreams(_ streams: [TwitchFollowedStream]) {
        twitchLiveMenu.refresh(streams)
        statusItem.button?.title = "\(twitchLiveMenu.liveCount)"
    }

    var microphoneToastOptionsMenu: NSMenu { microphoneToastMenu.menu }

    private func installMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        addPlainMenuItems(to: menu)
        menu.addItem(.separator())
        addSubmenuItems(to: menu)
        menu.addItem(.separator())
        addSettingsAndQuitItems(to: menu)
        statusItem.menu = menu
    }

    @objc private func showTools() {
        statusItem.menu?.cancelTracking()
        DispatchQueue.main.async { [onShowTools] in
            onShowTools()
        }
    }

    @objc private func showAutoQuit() {
        statusItem.menu?.cancelTracking()
        DispatchQueue.main.async { [onShowAutoQuit] in
            onShowAutoQuit()
        }
    }


    @objc private func resetVolume() {
        guard settings.temporaryVolumeControlsEnabled else { return }
        statusItem.menu?.cancelTracking()
        temporaryVolumeFeature.restoreAll()
    }

    @objc private func quit() {
        onQuit()
    }

    @objc private func cleanMarkdown() {
        guard settings.markdownCleanupAvailable else { return }
        onCleanMarkdown()
    }

    @objc private func selectPause(_ sender: NSMenuItem) {
        let interval = (sender.representedObject as? NSNumber)?.doubleValue
        onPause(interval)
    }

    @objc private func resume() {
        onResume()
    }

    private func addPauseItem(title: String, interval: TimeInterval?, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: #selector(selectPause(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = interval.map(NSNumber.init(value:))
        menu.addItem(item)
        pauseOptionItems.append(item)
    }

    private func addPauseMenu(to menu: NSMenu) {
        let pauseMenu = NSMenu()
        pauseMenu.autoenablesItems = false
        for option in ClipboardPauseOptions.all {
            addPauseItem(title: option.title, interval: option.interval, to: pauseMenu)
        }
        resumeItem.action = #selector(resume)
        resumeItem.target = self
        pauseMenu.addItem(resumeItem)
        pauseItem.submenu = pauseMenu
        menu.addItem(pauseItem)
    }

}

extension StatusMenuController {
    private func addPlainMenuItems(to menu: NSMenu) {
        let autoQuitItem = NSMenuItem(
            title: "Auto Quit…",
            action: #selector(showAutoQuit),
            keyEquivalent: ""
        )
        autoQuitItem.target = self
        menu.addItem(autoQuitItem)

        screenshotCaptureMenu.add(to: menu)

        cleanMarkdownNowItem.action = #selector(cleanMarkdown)
        cleanMarkdownNowItem.target = self
        menu.addItem(cleanMarkdownNowItem)

        appLauncherItem.action = #selector(AppLauncherFeature.toggleFromMenu(_:))
        appLauncherItem.target = appLauncherFeature
        menu.addItem(appLauncherItem)

        resetVolumeItem.action = #selector(resetVolume)
        resetVolumeItem.target = self
        resetVolumeItem.isHidden = true
        menu.addItem(resetVolumeItem)

    }

    private func addSubmenuItems(to menu: NSMenu) {
        androidAVDsItem.submenu = androidAVDsMenu.menu
        menu.addItem(androidAVDsItem)

        temporaryVolumeItem.submenu = temporaryVolumeFeature.menu.menu
        menu.addItem(temporaryVolumeItem)

        addPauseMenu(to: menu)

        twitchLiveItem.submenu = twitchLiveMenu.menu
        menu.addItem(twitchLiveItem)
    }

    private func addSettingsAndQuitItems(to menu: NSMenu) {
        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(showTools),
            keyEquivalent: ""
        )
        settingsItem.target = self
        menu.addItem(settingsItem)
        addQuitItem(to: menu)
    }

    private func addQuitItem(to menu: NSMenu) {
        let quitItem = NSMenuItem(
            title: "Quit Sidekick",
            action: #selector(quit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }
}

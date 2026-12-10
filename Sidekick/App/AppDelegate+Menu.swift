import AppKit

extension AppDelegate {
    func installApplicationMenu() {
        let mainMenu = NSMenu()
        let applicationMenuItem = NSMenuItem()
        let applicationMenu = NSMenu()
        let quitItem = NSMenuItem(
            title: "Quit Sidekick",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = NSApp
        applicationMenu.addItem(quitItem)
        applicationMenuItem.submenu = applicationMenu
        mainMenu.addItem(applicationMenuItem)
        let editMenuItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)
        NSApp.mainMenu = mainMenu
    }
func installStatusMenu() {
        guard let clipboardToastController,
              let temporaryVolumeFeature,
              let appLauncherFeature else {
            preconditionFailure("Menu features must be installed first")
        }

        statusMenuController = StatusMenuController(
            settings: settings,
            appLauncherFeature: appLauncherFeature,
            clearURLsClipboardAvailable: clipboardClearURLsController != nil,
            onShowTools: { [weak self] in self?.showTools() },
            onShowAutoQuit: { [weak self] in self?.showAutoQuitTools() },
            onCleanMarkdown: { [weak self] in self?.cleanMarkdownClipboard() },
            onCaptureScreen: { [weak self] in
                self?.captureScreenshotToClipboard(cursorOverride: nil, mode: .copy)
            },
            onToggleTwitchNotifications: { [weak self] in
                guard let self, self.settings.notificationFeaturesEnabled else { return }
                self.settings.twitchNotificationsEnabled.toggle()
            },
            onPause: { [weak clipboardToastController] interval in
                clipboardToastController?.pause(for: interval)
            },
            onResume: { [weak clipboardToastController] in
                clipboardToastController?.resume()
            },
            onHideMicrophoneToast: { [weak self] interval in
                guard let self else { return }
                if let interval {
                    self.microphoneToastController?.hideMicrophoneToast(for: interval)
                } else {
                    self.microphoneToastController?.hideMicrophoneToastUntilNextActivityChange()
                }
            },
            onShowMicrophoneToast: { [weak self] in
                self?.microphoneToastController?.showMicrophoneToast()
            },
            temporaryVolumeFeature: temporaryVolumeFeature,
            onQuit: { NSApp.terminate(nil) }
        )
    }


    func refreshStatusMenu() {
        let state: StatusMenuController.ToolState
        switch clipboardToastController?.status {
        case .active, .suspended:
            state = .active
        case .paused:
            state = .paused
        case .disabled, .terminating, nil:
            state = .disabled
        }
        statusMenuController?.refresh(toolState: state)
    }

}

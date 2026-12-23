import AppKit

extension AppDelegate {
    var onScreenshotShortcutChange: (GlobalHotKey.Shortcut) -> Bool {
        { [weak self] shortcut in self?.updateScreenshotSaveAndCopyHotKey(shortcut) ?? false }
    }

    var onScreenshotShortcutRecordingChanged: (Bool) -> Void {
        { [weak self] isRecording in self?.setScreenshotSaveAndCopyHotKeyRecording(isRecording) }
    }

    var onAppLauncherShortcutChange: (GlobalHotKey.Shortcut) -> Bool {
        { [weak self] shortcut in self?.appLauncherFeature?.updateShortcut(shortcut) ?? false }
    }

    var onAppLauncherShortcutRecordingChanged: (Bool) -> Void {
        { [weak self] isRecording in self?.setAppLauncherShortcutRecording(isRecording) }
    }

    var onClipboardHistoryShortcutChange: (GlobalHotKey.Shortcut) -> Bool {
        { [weak self] shortcut in self?.clipboardHistoryFeature?.updateShortcut(shortcut) ?? false }
    }

    var onClipboardHistoryShortcutRecordingChanged: (Bool) -> Void {
        { [weak self] isRecording in self?.setClipboardHistoryShortcutRecording(isRecording) }
    }

    var onClipboardImageConversionShortcutChange: (GlobalHotKey.Shortcut) -> Bool {
        { [weak self] shortcut in self?.updateClipboardImageConversionHotKey(shortcut) ?? false }
    }

    var onClipboardImageConversionShortcutRecordingChanged: (Bool) -> Void {
        { [weak self] isRecording in self?.setClipboardImageConversionShortcutRecording(isRecording) }
    }

    var onCleanMarkdownShortcutChange: (GlobalHotKey.Shortcut) -> Bool {
        { [weak self] shortcut in self?.updateCleanMarkdownHotKey(shortcut) ?? false }
    }

    var onCleanMarkdownShortcutRecordingChanged: (Bool) -> Void {
        { [weak self] isRecording in self?.setCleanMarkdownShortcutRecording(isRecording) }
    }

    var onClipboardHistoryDirectPasteChange: (Bool) -> Void {
        { [weak self] enabled in self?.clipboardHistoryFeature?.setDirectPasteEnabled(enabled) }
    }

    var isClipboardHistoryPermissionGranted: Bool {
        clipboardHistoryFeature?.isDirectPastePermissionGranted ?? false
    }

    func showTools(page: ToolsSettingsPage? = nil) {
        guard let twitchNotificationController else { return }
        guard let autoQuitController else { return }
        guard let statusMenuController,
              let temporaryVolumeFeature,
              let macArtifactCleanupCoordinator else {
            preconditionFailure("Tools dependencies must be installed before presenting the tools window")
        }
        NSApp.setActivationPolicy(.regular)

        let windowController = toolsWindowController ?? ToolsWindowController(
            settings: settings,
            twitchNotificationController: twitchNotificationController,
            autoQuitController: autoQuitController,
            onScreenshotShortcutChange: onScreenshotShortcutChange,
            onScreenshotShortcutRecordingChanged: onScreenshotShortcutRecordingChanged,
            onAppLauncherShortcutChange: onAppLauncherShortcutChange,
            onAppLauncherShortcutRecordingChanged: onAppLauncherShortcutRecordingChanged,
            onClipboardHistoryShortcutChange: onClipboardHistoryShortcutChange,
            onClipboardHistoryShortcutRecordingChanged: onClipboardHistoryShortcutRecordingChanged,
            onClipboardImageConversionShortcutChange: onClipboardImageConversionShortcutChange,
            onClipboardImageConversionShortcutRecordingChanged: onClipboardImageConversionShortcutRecordingChanged,
            onCleanMarkdownShortcutChange: onCleanMarkdownShortcutChange,
            onCleanMarkdownShortcutRecordingChanged: onCleanMarkdownShortcutRecordingChanged,
            onClipboardHistoryDirectPasteChange: onClipboardHistoryDirectPasteChange,
            isClipboardHistoryPermissionGranted: { [weak self] in self?.isClipboardHistoryPermissionGranted ?? false },
            onOpenClipboardHistoryPermissionSettings: { [weak self] in
                self?.clipboardHistoryFeature?.openAccessibilitySettings()
            },
            onPauseClipboardToasts: { [weak clipboardToastController] interval in
                clipboardToastController?.pause(for: interval)
            },
            onResumeClipboardToasts: { [weak clipboardToastController] in
                clipboardToastController?.resume()
            },
            clipboardToastStatus: { [weak clipboardToastController] in
                clipboardToastController?.status
            },
            onCleanMarkdownNow: { [weak self] in self?.cleanMarkdownClipboard() },
            clearURLsClipboardAvailable: clipboardClearURLsController != nil,
            linkRoutingController: browserLinkRoutingController,
            microphoneToastOptionsMenu: statusMenuController.microphoneToastOptionsMenu,
            outputVolumeMenu: temporaryVolumeFeature.menu.menu,
            macArtifactCleanupStore: macArtifactCleanupStore,
            macArtifactCleanupCoordinator: macArtifactCleanupCoordinator,
            onCaptureScreenshot: { [weak self] in
                guard let self else { return }
                self.captureScreenshotToClipboard()
            },
            onClose: { [weak self] in
                self?.toolsWindowDidClose()
            }
        )
        toolsWindowController = windowController

        windowController.present(page: page)
    }

    func showAutoQuitTools() {
        showTools(page: .autoQuit)
    }

    func toolsWindowDidClose() {
        DispatchQueue.main.async { [weak self] in
            guard let window = self?.toolsWindowController?.window,
                  !window.isVisible,
                  !window.isMiniaturized else {
                return
            }
            NSApp.setActivationPolicy(.accessory)
        }
    }
}

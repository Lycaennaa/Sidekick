import AppKit

extension AppDelegate {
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
            onScreenshotShortcutChange: { [weak self] shortcut in
                self?.updateScreenshotSaveAndCopyHotKey(shortcut) ?? false
            },
            onScreenshotShortcutRecordingChanged: { [weak self] isRecording in
                self?.setScreenshotSaveAndCopyHotKeyRecording(isRecording)
            },
            onAppLauncherShortcutChange: { [weak self] shortcut in
                self?.appLauncherFeature?.updateShortcut(shortcut) ?? false
            },
            onAppLauncherShortcutRecordingChanged: { [weak self] isRecording in
                self?.setAppLauncherShortcutRecording(isRecording)
            },
            onClipboardHistoryShortcutChange: { [weak self] shortcut in
                self?.clipboardHistoryFeature?.updateShortcut(shortcut) ?? false
            },
            onClipboardHistoryShortcutRecordingChanged: { [weak self] isRecording in
                self?.setClipboardHistoryShortcutRecording(isRecording)
            },
            onClipboardHistoryDirectPasteChange: { [weak self] enabled in
                self?.clipboardHistoryFeature?.setDirectPasteEnabled(enabled)
            },
            isClipboardHistoryPermissionGranted: { [weak self] in
                self?.clipboardHistoryFeature?.isDirectPastePermissionGranted ?? false
            },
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

import AppKit

extension AppDelegate {
    var isAnyGlobalShortcutRecording: Bool {
        isScreenshotSaveAndCopyHotKeyRecording || isAppLauncherShortcutRecording
    }

    func installAppLauncherFeature() {
        let feature = AppLauncherFeature(settings: settings)
        feature.onShortcutUnavailable = { [weak self] in
            self?.presentUtilityToast(
                "App launcher shortcut unavailable; open the launcher from Sidekick’s menu.",
                style: .generic,
                symbolName: "magnifyingglass"
            )
        }
        feature.onCatalogUnavailable = { [weak self] in
            self?.presentUtilityToast(
                "Sidekick could not read installed applications for the app launcher.",
                style: .generic,
                symbolName: "app"
            )
        }
        feature.onLaunchFailure = { [weak self] name in
            self?.presentUtilityToast(
                "Couldn’t open \(name).",
                style: .generic,
                symbolName: "app"
            )
        }
        appLauncherFeature = feature
    }

    func setAppLauncherShortcutRecording(_ isRecording: Bool) {
        guard isAppLauncherShortcutRecording != isRecording else { return }
        isAppLauncherShortcutRecording = isRecording
        if isRecording {
            suspendGlobalHotKeysForShortcutRecording()
        } else {
            resumeGlobalHotKeysAfterShortcutRecording()
        }
    }

    func suspendGlobalHotKeysForShortcutRecording() {
        clipboardImageConversionHotKey?.stop()
        clipboardMarkdownHotKey?.stop()
        screenshotSaveAndClipboardHotKey?.stop()
        appLauncherFeature?.applySettings(shortcutsEnabled: false)
        finderCutPasteShortcutController?.stop()
    }

    func resumeGlobalHotKeysAfterShortcutRecording() {
        guard !isAnyGlobalShortcutRecording,
              !isTerminating,
              !applicationTerminationPending else {
            return
        }
        syncImageConversionHotKey()
        syncMarkdownHotKey()
        startScreenshotSaveAndClipboardHotKey()
        appLauncherFeature?.applySettings(shortcutsEnabled: true)
        syncFinderIntegration()
    }
}

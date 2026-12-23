import AppKit

extension AppDelegate {
    var isAnyGlobalShortcutRecording: Bool {
        isScreenshotSaveAndCopyHotKeyRecording
            || isAppLauncherShortcutRecording
            || isClipboardHistoryShortcutRecording
            || isClipboardImageConversionShortcutRecording
            || isCleanMarkdownShortcutRecording
    }

    var areGlobalShortcutsEnabled: Bool {
        !isAnyGlobalShortcutRecording
            && !isTerminating
            && !applicationTerminationPending
    }

    func installAppLauncherFeature() {
        let feature = AppLauncherFeature(settings: settings)
        feature.onOpenClipboardHistory = { [weak self] in
            self?.clipboardHistoryFeature?.openHistoryFromLauncher()
        }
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
        feature.onAndroidCatalogUnavailable = { [weak self] in
            self?.presentUtilityToast(
                "Sidekick could not read Android AVDs. Check the Android SDK path in Settings.",
                style: .generic,
                symbolName: "exclamationmark.triangle"
            )
        }
        feature.onLaunchFailure = { [weak self] message in
            self?.presentUtilityToast(
                message,
                style: .generic,
                symbolName: "exclamationmark.triangle"
            )
        }
        feature.onLaunchProgress = { [weak self] message in
            self?.presentUtilityToast(
                message,
                style: .generic,
                symbolName: "cpu"
            )
        }
        feature.onLaunchSuccess = { [weak self] message in
            self?.presentUtilityToast(
                message,
                style: .generic,
                symbolName: "checkmark.circle.fill"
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
        clipboardHistoryFeature?.applySettings(shortcutsEnabled: false)
        finderCutPasteShortcutController?.stop()
    }

    func resumeGlobalHotKeysAfterShortcutRecording() {
        guard areGlobalShortcutsEnabled else {
            return
        }
        syncImageConversionHotKey()
        syncMarkdownHotKey()
        startScreenshotSaveAndClipboardHotKey()
        appLauncherFeature?.applySettings(shortcutsEnabled: true)
        clipboardHistoryFeature?.applySettings(shortcutsEnabled: true)
        syncFinderIntegration()
    }
}

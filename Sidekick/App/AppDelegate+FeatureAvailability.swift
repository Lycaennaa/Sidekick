import AppKit

extension AppDelegate {
    func syncFeatureAvailability() {
        let clipboardFeaturesEnabled = settings.clipboardFeaturesEnabled
        if clipboardFeatureAvailabilityWasEnabled == true, !clipboardFeaturesEnabled {
            _ = beginUtilityOperation()
        }
        clipboardFeatureAvailabilityWasEnabled = clipboardFeaturesEnabled
        if settings.automationFeaturesEnabled {
            autoQuitController?.start()
        } else {
            autoQuitController?.stopAndCancelPendingQuits()
        }
        if !settings.screenshotCaptureEnabled {
            stopScreenshotCapture()
        }
        startScreenshotSaveAndClipboardHotKey()
        appLauncherFeature?.applySettings(
            shortcutsEnabled: areGlobalShortcutsEnabled
        )
        clipboardHistoryFeature?.applySettings(
            shortcutsEnabled: areGlobalShortcutsEnabled
        )
        temporaryVolumeFeature?.applySettings()
        syncFinderIntegration()
        syncMacArtifactCleanup()
        browserLinkRoutingController?.syncFeatureAvailability()
    }

    func syncFinderIntegration() {
        syncFinderOpenTrashAlertMonitor()
        guard settings.finderIntegrationEnabled,
              areGlobalShortcutsEnabled else {
            finderCutPasteShortcutController?.stop()
            return
        }
        if let finderCutPasteShortcutController {
            finderCutPasteShortcutController.start()
        } else {
            installFinderCutPasteShortcutController()
        }
    }

    func syncFinderOpenTrashAlertMonitor() {
        guard settings.finderIntegrationEnabled else {
            finderOpenTrashAlertMonitor?.stop()
            return
        }
        if finderOpenTrashAlertMonitor == nil {
            installFinderOpenTrashAlertMonitor()
        } else {
            finderOpenTrashAlertMonitor?.start()
        }
    }

    func syncMacArtifactCleanup() {
        guard let macArtifactCleanupCoordinator else { return }
        guard settings.macArtifactCleanupEnabled else {
            macArtifactCleanupCoordinator.stop()
            Array(macArtifactCleanupEnrollmentPrompts.values).forEach { $0.close() }
            return
        }
        macArtifactCleanupCoordinator.start()
    }
}

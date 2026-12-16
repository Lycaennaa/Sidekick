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
            shortcutsEnabled: !isAnyGlobalShortcutRecording
                && !isTerminating
                && !applicationTerminationPending
        )
        temporaryVolumeFeature?.applySettings()
        syncFinderIntegration()
        syncMacArtifactCleanup()
        browserLinkRoutingController?.syncFeatureAvailability()
    }

    func syncFinderIntegration() {
        guard settings.finderIntegrationEnabled,
              !isAnyGlobalShortcutRecording,
              !isTerminating,
              !applicationTerminationPending else {
            finderCutPasteShortcutController?.stop()
            return
        }
        if let finderCutPasteShortcutController {
            finderCutPasteShortcutController.start()
        } else {
            installFinderCutPasteShortcutController()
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

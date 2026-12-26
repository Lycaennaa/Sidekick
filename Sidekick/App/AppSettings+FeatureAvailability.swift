import Foundation

private enum FeatureAvailabilityKey {
    static let screenshotCapture = "screenshotCaptureEnabled"
    static let discordTools = "discordToolsEnabled"
    static let temporaryVolumeControls = "temporaryVolumeControlsEnabled"
    static let finderIntegration = FinderIntegrationSettings.enabledKey
    static let macArtifactCleanup = "macArtifactCleanupEnabled"
    static let textSelection = "textSelectionEnabled"
    static let clipboardFeatures = "clipboardFeaturesEnabled"
    static let notificationFeatures = "notificationFeaturesEnabled"
    static let automationFeatures = "automationFeaturesEnabled"
    static let routingFeatures = "routingFeaturesEnabled"
    static let appLauncher = "appLauncherEnabled"
    static let finderBackgroundRemoval = "finderBackgroundRemovalEnabled"
    static let finderVoiceIsolation = "finderVoiceIsolationEnabled"
    static let regexBuilder = "regexBuilderEnabled"
}

extension AppSettings {
    var screenshotCaptureEnabled: Bool {
        get { featureAvailabilityEnabled(forKey: FeatureAvailabilityKey.screenshotCapture) }
        set { setFeatureAvailability(newValue, forKey: FeatureAvailabilityKey.screenshotCapture) }
    }

    var appLauncherEnabled: Bool {
        get { featureAvailabilityEnabled(forKey: FeatureAvailabilityKey.appLauncher) }
        set { setFeatureAvailability(newValue, forKey: FeatureAvailabilityKey.appLauncher) }
    }

    var regexBuilderEnabled: Bool {
        get { featureAvailabilityEnabled(forKey: FeatureAvailabilityKey.regexBuilder) }
        set { setFeatureAvailability(newValue, forKey: FeatureAvailabilityKey.regexBuilder) }
    }

    var discordToolsEnabled: Bool {
        get { featureAvailabilityEnabled(forKey: FeatureAvailabilityKey.discordTools) }
        set { setFeatureAvailability(newValue, forKey: FeatureAvailabilityKey.discordTools) }
    }

    var temporaryVolumeControlsEnabled: Bool {
        get { featureAvailabilityEnabled(forKey: FeatureAvailabilityKey.temporaryVolumeControls) }
        set { setFeatureAvailability(newValue, forKey: FeatureAvailabilityKey.temporaryVolumeControls) }
    }

    var finderIntegrationEnabled: Bool {
        get { featureAvailabilityEnabled(forKey: FeatureAvailabilityKey.finderIntegration) }
        set {
            let synchronized = setFeatureAvailability(
                newValue,
                forKey: FeatureAvailabilityKey.finderIntegration,
                synchronize: true
            )
            if !synchronized {
                NSLog("Could not synchronize Finder integration preference")
            }
            FinderIntegrationSettings.postSettingsChangedNotification(
                forKey: FeatureAvailabilityKey.finderIntegration,
                isEnabled: newValue
            )
        }
    }

    var finderBackgroundRemovalEnabled: Bool {
        get { featureAvailabilityEnabled(forKey: FeatureAvailabilityKey.finderBackgroundRemoval) }
        set {
            let synchronized = setFeatureAvailability(
                newValue,
                forKey: FeatureAvailabilityKey.finderBackgroundRemoval,
                synchronize: true
            )
            if !synchronized {
                NSLog("Could not synchronize background-removal preference")
            }
            FinderIntegrationSettings.postSettingsChangedNotification(forKey: FeatureAvailabilityKey.finderBackgroundRemoval, isEnabled: newValue)
        }
    }

    var finderVoiceIsolationEnabled: Bool {
        get { featureAvailabilityEnabled(forKey: FeatureAvailabilityKey.finderVoiceIsolation) }
        set {
            let synchronized = setFeatureAvailability(
                newValue,
                forKey: FeatureAvailabilityKey.finderVoiceIsolation,
                synchronize: true
            )
            if !synchronized {
                NSLog("Could not synchronize voice-isolation preference")
            }
            FinderIntegrationSettings.postSettingsChangedNotification(forKey: FeatureAvailabilityKey.finderVoiceIsolation, isEnabled: newValue)
        }
    }

    var macArtifactCleanupEnabled: Bool {
        get { featureAvailabilityEnabled(forKey: FeatureAvailabilityKey.macArtifactCleanup) }
        set { setFeatureAvailability(newValue, forKey: FeatureAvailabilityKey.macArtifactCleanup) }
    }

    var textSelectionEnabled: Bool {
        get { featureAvailabilityEnabled(forKey: FeatureAvailabilityKey.textSelection) }
        set { setFeatureAvailability(newValue, forKey: FeatureAvailabilityKey.textSelection) }
    }

    var clipboardFeaturesEnabled: Bool {
        get { featureAvailabilityEnabled(forKey: FeatureAvailabilityKey.clipboardFeatures) }
        set { setFeatureAvailability(newValue, forKey: FeatureAvailabilityKey.clipboardFeatures) }
    }

    var notificationFeaturesEnabled: Bool {
        get { featureAvailabilityEnabled(forKey: FeatureAvailabilityKey.notificationFeatures) }
        set {
            guard newValue != notificationFeaturesEnabled else { return }
            setFeatureAvailability(newValue, forKey: FeatureAvailabilityKey.notificationFeatures)
            onTwitchSettingsChange?()
        }
    }

    var automationFeaturesEnabled: Bool {
        get { featureAvailabilityEnabled(forKey: FeatureAvailabilityKey.automationFeatures) }
        set {
            if defaults.object(forKey: FeatureAvailabilityKey.routingFeatures) == nil {
                defaults.set(routingFeaturesEnabled, forKey: FeatureAvailabilityKey.routingFeatures)
            }
            setFeatureAvailability(newValue, forKey: FeatureAvailabilityKey.automationFeatures)
        }
    }

    var routingFeaturesEnabled: Bool {
        get {
            defaults.object(forKey: FeatureAvailabilityKey.routingFeatures) as? Bool ?? automationFeaturesEnabled
        }
        set {
            let wasEnabled = routingFeaturesEnabled
            defaults.set(newValue, forKey: FeatureAvailabilityKey.routingFeatures)
            guard newValue != wasEnabled else { return }
            onChange?()
        }
    }

    var clipboardToastAvailable: Bool { clipboardFeaturesEnabled && clipboardToastEnabled }
    var clipboardTokenCountsAvailable: Bool { clipboardFeaturesEnabled && clipboardTokenCountsEnabled }
    var clipboardImageConversionAvailable: Bool { clipboardFeaturesEnabled && imageConversionEnabled }
    var automaticClipboardImageConversionAvailable: Bool {
        clipboardFeaturesEnabled && automaticImageConversionEnabled
    }
    var markdownCleanupAvailable: Bool { clipboardFeaturesEnabled && markdownClipboardCleanerEnabled }
    var trackingURLCleanupAvailable: Bool { clipboardFeaturesEnabled && clearURLsClipboardEnabled }
    var clipboardHistoryAvailable: Bool { clipboardFeaturesEnabled && clipboardHistoryEnabled }
    var twitchNotificationsAvailable: Bool { notificationFeaturesEnabled && twitchNotificationsEnabled }
    var microphoneNotificationsAvailable: Bool { notificationFeaturesEnabled && microphoneToastEnabled }
    var linkRoutingAvailable: Bool { routingFeaturesEnabled && linkRoutingEnabled }
    var musicLaunchBlockingAvailable: Bool {
        automationFeaturesEnabled && musicAutoLaunchBlockingEnabled
    }

    private func featureAvailabilityEnabled(forKey key: String) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }

    @discardableResult
    private func setFeatureAvailability(
        _ enabled: Bool,
        forKey key: String,
        synchronize: Bool = false
    ) -> Bool {
        guard enabled != featureAvailabilityEnabled(forKey: key) else { return true }
        defaults.set(enabled, forKey: key)
        let synchronized = !synchronize || defaults.synchronize()
        onChange?()
        return synchronized
    }
}

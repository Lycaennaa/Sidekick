import AppKit

@MainActor
final class FeaturesSettingsView: NSView {
    private struct FeatureSetting {
        let identifier: String
        let title: String
        let detail: String
        let isEnabled: @MainActor () -> Bool
        let setEnabled: @MainActor (Bool) -> Void

        init(
            identifier: String,
            title: String,
            detail: String,
            isEnabled: @escaping @MainActor () -> Bool,
            setEnabled: @escaping @MainActor (Bool) -> Void
        ) {
            self.identifier = identifier
            self.title = title
            self.detail = detail
            self.isEnabled = isEnabled
            self.setEnabled = setEnabled
        }
    }

    private struct Section {
        let features: [FeatureSetting]
    }

    private let allFeatures: [FeatureSetting]
    private let featureSettings: [String: FeatureSetting]
    private let settings: AppSettings
    private var featureSwitches: [String: NSSwitch] = [:]

    init(settings: AppSettings) {
        self.settings = settings
        let features = [
            Self.makeClipboardSection(settings: settings),
            Self.makeNotificationSection(settings: settings),
            Self.makeAutomationSection(settings: settings),
            Self.makeRoutingSection(settings: settings),
            Self.makeFeatureControlSection(settings: settings)
        ]
        // Displayed A–Z by title; section grouping is only for construction.
        self.allFeatures = features.flatMap(\.features).sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        self.featureSettings = Dictionary(
            uniqueKeysWithValues: features.flatMap(\.features).map { ($0.identifier, $0) }
        )
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        buildView()
        refresh()
    }

    private static func makeClipboardSection(settings: AppSettings) -> Section {
        Section(features: [
            FeatureSetting(
                identifier: "clipboardMaster",
                title: "Clipboard",
                detail: "Enable all clipboard notifications, conversions, and cleanup tools.",
                isEnabled: { settings.clipboardFeaturesEnabled },
                setEnabled: { settings.clipboardFeaturesEnabled = $0 }
            )
        ])
    }

    private static func makeNotificationSection(settings: AppSettings) -> Section {
        Section(features: [
            FeatureSetting(
                identifier: "notificationMaster",
                title: "Notifications",
                detail: "Enable Twitch and microphone notifications.",
                isEnabled: { settings.notificationFeaturesEnabled },
                setEnabled: { settings.notificationFeaturesEnabled = $0 }
            )
        ])
    }

    private static func makeAutomationSection(settings: AppSettings) -> Section {
        Section(features: [
            FeatureSetting(
                identifier: "automationMaster",
                title: "Auto Quit",
                detail: "Enable Auto Quit and music launch blocking.",
                isEnabled: { settings.automationFeaturesEnabled },
                setEnabled: { settings.automationFeaturesEnabled = $0 }
            )
        ])
    }

    private static func makeRoutingSection(settings: AppSettings) -> Section {
        Section(features: [
            FeatureSetting(
                identifier: "routingMaster",
                title: "Link Routing",
                detail: "Enable browser link routing.",
                isEnabled: { settings.routingFeaturesEnabled },
                setEnabled: { settings.routingFeaturesEnabled = $0 }
            )
        ])
    }

    private static func makeFeatureControlSection(settings: AppSettings) -> Section {
        Section(features: [
            FeatureSetting(
                identifier: "clipboardHistory",
                title: "Clipboard history",
                detail: "Capture clipboard items at login and while unlocked. History is encrypted on this Mac. Turned off while the Clipboard master switch is off.",
                isEnabled: { settings.clipboardHistoryAvailable },
                setEnabled: { settings.clipboardHistoryEnabled = $0 }
            ),
            FeatureSetting(
                identifier: "appLauncher",
                title: "App launcher",
                detail: "Search and open installed Mac apps or manage Android emulators from the launcher.",
                isEnabled: { settings.appLauncherEnabled },
                setEnabled: { settings.appLauncherEnabled = $0 }
            ),
            FeatureSetting(
                identifier: "screenshots",
                title: "Screenshot capture",
                detail: "Enable Capture Screen and the screenshot save and copy shortcut.",
                isEnabled: { settings.screenshotCaptureEnabled },
                setEnabled: { settings.screenshotCaptureEnabled = $0 }
            ),
            FeatureSetting(
                identifier: "discordTools",
                title: "Discord tools",
                detail: "Enable the Discord install, update, and restore tools.",
                isEnabled: { settings.discordToolsEnabled },
                setEnabled: { settings.discordToolsEnabled = $0 }
            ),
            FeatureSetting(
                identifier: "temporaryVolume",
                title: "Temporary Volume controls",
                detail: "Enable temporary mutes, scheduled mutes, and volume restore.",
                isEnabled: { settings.temporaryVolumeControlsEnabled },
                setEnabled: { settings.temporaryVolumeControlsEnabled = $0 }
            ),
            FeatureSetting(
                identifier: "finderIntegration",
                title: "Finder integration",
                detail: "Show Sidekick’s New File, image background removal, and voice isolation "
                    + "actions, plus the Finder cut shortcut.",
                isEnabled: { settings.finderIntegrationEnabled },
                setEnabled: { settings.finderIntegrationEnabled = $0 }
            ),
            FeatureSetting(
                identifier: "finderBackgroundRemoval",
                title: "Background removal",
                detail: "Finder Remove Background action. The BEN3 model loads on demand when a job runs. "
                    + "Turned off while Finder integration is off.",
                isEnabled: { settings.finderBackgroundRemovalEnabled },
                setEnabled: { settings.finderBackgroundRemovalEnabled = $0 }
            ),
            FeatureSetting(
                identifier: "finderVoiceIsolation",
                title: "Voice isolation",
                detail: "Finder voice isolation action. The model loads on demand when a job runs. "
                    + "Turned off while Finder integration is off.",
                isEnabled: { settings.finderVoiceIsolationEnabled },
                setEnabled: { settings.finderVoiceIsolationEnabled = $0 }
            ),
            FeatureSetting(
                identifier: "macCleanup",
                title: "Mac Cleanup",
                detail: "Monitor enrolled folders and drives for AppleDouble cleanup.",
                isEnabled: { settings.macArtifactCleanupEnabled },
                setEnabled: { settings.macArtifactCleanupEnabled = $0 }
            ),
            FeatureSetting(
                identifier: "selectionPopup",
                title: "Selection popup",
                detail: "Show the text selection popup when you select text in other apps.",
                isEnabled: { settings.textSelectionEnabled },
                setEnabled: { settings.textSelectionEnabled = $0 }
            ),
            FeatureSetting(
                identifier: "regexBuilder",
                title: "Regex Builder",
                detail: "Build regular expressions from examples or presets in Tools.",
                isEnabled: { settings.regexBuilderEnabled },
                setEnabled: { settings.regexBuilderEnabled = $0 }
            )
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func refresh() {
        for (identifier, setting) in featureSettings {
            guard let featureSwitch = featureSwitches[identifier] else { continue }
            featureSwitch.state = setting.isEnabled() ? .on : .off
        }
    }

    @objc private func toggleFeature(_ sender: NSSwitch) {
        guard let identifier = sender.identifier?.rawValue,
              let setting = featureSettings[identifier] else {
            return
        }
        setting.setEnabled(sender.state == .on)
        refresh()
    }

    private func buildView() {
        let title = NSTextField(labelWithString: "Feature Toggles")
        title.font = .systemFont(ofSize: 26, weight: .bold)

        let detail = NSTextField(
            wrappingLabelWithString: "Turn Sidekick’s existing features on or off in one place."
        )
        detail.textColor = .secondaryLabelColor

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(title)
        stack.addArrangedSubview(detail)
        stack.setCustomSpacing(20, after: detail)

        for feature in allFeatures {
            stack.addArrangedSubview(makeToggleRow(for: feature))
        }

        configureSettingsPageStack(stack)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }



    private func makeToggleRow(for feature: FeatureSetting) -> NSView {
        let title = NSTextField(labelWithString: feature.title)
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        let detail = NSTextField(wrappingLabelWithString: feature.detail)
        detail.textColor = .secondaryLabelColor

        let labels = NSStackView(views: [title, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 4
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
        labels.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let featureSwitch = NSSwitch()
        featureSwitch.identifier = NSUserInterfaceItemIdentifier(feature.identifier)
        featureSwitch.setAccessibilityLabel(feature.title)
        featureSwitch.target = self
        featureSwitch.action = #selector(toggleFeature(_:))
        featureSwitches[feature.identifier] = featureSwitch

        let row = NSStackView(views: [labels, featureSwitch])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 18
        return row
    }
}

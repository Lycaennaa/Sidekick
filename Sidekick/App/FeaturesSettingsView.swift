import AppKit
import UniformTypeIdentifiers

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

    private let sections: [Section]
    private let featureSettings: [String: FeatureSetting]
    private let settings: AppSettings
    private var featureSwitches: [String: NSSwitch] = [:]
    private let finderBEN3ModelLabel = NSTextField(
        wrappingLabelWithString: "Automatic model (cached or downloaded on first use)"
    )
    private let appLauncherShortcutRecorder: GlobalHotKeyRecorderView

    init(
        settings: AppSettings,
        onAppLauncherShortcutChange: @escaping (GlobalHotKey.Shortcut) -> Bool,
        onAppLauncherShortcutRecordingChanged: @escaping (Bool) -> Void
    ) {
        self.settings = settings
        appLauncherShortcutRecorder = GlobalHotKeyRecorderView(
            shortcut: settings.appLauncherShortcut,
            defaultShortcut: .appLauncher,
            accessibilityLabel: "App launcher shortcut",
            onShortcutChange: onAppLauncherShortcutChange,
            onRecordingChanged: onAppLauncherShortcutRecordingChanged
        )
        let sections = [
            Self.makeClipboardSection(settings: settings),
            Self.makeNotificationSection(settings: settings),
            Self.makeAutomationSection(settings: settings),
            Self.makeRoutingSection(settings: settings),
            Self.makeFeatureControlSection(settings: settings)
        ]

        self.sections = sections
        self.featureSettings = Dictionary(
            uniqueKeysWithValues: sections.flatMap(\.features).map { ($0.identifier, $0) }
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
                identifier: "appLauncher",
                title: "App launcher",
                detail: "Search and open installed Mac apps from a keyboard shortcut or the menu bar.",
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
        appLauncherShortcutRecorder.refresh(shortcut: settings.appLauncherShortcut)
        refreshFinderBEN3ModelSetting()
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
        let title = NSTextField(labelWithString: "Features")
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

        for section in sections {
            for feature in section.features {
                stack.addArrangedSubview(makeToggleRow(for: feature))
            }
        }
        stack.addArrangedSubview(makeFinderBEN3ModelSetting())
        stack.addArrangedSubview(makeAppLauncherShortcutSetting())

        configureSettingsPageStack(stack)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    private func makeFinderBEN3ModelSetting() -> NSView {
        let title = NSTextField(labelWithString: "Finder background removal model")
        title.font = .systemFont(ofSize: 14, weight: .semibold)

        let detail = NSTextField(
            wrappingLabelWithString: "Choose an existing .ben3 file for Finder. "
                + "If none is selected, Sidekick uses its cached model or downloads one on first use."
        )
        detail.textColor = .secondaryLabelColor
        finderBEN3ModelLabel.textColor = .secondaryLabelColor

        let labels = NSStackView(views: [title, detail, finderBEN3ModelLabel])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 4
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
        labels.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let chooseButton = NSButton(
            title: "Choose .ben3…",
            target: self,
            action: #selector(chooseFinderBEN3Model)
        )
        let automaticButton = NSButton(
            title: "Use Automatic Model",
            target: self,
            action: #selector(useAutomaticFinderBEN3Model)
        )
        let buttons = NSStackView(views: [chooseButton, automaticButton])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.spacing = 8

        let row = NSStackView(views: [labels, buttons])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 18
        return row
    }

    private func refreshFinderBEN3ModelSetting() {
        guard let modelURL = settings.finderImageBackgroundRemovalModelURL else {
            finderBEN3ModelLabel.stringValue = "Automatic model (cached or downloaded on first use)"
            return
        }
        if FinderImageBackgroundRemovalProcessor.isRegularBEN3ModelFile(modelURL) {
            finderBEN3ModelLabel.stringValue = "Selected: \(modelURL.lastPathComponent)"
        } else {
            finderBEN3ModelLabel.stringValue = "Selected model is unavailable: \(modelURL.lastPathComponent)"
        }
    }

    @objc private func chooseFinderBEN3Model() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "ben3") ?? .data]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = "Choose an Existing BEN3 Model"
        panel.prompt = "Choose Model"
        panel.message = "Choose the existing BEN3 model used by Finder’s Remove Background action."
        panel.begin { [weak self] response in
            guard let self,
                  response == .OK,
                  let modelURL = panel.url,
                  FinderImageBackgroundRemovalProcessor.isRegularBEN3ModelFile(modelURL) else {
                return
            }
            self.settings.finderImageBackgroundRemovalModelURL = modelURL
            self.refreshFinderBEN3ModelSetting()
        }
    }

    @objc private func useAutomaticFinderBEN3Model() {
        settings.finderImageBackgroundRemovalModelURL = nil
        refreshFinderBEN3ModelSetting()
    }

    private func makeAppLauncherShortcutSetting() -> NSView {
        let title = NSTextField(labelWithString: "App launcher shortcut")
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        let detail = NSTextField(wrappingLabelWithString: "Press a new key combination to change it.")
        detail.textColor = .secondaryLabelColor
        let labels = NSStackView(views: [title, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 4

        let row = NSStackView(views: [labels, appLauncherShortcutRecorder])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 18
        return row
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

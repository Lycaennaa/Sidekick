import AppKit

@MainActor
final class AndroidSettingsView: NSView {
    private let settings: AppSettings
    private let sdkPathLabel = NSTextField(
        wrappingLabelWithString: "Automatic SDK discovery is enabled."
    )

    init(settings: AppSettings) {
        self.settings = settings
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        buildView()
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func refresh() {
        guard let sdkURL = settings.appLauncherAndroidSDKPath else {
            sdkPathLabel.stringValue = "Automatic: ANDROID_HOME, ANDROID_SDK_ROOT, or a standard SDK location."
            sdkPathLabel.toolTip = nil
            return
        }
        sdkPathLabel.stringValue = "Selected: \(sdkURL.path)"
        sdkPathLabel.toolTip = sdkURL.path
    }

    private func buildView() {
        let title = NSTextField(labelWithString: "Android")
        title.font = .systemFont(ofSize: 26, weight: .bold)
        let detail = NSTextField(
            wrappingLabelWithString: "Configure Android SDK discovery for AVDs used by the app launcher."
        )
        detail.textColor = .secondaryLabelColor

        let stack = NSStackView(views: [title, detail, makeSDKPathSetting()])
        stack.orientation = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        configureSettingsPageStack(stack)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    private func makeSDKPathSetting() -> NSView {
        let title = NSTextField(labelWithString: "Android SDK path")
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        let detail = NSTextField(
            wrappingLabelWithString: "Choose an SDK folder, or use automatic discovery through "
                + "ANDROID_HOME, ANDROID_SDK_ROOT, and standard locations."
        )
        detail.textColor = .secondaryLabelColor
        sdkPathLabel.textColor = .secondaryLabelColor

        let labels = NSStackView(views: [title, detail, sdkPathLabel])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 4
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
        labels.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let chooseButton = NSButton(
            title: "Choose Android SDK…",
            target: self,
            action: #selector(chooseSDKPath)
        )
        let automaticButton = NSButton(
            title: "Use Automatic",
            target: self,
            action: #selector(useAutomaticSDKPath)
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

    @objc private func chooseSDKPath() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = "Choose Android SDK Directory"
        panel.prompt = "Choose SDK"
        panel.message = "Choose the Android SDK folder containing the emulator and platform-tools directories."
        panel.begin { [weak self] response in
            guard let self, response == .OK, let sdkURL = panel.url else { return }
            self.settings.appLauncherAndroidSDKPath = sdkURL
            self.refresh()
        }
    }

    @objc private func useAutomaticSDKPath() {
        settings.appLauncherAndroidSDKPath = nil
        refresh()
    }
}

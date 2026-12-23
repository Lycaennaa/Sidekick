import AppKit
import UniformTypeIdentifiers

@MainActor
final class FinderSettingsView: NSView {
    private let settings: AppSettings
    private let integrationSwitch = NSSwitch()
    private let finderBEN3ModelLabel = NSTextField(
        wrappingLabelWithString: "Automatic model (cached or downloaded on first use)"
    )

    init(settings: AppSettings) {
        self.settings = settings
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        buildView()
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func refresh() {
        integrationSwitch.state = settings.finderIntegrationEnabled ? .on : .off
        refreshFinderBEN3ModelSetting()
    }

    private func buildView() {
        let title = NSTextField(labelWithString: "Finder")
        title.font = .systemFont(ofSize: 26, weight: .bold)

        let detail = NSTextField(
            wrappingLabelWithString: "Finder context-menu actions, alert handling, and the cut shortcut."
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
        stack.addArrangedSubview(makeIntegrationSetting())
        stack.addArrangedSubview(makeFinderBEN3ModelSetting())
        stack.addArrangedSubview(makeActionsDetail())

        configureSettingsPageStack(stack)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    private func makeIntegrationSetting() -> NSView {
        let labels = NSStackView(views: [
            NSTextField(labelWithString: "Finder integration"),
            NSTextField(
                wrappingLabelWithString: "New File, image background removal, voice isolation, "
                    + "Open Trash/Gatekeeper alert handling, and the Finder cut shortcut."
            )
        ])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 4
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
        labels.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if let titleField = labels.arrangedSubviews.first as? NSTextField {
            titleField.font = .systemFont(ofSize: 14, weight: .semibold)
        }
        if let detailField = labels.arrangedSubviews.last as? NSTextField {
            detailField.textColor = .secondaryLabelColor
        }

        integrationSwitch.identifier = NSUserInterfaceItemIdentifier("finderIntegration")
        integrationSwitch.setAccessibilityLabel("Finder integration")
        integrationSwitch.target = self
        integrationSwitch.action = #selector(toggleIntegration(_:))

        let row = NSStackView(views: [labels, integrationSwitch])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 18
        return row
    }

    @objc private func toggleIntegration(_ sender: NSSwitch) {
        settings.finderIntegrationEnabled = sender.state == .on
        refresh()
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

    private func makeActionsDetail() -> NSView {
        let detail = NSTextField(
            wrappingLabelWithString: "When Finder integration is off, the context-menu actions, "
                + "alert handling, and cut shortcut are all stopped."
        )
        detail.textColor = .secondaryLabelColor
        return detail
    }
}

import AppKit

@MainActor
final class FinderSettingsView: NSView {
    private let settings: AppSettings
    private let integrationSwitch = NSSwitch()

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

    private func makeActionsDetail() -> NSView {
        let detail = NSTextField(
            wrappingLabelWithString: "When Finder integration is off, the context-menu actions, "
                + "alert handling, and cut shortcut are all stopped."
        )
        detail.textColor = .secondaryLabelColor
        return detail
    }
}

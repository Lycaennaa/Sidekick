import AppKit

@MainActor
final class AutoQuitApplicationRowView: NSView {
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let idleSwitch = NSSwitch()
    private let lastWindowSwitch = NSSwitch()
    private let bothSwitch = NSSwitch()
    private let resetButton = NSButton(title: "Reset", target: nil, action: nil)
    private var processIdentifier: pid_t
    private var bundleIdentifier: String
    private let onIdleChange: (String, Bool) -> Void
    private let onLastWindowChange: (String, Bool) -> Void
    private let onBothChange: (String, Bool) -> Void
    private let onReset: (pid_t) -> Void

    init(
        model: AutoQuitApplicationRowModel,
        onIdleChange: @escaping (String, Bool) -> Void,
        onLastWindowChange: @escaping (String, Bool) -> Void,
        onBothChange: @escaping (String, Bool) -> Void,
        onReset: @escaping (pid_t) -> Void
    ) {
        processIdentifier = model.processIdentifier
        bundleIdentifier = model.bundleIdentifier
        self.onIdleChange = onIdleChange
        self.onLastWindowChange = onLastWindowChange
        self.onBothChange = onBothChange
        self.onReset = onReset
        super.init(frame: .zero)
        configure()
        update(model)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func update(_ model: AutoQuitApplicationRowModel) {
        processIdentifier = model.processIdentifier
        bundleIdentifier = model.bundleIdentifier
        iconView.image = model.icon
        nameLabel.stringValue = model.name
        statusLabel.stringValue = "\(model.countdownText)  ·  \(model.statusText)"
        idleSwitch.state = model.idleQuittingEnabled ? .on : .off
        lastWindowSwitch.state = model.lastWindowQuittingEnabled ? .on : .off
        bothSwitch.state = model.bothRulesEnabled ? .on : .off
        idleSwitch.isEnabled = model.idleToggleEnabled
        lastWindowSwitch.isEnabled = model.lastWindowToggleEnabled
        bothSwitch.isEnabled = model.idleToggleEnabled && model.lastWindowToggleEnabled
        resetButton.isEnabled = model.idleToggleEnabled
        setAccessibilityLabel("\(model.name), Auto Quit controls")
    }

    @objc private func idleChanged() {
        onIdleChange(bundleIdentifier, idleSwitch.state == .on)
    }

    @objc private func lastWindowChanged() {
        onLastWindowChange(bundleIdentifier, lastWindowSwitch.state == .on)
    }

    @objc private func bothChanged() {
        onBothChange(bundleIdentifier, bothSwitch.state == .on)
    }

    @objc private func resetTimer() {
        onReset(processIdentifier)
    }

    private func configure() {
        translatesAutoresizingMaskIntoConstraints = false
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        nameLabel.font = .systemFont(ofSize: 13, weight: .medium)
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail

        idleSwitch.target = self
        idleSwitch.action = #selector(idleChanged)
        idleSwitch.setAccessibilityLabel("Idle quitting")
        lastWindowSwitch.target = self
        lastWindowSwitch.action = #selector(lastWindowChanged)
        lastWindowSwitch.setAccessibilityLabel("Last-window quitting")
        bothSwitch.target = self
        bothSwitch.action = #selector(bothChanged)
        bothSwitch.setAccessibilityLabel("Enable or disable both Auto Quit rules")

        resetButton.target = self
        resetButton.action = #selector(resetTimer)
        resetButton.bezelStyle = .rounded
        resetButton.setContentHuggingPriority(.required, for: .horizontal)

        let labels = NSStackView(views: [nameLabel, statusLabel])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 3

        let idleControl = labeledControl("Idle", control: idleSwitch)
        let lastWindowControl = labeledControl("Last window", control: lastWindowSwitch)
        let bothControl = labeledControl("Both", control: bothSwitch)
        let controls = NSStackView(views: [idleControl, lastWindowControl, bothControl, resetButton])
        controls.orientation = .horizontal
        controls.alignment = .centerY
        controls.spacing = 12

        let row = NSStackView(views: [iconView, labels, controls])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        row.setCustomSpacing(14, after: iconView)
        addSubview(row)

        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 28),
            iconView.heightAnchor.constraint(equalToConstant: 28),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
            labels.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
            controls.widthAnchor.constraint(lessThanOrEqualToConstant: 360)
        ])
    }

    private func labeledControl(_ title: String, control: NSSwitch) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [label, control])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 2
        return stack
    }
}

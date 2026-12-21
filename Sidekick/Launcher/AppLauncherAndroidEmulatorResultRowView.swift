import AppKit

@MainActor
final class AppLauncherAndroidEmulatorResultRowView: NSView {
    init(emulator: AppLauncherAndroidEmulator) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView()
        iconView.image = NSImage(systemSymbolName: "cpu", accessibilityDescription: "Android emulator")
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.setAccessibilityElement(false)

        let nameLabel = NSTextField(labelWithString: emulator.name)
        nameLabel.font = .systemFont(ofSize: 15, weight: .medium)
        nameLabel.textColor = AppTheme.primaryText
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setAccessibilityLabel(emulator.name)

        let statusText = "Android Emulator · \(emulator.status.displayName)"
        let statusLabel = NSTextField(labelWithString: statusText)
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = AppTheme.secondaryText
        statusLabel.lineBreakMode = .byTruncatingMiddle
        statusLabel.setAccessibilityLabel(statusText)

        let detailsStack = NSStackView(views: [nameLabel, statusLabel])
        detailsStack.orientation = .vertical
        detailsStack.alignment = .leading
        detailsStack.spacing = 2
        detailsStack.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [iconView, detailsStack])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 36),
            iconView.heightAnchor.constraint(equalToConstant: 36),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}

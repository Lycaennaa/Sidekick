import AppKit

@MainActor
final class AppLauncherResultRowView: NSView {
    init(application: AppLauncherApplication, isHidden: Bool = false) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView()
        iconView.image = NSWorkspace.shared.icon(forFile: application.url.path)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.setAccessibilityElement(false)

        let displayName = isHidden ? "\(application.name) (Hidden)" : application.name
        let nameLabel = NSTextField(labelWithString: displayName)
        nameLabel.font = .systemFont(ofSize: 15, weight: .medium)
        nameLabel.textColor = AppTheme.primaryText
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setAccessibilityLabel(displayName)

        let pathLabel = NSTextField(labelWithString: application.url.path)
        pathLabel.font = .systemFont(ofSize: 11)
        pathLabel.textColor = AppTheme.secondaryText
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.toolTip = application.url.path
        pathLabel.setAccessibilityLabel(application.url.path)

        let detailsStack = NSStackView(views: [nameLabel, pathLabel])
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

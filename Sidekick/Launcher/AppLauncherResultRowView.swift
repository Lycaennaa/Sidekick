import AppKit

@MainActor
final class AppLauncherResultRowView: NSView {
    convenience init(application: AppLauncherApplication, isHidden: Bool = false) {
        self.init(
            displayName: isHidden ? "\(application.name) (Hidden)" : application.name,
            detail: application.url.path,
            icon: NSWorkspace.shared.icon(forFile: application.url.path)
        )
    }

    convenience init(command: AppLauncherCommand) {
        self.init(
            displayName: command.title,
            detail: command.detail,
            icon: NSImage(
                systemSymbolName: command.symbolName,
                accessibilityDescription: command.title
            ) ?? NSImage()
        )
    }

    private init(displayName: String, detail: String, icon: NSImage) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView()
        iconView.image = icon
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.setAccessibilityElement(false)

        let nameLabel = NSTextField(labelWithString: displayName)
        nameLabel.font = .systemFont(ofSize: 15, weight: .medium)
        nameLabel.textColor = AppTheme.primaryText
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setAccessibilityLabel(displayName)

        let pathLabel = NSTextField(labelWithString: detail)
        pathLabel.font = .systemFont(ofSize: 11)
        pathLabel.textColor = AppTheme.secondaryText
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.toolTip = detail
        pathLabel.setAccessibilityLabel(detail)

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

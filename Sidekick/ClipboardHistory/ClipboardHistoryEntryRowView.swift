import AppKit

@MainActor
final class ClipboardHistoryEntryRowView: NSView {
    init(
        entry: ClipboardHistoryEntry,
        previewImage: NSImage?,
        hasUnavailableFileReference: Bool
    ) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let imageView = NSImageView()
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.image = previewImage
        if imageView.image == nil {
            imageView.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil)
        }
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.setAccessibilityElement(false)

        var title = entry.previewText
        if entry.isPinned { title += "  ·  Pinned" }
        if hasUnavailableFileReference { title += "  ·  Unavailable" }
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 14, weight: .medium)
        titleLabel.textColor = AppTheme.primaryText
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setAccessibilityLabel(title)

        let details = [entry.sourceApplicationName, entry.typeIdentifiers.joined(separator: ", ")]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        let detailLabel = NSTextField(labelWithString: details)
        detailLabel.font = .systemFont(ofSize: 10)
        detailLabel.textColor = AppTheme.secondaryText
        detailLabel.lineBreakMode = .byTruncatingTail

        let labels = NSStackView(views: [titleLabel, detailLabel])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 3
        labels.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [imageView, labels])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            imageView.widthAnchor.constraint(equalToConstant: 48),
            imageView.heightAnchor.constraint(equalToConstant: 48),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}

import AppKit

@MainActor
final class AppLauncherCalculatorResultRowView: NSView {
    init(
        result: AppLauncherCalculatorResult,
        isHistory: Bool,
        isAlternative: Bool
    ) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let symbol = NSTextField(labelWithString: "=")
        symbol.font = .systemFont(ofSize: 18, weight: .semibold)
        symbol.textColor = AppTheme.secondaryText
        symbol.alignment = .center
        symbol.translatesAutoresizingMaskIntoConstraints = false
        symbol.setAccessibilityElement(false)

        let answerLabel = NSTextField(labelWithString: result.answer)
        answerLabel.font = .systemFont(ofSize: 15, weight: .medium)
        answerLabel.textColor = AppTheme.primaryText
        answerLabel.lineBreakMode = .byTruncatingTail

        let detailText: String
        if isHistory {
            detailText = "\(result.query) · \(result.interpretation)"
        } else if isAlternative {
            detailText = "Also matches · \(result.interpretation)"
        } else {
            detailText = result.interpretation
        }
        let detailLabel = NSTextField(labelWithString: detailText)
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = AppTheme.secondaryText
        detailLabel.lineBreakMode = .byTruncatingTail

        let details = NSStackView(views: [answerLabel, detailLabel])
        details.orientation = .vertical
        details.alignment = .leading
        details.spacing = 2
        details.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [symbol, details])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        let accessibilityDescription = "\(result.answer). \(result.query). \(result.interpretation)"
        setAccessibilityElement(true)
        setAccessibilityLabel(accessibilityDescription)

        NSLayoutConstraint.activate([
            symbol.widthAnchor.constraint(equalToConstant: 36),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}

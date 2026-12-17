import AppKit

@MainActor
struct TextSelectionToolbarPalette {
    let surfaceFill: NSColor
    let borderStroke: NSColor
    let primaryText: NSColor
    let secondaryText: NSColor
    let middotText: NSColor
    let dividerFill: NSColor
    let iconTint: NSColor
    let iconHoverTint: NSColor
    let buttonHoverFill: NSColor
    let buttonPressedFill: NSColor

    static func resolved(for appearance: AppAppearance = AppTheme.resolvedAppearance) -> Self {
        switch appearance {
        case .system, .light:
            Self(
                surfaceFill: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.98),
                borderStroke: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.12),
                primaryText: NSColor(srgbRed: 29 / 255, green: 29 / 255, blue: 31 / 255, alpha: 1),
                secondaryText: NSColor(srgbRed: 110 / 255, green: 110 / 255, blue: 115 / 255, alpha: 1),
                middotText: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.25),
                dividerFill: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.11),
                iconTint: NSColor(srgbRed: 44 / 255, green: 44 / 255, blue: 46 / 255, alpha: 1),
                iconHoverTint: NSColor(srgbRed: 18 / 255, green: 18 / 255, blue: 20 / 255, alpha: 1),
                buttonHoverFill: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.07),
                buttonPressedFill: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.13)
            )
        case .dark:
            Self(
                surfaceFill: NSColor(srgbRed: 29 / 255, green: 29 / 255, blue: 33 / 255, alpha: 0.98),
                borderStroke: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14),
                primaryText: NSColor(srgbRed: 245 / 255, green: 245 / 255, blue: 247 / 255, alpha: 1),
                secondaryText: NSColor(srgbRed: 164 / 255, green: 164 / 255, blue: 174 / 255, alpha: 1),
                middotText: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.28),
                dividerFill: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14),
                iconTint: NSColor(srgbRed: 228 / 255, green: 228 / 255, blue: 234 / 255, alpha: 1),
                iconHoverTint: .white,
                buttonHoverFill: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.12),
                buttonPressedFill: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.20)
            )
        case .amoledBlack:
            Self(
                surfaceFill: .black,
                borderStroke: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.19),
                primaryText: .white,
                secondaryText: NSColor(srgbRed: 160 / 255, green: 160 / 255, blue: 170 / 255, alpha: 1),
                middotText: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.30),
                dividerFill: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.17),
                iconTint: NSColor(srgbRed: 235 / 255, green: 235 / 255, blue: 240 / 255, alpha: 1),
                iconHoverTint: .white,
                buttonHoverFill: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14),
                buttonPressedFill: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.22)
            )
        }
    }
}

@MainActor
enum TextSelectionStatsFormatter {
    struct FormattedStats {
        let attributedString: NSAttributedString
        let plainText: String
    }

    private static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
    private static let unitFont = NSFont.systemFont(ofSize: 12, weight: .regular)
    private static let middotFont = NSFont.systemFont(ofSize: 12, weight: .semibold)

    static func format(
        metrics: TextSelectionMetrics,
        visibility: TextSelectionCountVisibility,
        palette: TextSelectionToolbarPalette
    ) -> FormattedStats? {
        var entries: [(value: Int, unit: String)] = []
        if visibility.words {
            entries.append((metrics.wordCount, metrics.wordCount == 1 ? "word" : "words"))
        }
        if visibility.characters {
            let count = metrics.nonWhitespaceCharacterCount
            entries.append((count, count == 1 ? "char" : "chars"))
        }
        if visibility.tokens, let tokenCount = metrics.tokenCount {
            entries.append((tokenCount, tokenCount == 1 ? "token" : "tokens"))
        }
        guard !entries.isEmpty else { return nil }

        let attributed = NSMutableAttributedString()
        let numberAttributes: [NSAttributedString.Key: Any] = [
            .font: numberFont,
            .foregroundColor: palette.primaryText
        ]
        let gapAttributes: [NSAttributedString.Key: Any] = [
            .font: unitFont,
            .kern: 2.2
        ]
        let unitAttributes: [NSAttributedString.Key: Any] = [
            .font: unitFont,
            .foregroundColor: palette.secondaryText
        ]
        let separatorAttributes: [NSAttributedString.Key: Any] = [
            .font: middotFont,
            .foregroundColor: palette.middotText
        ]

        var plainSegments: [String] = []
        for (index, entry) in entries.enumerated() {
            if index > 0 {
                attributed.append(NSAttributedString(string: "   ·   ", attributes: separatorAttributes))
            }
            let valueText = "\(entry.value)"
            attributed.append(NSAttributedString(string: valueText, attributes: numberAttributes))
            attributed.append(NSAttributedString(string: " ", attributes: gapAttributes))
            attributed.append(NSAttributedString(string: entry.unit, attributes: unitAttributes))
            plainSegments.append("\(valueText) \(entry.unit)")
        }

        return FormattedStats(
            attributedString: attributed,
            plainText: plainSegments.joined(separator: ", ")
        )
    }
}

@MainActor
final class TextSelectionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class TextSelectionActionButton: NSButton {
    static let diameter: CGFloat = 28

    private var palette = TextSelectionToolbarPalette.resolved()
    private var trackingArea: NSTrackingArea?
    private var isHovered = false {
        didSet { updateHighlightState() }
    }

    override var isHighlighted: Bool {
        didSet { updateHighlightState() }
    }

    init(
        action: TextSelectionAction,
        target: AnyObject?,
        selector: Selector,
        palette: TextSelectionToolbarPalette
    ) {
        self.palette = palette
        super.init(frame: .zero)
        self.target = target
        self.action = selector
        title = ""
        identifier = NSUserInterfaceItemIdentifier(action.rawValue)
        imagePosition = .imageOnly
        isBordered = false
        bezelStyle = .regularSquare
        setAccessibilityLabel(action.title)
        toolTip = action.title

        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        let image = NSImage(
            systemSymbolName: action.symbolName,
            accessibilityDescription: action.title
        )?.withSymbolConfiguration(symbolConfig)
        image?.isTemplate = true
        self.image = image

        wantsLayer = true
        layer?.cornerRadius = Self.diameter / 2
        layer?.masksToBounds = true
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.diameter),
            heightAnchor.constraint(equalToConstant: Self.diameter)
        ])
        applyPalette(palette)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
    }

    func applyPalette(_ palette: TextSelectionToolbarPalette) {
        self.palette = palette
        updateHighlightState()
    }

    private func updateHighlightState() {
        contentTintColor = (isHovered || isHighlighted) ? palette.iconHoverTint : palette.iconTint
        if isHighlighted {
            layer?.backgroundColor = palette.buttonPressedFill.cgColor
        } else if isHovered {
            layer?.backgroundColor = palette.buttonHoverFill.cgColor
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}

@MainActor
final class TextSelectionToolbarSurfaceView: NSView {
    static let bodyHeight: CGFloat = 36
    static let bodyCornerRadius: CGFloat = bodyHeight / 2
    static let caretHeight: CGFloat = 7
    static let caretHalfWidth: CGFloat = 7.5

    var onEffectiveAppearanceChange: (() -> Void)?

    private(set) var palette = TextSelectionToolbarPalette.resolved()
    private(set) var caretPlacement: TextSelectionCaretPlacement = .none
    private(set) var caretOffsetX: CGFloat = 0

    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onEffectiveAppearanceChange?()
    }

    func apply(
        palette: TextSelectionToolbarPalette,
        caretPlacement: TextSelectionCaretPlacement,
        caretOffsetX: CGFloat
    ) {
        self.palette = palette
        self.caretPlacement = caretPlacement
        self.caretOffsetX = caretOffsetX
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 2, bounds.height > 2 else { return }
        let path = makeSilhouettePath(in: bounds)
        palette.surfaceFill.setFill()
        path.fill()
        palette.borderStroke.setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    private func makeSilhouettePath(in bounds: CGRect) -> NSBezierPath {
        let caretHeight = caretPlacement == .none ? 0 : Self.caretHeight
        let bodyRect: CGRect
        switch caretPlacement {
        case .below:
            bodyRect = CGRect(
                x: 0.5,
                y: caretHeight + 0.5,
                width: bounds.width - 1,
                height: bounds.height - caretHeight - 1
            )
        case .above:
            bodyRect = CGRect(
                x: 0.5,
                y: 0.5,
                width: bounds.width - 1,
                height: bounds.height - caretHeight - 1
            )
        case .none:
            bodyRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        }

        let radius = min(bodyRect.height / 2, bodyRect.width / 2)
        let caretHalf = Self.caretHalfWidth
        let minCaretX = bodyRect.minX + radius + caretHalf + 2
        let maxCaretX = bodyRect.maxX - radius - caretHalf - 2
        let canDrawCaret = caretPlacement != .none && minCaretX <= maxCaretX
        guard canDrawCaret else {
            return NSBezierPath(roundedRect: bodyRect, xRadius: radius, yRadius: radius)
        }

        let tipX = min(max(caretOffsetX, minCaretX), maxCaretX)
        let path = NSBezierPath()
        path.move(to: CGPoint(x: bodyRect.minX + radius, y: bodyRect.minY))
        path.appendArc(
            withCenter: CGPoint(x: bodyRect.minX + radius, y: bodyRect.midY),
            radius: radius,
            startAngle: 270,
            endAngle: 90,
            clockwise: true
        )

        if caretPlacement == .above {
            appendTopCaret(to: path, tipX: tipX, edgeY: bodyRect.maxY, tipY: bounds.maxY - 0.5)
        }

        path.line(to: CGPoint(x: bodyRect.maxX - radius, y: bodyRect.maxY))
        path.appendArc(
            withCenter: CGPoint(x: bodyRect.maxX - radius, y: bodyRect.midY),
            radius: radius,
            startAngle: 90,
            endAngle: 270,
            clockwise: true
        )

        if caretPlacement == .below {
            appendBottomCaret(to: path, tipX: tipX, edgeY: bodyRect.minY, tipY: 0.5)
        }

        path.close()
        return path
    }

    private func appendTopCaret(
        to path: NSBezierPath,
        tipX: CGFloat,
        edgeY: CGFloat,
        tipY: CGFloat
    ) {
        let half = Self.caretHalfWidth
        path.line(to: CGPoint(x: tipX - half, y: edgeY))
        path.line(to: CGPoint(x: tipX - 1.2, y: tipY - 1.1))
        path.curve(
            to: CGPoint(x: tipX + 1.2, y: tipY - 1.1),
            controlPoint: CGPoint(x: tipX, y: tipY)
        )
        path.line(to: CGPoint(x: tipX + half, y: edgeY))
    }

    private func appendBottomCaret(
        to path: NSBezierPath,
        tipX: CGFloat,
        edgeY: CGFloat,
        tipY: CGFloat
    ) {
        let half = Self.caretHalfWidth
        path.line(to: CGPoint(x: tipX + half, y: edgeY))
        path.line(to: CGPoint(x: tipX + 1.2, y: tipY + 1.1))
        path.curve(
            to: CGPoint(x: tipX - 1.2, y: tipY + 1.1),
            controlPoint: CGPoint(x: tipX, y: tipY)
        )
        path.line(to: CGPoint(x: tipX - half, y: edgeY))
    }
}

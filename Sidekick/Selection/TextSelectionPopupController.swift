import AppKit

@MainActor
final class TextSelectionPopupController {
    private static let horizontalPadding: CGFloat = 14
    private static let verticalPadding: CGFloat = 9
    private static let selectionGap: CGFloat = 4

    private let panel: NSPanel
    private let label: NSTextField
    private let actionStack: NSStackView

    var onAction: ((TextSelectionAction) -> Void)?

    var frame: CGRect {
        panel.frame
    }

    var isVisible: Bool {
        panel.isVisible
    }

    init() {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        let effectView = NSVisualEffectView(frame: .zero)
        let label = NSTextField(labelWithString: "")
        let actionStack = NSStackView()

        self.panel = panel
        self.label = label
        self.actionStack = actionStack
        configure(panel: panel, effectView: effectView, label: label, actionStack: actionStack)
    }

    private func configure(
        panel: NSPanel,
        effectView: NSVisualEffectView,
        label: NSTextField,
        actionStack: NSStackView
    ) {
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false

        effectView.material = .hudWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 12
        effectView.layer?.masksToBounds = true

        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.required, for: .horizontal)

        actionStack.orientation = .horizontal
        actionStack.alignment = .centerY
        actionStack.spacing = 6

        let contentStack = NSStackView(views: [label, actionStack])
        contentStack.orientation = .horizontal
        contentStack.alignment = .centerY
        contentStack.spacing = 14
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        effectView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(
                equalTo: effectView.leadingAnchor,
                constant: Self.horizontalPadding
            ),
            contentStack.trailingAnchor.constraint(
                equalTo: effectView.trailingAnchor,
                constant: -Self.horizontalPadding
            ),
            contentStack.topAnchor.constraint(
                equalTo: effectView.topAnchor,
                constant: Self.verticalPadding
            ),
            contentStack.bottomAnchor.constraint(
                equalTo: effectView.bottomAnchor,
                constant: -Self.verticalPadding
            )
        ])
        panel.contentView = effectView
    }

    func show(
        metrics: TextSelectionMetrics,
        visibility: TextSelectionCountVisibility,
        tokenCountPending: Bool,
        selectionBounds: CGRect?,
        actions: [TextSelectionAction] = []
    ) {
        guard !visibility.tokens || !tokenCountPending else {
            dismiss()
            return
        }

        var values: [String] = []
        if visibility.words {
            values.append("Words \(metrics.wordCount)")
        }
        if visibility.characters {
            values.append("Chars \(metrics.nonWhitespaceCharacterCount)")
        }
        if visibility.tokens, let tokenCount = metrics.tokenCount {
            values.append("Tokens \(tokenCount)")
        }
        guard !values.isEmpty || !actions.isEmpty else {
            dismiss()
            return
        }

        label.stringValue = values.joined(separator: "   ·   ")
        label.toolTip = values.joined(separator: ", ")
        label.isHidden = values.isEmpty

        for button in actionStack.arrangedSubviews {
            actionStack.removeArrangedSubview(button)
            button.removeFromSuperview()
        }
        for action in actions {
            let button = NSButton(
                title: "",
                target: self,
                action: #selector(actionButtonPressed(_:))
            )
            button.image = NSImage(
                systemSymbolName: action.symbolName,
                accessibilityDescription: action.title
            )
            button.identifier = NSUserInterfaceItemIdentifier(action.rawValue)
            button.imagePosition = .imageOnly
            button.isBordered = false
            button.controlSize = .large
            button.setAccessibilityLabel(action.title)
            button.toolTip = action.title
            button.image = button.image?.withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: 18, weight: .bold)
            )
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
            actionStack.addArrangedSubview(button)
        }
        actionStack.isHidden = actions.isEmpty

        panel.contentView?.layoutSubtreeIfNeeded()
        let contentSize = panel.contentView?.fittingSize ?? .zero
        guard contentSize.width > 0, contentSize.height > 0 else {
            dismiss()
            return
        }

        panel.setContentSize(contentSize)
        let targetScreen = selectionBounds.flatMap { screen(containing: $0) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let targetScreen else {
            dismiss()
            return
        }
        let origin: CGPoint
        if let selectionBounds {
            origin = anchoredOrigin(
                above: selectionBounds,
                panelSize: contentSize,
                visibleFrame: targetScreen.visibleFrame
            )
        } else {
            origin = fallbackOrigin(panelSize: contentSize, visibleFrame: targetScreen.visibleFrame)
        }
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()
    }

    @objc private func actionButtonPressed(_ sender: NSButton) {
        guard let rawValue = sender.identifier?.rawValue,
              let action = TextSelectionAction(rawValue: rawValue) else {
            return
        }
        onAction?(action)
    }

    private func screen(containing bounds: CGRect) -> NSScreen? {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        return NSScreen.screens.first(where: { $0.frame.contains(center) })
            ?? NSScreen.screens.first(where: { $0.frame.intersects(bounds) })
    }

    private func anchoredOrigin(
        above bounds: CGRect,
        panelSize: CGSize,
        visibleFrame: CGRect
    ) -> CGPoint {
        var originX = bounds.midX - panelSize.width / 2
        var originY = bounds.maxY + Self.selectionGap
        if originY + panelSize.height > visibleFrame.maxY {
            originY = bounds.minY - panelSize.height - Self.selectionGap
        }
        originX = min(max(originX, visibleFrame.minX), visibleFrame.maxX - panelSize.width)
        originY = min(max(originY, visibleFrame.minY), visibleFrame.maxY - panelSize.height)
        return CGPoint(x: originX, y: originY)
    }

    private func fallbackOrigin(panelSize: CGSize, visibleFrame: CGRect) -> CGPoint {
        let originX = min(
            max(visibleFrame.midX - panelSize.width / 2, visibleFrame.minX),
            visibleFrame.maxX - panelSize.width
        )
        let originY = min(
            max(visibleFrame.maxY - panelSize.height - Self.selectionGap, visibleFrame.minY),
            visibleFrame.maxY - panelSize.height
        )
        return CGPoint(x: originX, y: originY)
    }

    func dismiss() {
        panel.orderOut(nil)
    }
}
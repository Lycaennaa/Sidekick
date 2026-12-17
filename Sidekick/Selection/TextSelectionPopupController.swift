import AppKit
import QuartzCore

@MainActor
final class TextSelectionPopupController {
    private static let selectionGap: CGFloat = 4
    private static let statsLeadingPadding: CGFloat = 15
    private static let compactEdgePadding: CGFloat = 4
    private static let verticalBodyPadding: CGFloat = 4
    private static let popInDuration: TimeInterval = 0.12

    private struct RenderSnapshot {
        let metrics: TextSelectionMetrics
        let visibility: TextSelectionCountVisibility
        let selectionBounds: CGRect?
        let actions: [TextSelectionAction]
    }

    private let panel: TextSelectionPanel
    private let surfaceView: TextSelectionToolbarSurfaceView
    private let label: NSTextField
    private let dividerView: NSView
    private let actionStack: NSStackView
    private let contentStack: NSStackView
    private let reduceMotion: () -> Bool

    private var leadingConstraint: NSLayoutConstraint?
    private var trailingConstraint: NSLayoutConstraint?
    private var topConstraint: NSLayoutConstraint?
    private var bottomConstraint: NSLayoutConstraint?
    private var actionButtons: [TextSelectionActionButton] = []
    private var lastSnapshot: RenderSnapshot?

    var onAction: ((TextSelectionAction) -> Void)?

    var frame: CGRect {
        panel.frame
    }

    var isVisible: Bool {
        panel.isVisible
    }

    var currentCaretPlacement: TextSelectionCaretPlacement {
        surfaceView.caretPlacement
    }

    var currentCaretOffsetX: CGFloat {
        surfaceView.caretOffsetX
    }

    init(
        reduceMotion: @escaping () -> Bool = {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }
    ) {
        self.reduceMotion = reduceMotion
        let panel = TextSelectionPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        let surfaceView = TextSelectionToolbarSurfaceView(frame: .zero)
        let label = NSTextField(labelWithString: "")
        let dividerView = NSView(frame: .zero)
        let actionStack = NSStackView()
        let contentStack = NSStackView(views: [label, dividerView, actionStack])

        self.panel = panel
        self.surfaceView = surfaceView
        self.label = label
        self.dividerView = dividerView
        self.actionStack = actionStack
        self.contentStack = contentStack
        configureHierarchy()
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

        let palette = TextSelectionToolbarPalette.resolved()
        let formattedStats = TextSelectionStatsFormatter.format(
            metrics: metrics,
            visibility: visibility,
            palette: palette
        )
        guard formattedStats != nil || !actions.isEmpty else {
            dismiss()
            return
        }

        lastSnapshot = RenderSnapshot(
            metrics: metrics,
            visibility: visibility,
            selectionBounds: selectionBounds,
            actions: actions
        )

        let wasVisible = panel.isVisible
        applyContent(formattedStats: formattedStats, actions: actions, palette: palette)
        presentPanel(selectionBounds: selectionBounds, palette: palette, animate: !wasVisible)
    }

    func refreshAppearance() {
        let palette = TextSelectionToolbarPalette.resolved()
        if let lastSnapshot, isVisible {
            let formattedStats = TextSelectionStatsFormatter.format(
                metrics: lastSnapshot.metrics,
                visibility: lastSnapshot.visibility,
                palette: palette
            )
            if let formattedStats {
                label.attributedStringValue = formattedStats.attributedString
            }
            dividerView.layer?.backgroundColor = palette.dividerFill.cgColor
            actionButtons.forEach { $0.applyPalette(palette) }
            surfaceView.apply(
                palette: palette,
                caretPlacement: surfaceView.caretPlacement,
                caretOffsetX: surfaceView.caretOffsetX
            )
            panel.invalidateShadow()
        } else {
            dividerView.layer?.backgroundColor = palette.dividerFill.cgColor
            actionButtons.forEach { $0.applyPalette(palette) }
            surfaceView.apply(
                palette: palette,
                caretPlacement: surfaceView.caretPlacement,
                caretOffsetX: surfaceView.caretOffsetX
            )
        }
    }

    func dismiss() {
        lastSnapshot = nil
        panel.orderOut(nil)
        panel.alphaValue = 1
    }

    private func configureHierarchy() {
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none

        surfaceView.onEffectiveAppearanceChange = { [weak self] in
            self?.refreshAppearance()
        }

        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)

        dividerView.wantsLayer = true
        dividerView.layer?.cornerRadius = 0.5
        dividerView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dividerView.widthAnchor.constraint(equalToConstant: 1),
            dividerView.heightAnchor.constraint(equalToConstant: 16)
        ])

        actionStack.orientation = .horizontal
        actionStack.alignment = .centerY
        actionStack.spacing = 2

        contentStack.orientation = .horizontal
        contentStack.alignment = .centerY
        contentStack.spacing = 10
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        surfaceView.addSubview(contentStack)

        let leading = contentStack.leadingAnchor.constraint(
            equalTo: surfaceView.leadingAnchor,
            constant: Self.statsLeadingPadding
        )
        let trailing = contentStack.trailingAnchor.constraint(
            equalTo: surfaceView.trailingAnchor,
            constant: -Self.compactEdgePadding
        )
        let top = contentStack.topAnchor.constraint(
            equalTo: surfaceView.topAnchor,
            constant: Self.verticalBodyPadding
        )
        let bottom = contentStack.bottomAnchor.constraint(
            equalTo: surfaceView.bottomAnchor,
            constant: -Self.verticalBodyPadding
        )
        leadingConstraint = leading
        trailingConstraint = trailing
        topConstraint = top
        bottomConstraint = bottom
        NSLayoutConstraint.activate([leading, trailing, top, bottom])

        panel.contentView = surfaceView
    }

    private func applyContent(
        formattedStats: TextSelectionStatsFormatter.FormattedStats?,
        actions: [TextSelectionAction],
        palette: TextSelectionToolbarPalette
    ) {
        if let formattedStats {
            label.attributedStringValue = formattedStats.attributedString
            label.toolTip = formattedStats.plainText
            label.isHidden = false
        } else {
            label.stringValue = ""
            label.toolTip = nil
            label.isHidden = true
        }

        for button in actionStack.arrangedSubviews {
            actionStack.removeArrangedSubview(button)
            button.removeFromSuperview()
        }
        actionButtons = actions.map { action in
            let button = TextSelectionActionButton(
                action: action,
                target: self,
                selector: #selector(actionButtonPressed(_:)),
                palette: palette
            )
            actionStack.addArrangedSubview(button)
            return button
        }
        actionStack.isHidden = actions.isEmpty

        let hasStats = formattedStats != nil
        let hasActions = !actions.isEmpty
        dividerView.isHidden = !(hasStats && hasActions)
        dividerView.layer?.backgroundColor = palette.dividerFill.cgColor

        leadingConstraint?.constant = hasStats ? Self.statsLeadingPadding : Self.compactEdgePadding
        trailingConstraint?.constant = -(hasActions ? Self.compactEdgePadding : Self.statsLeadingPadding)
        contentStack.setCustomSpacing(hasStats && hasActions ? 11 : 0, after: label)
        contentStack.setCustomSpacing(hasStats && hasActions ? 6 : 0, after: dividerView)
    }

    private func presentPanel(
        selectionBounds: CGRect?,
        palette: TextSelectionToolbarPalette,
        animate: Bool
    ) {
        let initialCaret: TextSelectionCaretPlacement = selectionBounds == nil ? .none : .below
        applyCaretInsets(for: initialCaret)
        surfaceView.layoutSubtreeIfNeeded()
        var contentSize = surfaceView.fittingSize
        contentSize.height = TextSelectionToolbarSurfaceView.bodyHeight
            + (initialCaret == .none ? 0 : TextSelectionToolbarSurfaceView.caretHeight)
        guard contentSize.width > 0, contentSize.height > 0 else {
            dismiss()
            return
        }

        guard let targetScreen = selectionBounds.flatMap({ screen(containing: $0) })
            ?? NSScreen.main
            ?? NSScreen.screens.first else {
            dismiss()
            return
        }

        let layout = TextSelectionPopupLayoutSpec(
            panelSize: contentSize,
            bodyCornerRadius: TextSelectionToolbarSurfaceView.bodyCornerRadius,
            caretHalfWidth: TextSelectionToolbarSurfaceView.caretHalfWidth,
            selectionGap: Self.selectionGap
        )
        let placement = TextSelectionPlacementResolver.popupPlacement(
            for: selectionBounds,
            layout: layout,
            visibleFrame: targetScreen.visibleFrame
        )
        applyCaretInsets(for: placement.caretPlacement)
        surfaceView.apply(
            palette: palette,
            caretPlacement: placement.caretPlacement,
            caretOffsetX: placement.caretOffsetX
        )
        surfaceView.layoutSubtreeIfNeeded()
        displayPanel(at: CGRect(origin: placement.origin, size: contentSize), animate: animate)
    }

    private func displayPanel(at targetFrame: CGRect, animate: Bool) {
        panel.setFrame(targetFrame, display: true)
        surfaceView.displayIfNeeded()
        panel.invalidateShadow()
        if animate, !reduceMotion() {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.popInDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
    }

    private func applyCaretInsets(for caretPlacement: TextSelectionCaretPlacement) {
        let caretHeight = TextSelectionToolbarSurfaceView.caretHeight
        let bodyPad = Self.verticalBodyPadding
        switch caretPlacement {
        case .below:
            topConstraint?.constant = bodyPad
            bottomConstraint?.constant = -(bodyPad + caretHeight)
        case .above:
            topConstraint?.constant = bodyPad + caretHeight
            bottomConstraint?.constant = -bodyPad
        case .none:
            topConstraint?.constant = bodyPad
            bottomConstraint?.constant = -bodyPad
        }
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
}

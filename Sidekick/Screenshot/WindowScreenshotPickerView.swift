import AppKit
import CoreGraphics

@MainActor
final class WindowScreenshotSelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class WindowScreenshotSelectionView: NSView {
    var windows: [ScreenshotWindow]
    var onSelect: ((CGWindowID) -> Void)?
    var onHover: ((CGWindowID?) -> Void)?
    var onCopyHoveredWindow: (() -> Void)?
    var onSaveHoveredWindow: (() -> Void)?
    var onCancel: (() -> Void)?
    private var hoveredID: CGWindowID?
    private var isSearchingForWindows = true

    init(frame: NSRect, windows: [ScreenshotWindow]) {
        self.windows = windows
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseMoved, .inVisibleRect],
            owner: self
        ))
    }

    required init?(coder: NSCoder) { nil }

    func updateWindows(
        _ windows: [ScreenshotWindow],
        searching: Bool,
        pointerLocation: CGPoint
    ) -> CGWindowID? {
        self.windows = windows
        isSearchingForWindows = searching
        hoveredID = ScreenshotWindowHitTesting.frontmostWindowID(at: pointerLocation, windows: windows)
        needsDisplay = true
        return hoveredID
    }

    override var acceptsFirstResponder: Bool { true }

    override func mouseMoved(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
        if let hoveredID {
            onSelect?(hoveredID)
        } else {
            onCancel?()
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 8: onCopyHoveredWindow?()
        case 36, 76: onSaveHoveredWindow?()
        case 53: onCancel?()
        default: super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.28).setFill()
        bounds.fill()
        let instruction = (isSearchingForWindows
            ? "Looking for capturable windows… • Escape or click to cancel"
            : "Click a window to capture • C copy only • Return save & copy • Esc cancel") as NSString
        let instructionAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let instructionSize = instruction.size(withAttributes: instructionAttributes)
        instruction.draw(
            at: CGPoint(x: (bounds.width - instructionSize.width) / 2, y: bounds.maxY - instructionSize.height - 24),
            withAttributes: instructionAttributes
        )
        guard let hovered = windows.first(where: { $0.id == hoveredID }) else { return }
        let rect = hovered.selectionFrame
        let accent = NSColor.controlAccentColor
        accent.withAlphaComponent(0.25).setFill()
        rect.fill()
        accent.setStroke()
        let border = NSBezierPath(rect: rect)
        border.lineWidth = 2
        border.stroke()
        let label = "\(hovered.applicationName) — \(hovered.title)" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let labelHeight = min(26, rect.height)
        let labelRect = CGRect(
            x: rect.minX,
            y: rect.maxY - labelHeight,
            width: max(1, rect.width),
            height: labelHeight
        )
        NSColor.black.withAlphaComponent(0.8).setFill()
        NSBezierPath(roundedRect: labelRect, xRadius: 5, yRadius: 5).fill()
        label.draw(
            with: labelRect.insetBy(dx: 8, dy: 4),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: attributes,
            context: nil
        )
    }

    private func updateHover(at point: CGPoint) {
        let found = ScreenshotWindowHitTesting.frontmostWindowID(at: point, windows: windows)
        let changed = found != hoveredID
        hoveredID = found
        onHover?(found)
        if changed { needsDisplay = true }
    }
}

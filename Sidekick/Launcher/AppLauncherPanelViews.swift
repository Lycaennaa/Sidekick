import AppKit

@MainActor
final class AppLauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AppLauncherSurfaceView: NSView {
    var onAppearanceChange: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.borderWidth = 1
        refreshAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
        onAppearanceChange?()
    }

    private func refreshAppearance() {
        layer?.backgroundColor = AppTheme.surface.cgColor
        layer?.borderColor = AppTheme.border.cgColor
    }
}

@MainActor
final class AppLauncherTableRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard AppTheme.resolvedAppearance == .amoledBlack else {
            super.drawSelection(in: dirtyRect)
            return
        }

        let selectionBounds = bounds.insetBy(dx: 2, dy: 2)
        let selection = NSBezierPath(
            roundedRect: selectionBounds,
            xRadius: 8,
            yRadius: 8
        )
        AppTheme.surface.setFill()
        selection.fill()
        NSColor.controlAccentColor.setStroke()
        selection.lineWidth = 1
        selection.stroke()
    }
}

@MainActor
final class AppLauncherTableView: NSTableView {
    var contextMenuProvider: ((Int) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        return contextMenuProvider?(row(at: point)) ?? super.menu(for: event)
    }
}

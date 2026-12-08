import AppKit

@MainActor
final class BrowserPickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PickerSurfaceView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        applyTheme()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    private func applyTheme() {
        layer?.backgroundColor = AppTheme.surface.cgColor
        layer?.borderColor = AppTheme.border.cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = 14
        layer?.masksToBounds = true
    }
}

@MainActor
final class PickerStripView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
final class PickerBrowserItemView: NSView {
    override var isFlipped: Bool { true }
}
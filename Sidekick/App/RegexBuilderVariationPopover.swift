import AppKit

/// Opaque variations popover for the Regex Builder preset table.
///
/// A native `NSMenu` pop-up is always translucent, so the variations
/// live in an `NSPopover` anchored just below the selected row's
/// bottom edge, next to the preset the user clicked.
extension RegexBuilderView {
    /// Present the variations in an opaque popover anchored just below
    /// the selected row's bottom edge, so it opens next to the preset
    /// the user clicked without covering it.
    func showVariationPicker(for family: RegexPresetFamily) {
        guard let window else { return }
        let row = presetTableView.selectedRow
        guard row >= 0 else { return }
        // A second `show` on an already-shown popover is a no-op, so
        // dismiss first: the new family must re-anchor and swap content.
        dismissVariationPopover()
        variationPopover.contentViewController = makeVariationContentViewController(for: family)
        variationPopover.behavior = .transient
        variationPopover.show(relativeTo: presetTableView.rect(ofRow: row), of: presetTableView, preferredEdge: .maxY)
    }

    func dismissVariationPopover() {
        if variationPopover.isShown {
            variationPopover.performClose(nil)
        }
    }

    private func makeVariationContentViewController(for family: RegexPresetFamily) -> NSViewController {
        let controller = NSViewController()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        for preset in family.presets {
            let row = VariationRowView()
            row.preset = preset
            row.onTap = { [weak self] chosen in self?.variationChosen(chosen, familyTitle: family.title) }
            row.translatesAutoresizingMaskIntoConstraints = false
            let titleField = NSTextField(labelWithString: preset.title)
            titleField.font = .systemFont(ofSize: 13, weight: .semibold)
            titleField.translatesAutoresizingMaskIntoConstraints = false
            let blurbField = NSTextField(labelWithString: preset.blurb)
            blurbField.font = .systemFont(ofSize: 11)
            blurbField.textColor = .secondaryLabelColor
            blurbField.translatesAutoresizingMaskIntoConstraints = false
            let inner = NSStackView(views: [titleField, blurbField])
            inner.orientation = .vertical
            inner.alignment = .leading
            inner.spacing = 2
            inner.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(inner)
            NSLayoutConstraint.activate([
                inner.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 12),
                inner.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -12),
                inner.topAnchor.constraint(equalTo: row.topAnchor, constant: 8),
                inner.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -8)
            ])
            stack.addArrangedSubview(row)
        }
        controller.view = NSView()
        controller.view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: controller.view.topAnchor),
            stack.bottomAnchor.constraint(equalTo: controller.view.bottomAnchor)
        ])
        controller.view.wantsLayer = true
        controller.view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        return controller
    }

    private func variationChosen(_ preset: RegexPreset, familyTitle: String) {
        dismissVariationPopover()
        apply(preset, familyTitle: familyTitle)
    }
}

/// One tappable row in the variations popover: a bold title over a
/// smaller blurb. A plain view with two labels (rather than an
/// `NSButton`) so the two-line layout sizes correctly.
private final class VariationRowView: NSView {
    var preset: RegexPreset?
    var onTap: ((RegexPreset) -> Void)?

    override func mouseDown(with event: NSEvent) {
        guard let preset else { return }
        onTap?(preset)
    }
}

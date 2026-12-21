import AppKit

/// A no-code builder for regular expressions. Pick a preset family, paste
/// an example, or add pieces one at a time. The pattern field is editable:
/// hand edits stay in control until the next preset or piece is added.
/// All pattern logic lives in `RegexBuilder`.
@MainActor
final class RegexBuilderView: NSView {
    private var state = RegexBuilderState()
    /// Last-applied preset per family, so a row shows the variation the
    /// user actually picked instead of always the first variation.
    private var appliedPresetByFamily: [String: RegexPreset] = [:]
    /// Debounced matching: hand-edited patterns can be catastrophic
    /// (nested quantifiers), so matching runs off the main thread after
    /// a quiet period, and only the newest generation may render.
    private var matchTask: Task<Void, Never>?
    private var matchGeneration = 0

    let presetTableView = NSTableView()
    private let piecePicker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let pieceTextField = NSTextField()
    private let pieceAddButton = NSButton(title: "Add piece", target: nil, action: nil)
    private let repeatPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let caseInsensitiveCheckBox = NSButton(
        checkboxWithTitle: "Match regardless of capital letters", target: nil, action: nil
    )
    private let patternField = NSTextField()
    private let copyButton = NSButton(title: "Copy pattern", target: nil, action: nil)
    private let explanationLabel = NSTextField(wrappingLabelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let testTextView = NSTextView()
    private let previewTextView = NSTextView()
    private let resetButton = NSButton(title: "Start over", target: nil, action: nil)
    private let exampleField = NSTextField()
    private let matchThisButton = NSButton(title: "Match this", target: nil, action: nil)
    /// Opaque popover listing a preset family's variations.
    let variationPopover = NSPopover()

    /// What one "piece" can be. The picker shows plain words; the text
    /// field only appears for the two kinds that need input.
    private enum PieceKind: String, CaseIterable {
        case exactText, digit, letter, hexDigit, anyCharacter, wordCharacter,
             letterDigitOrUnderscore, capitalizedWord, startOfLine, endOfLine

        var title: String {
            switch self {
            case .exactText: "Exact text"
            case .digit: "Any digit"
            case .letter: "Any letter"
            case .hexDigit: "Any hex digit (0–9, a–f)"
            case .anyCharacter: "Any character"
            case .wordCharacter: "Any letter, number, or underscore"
            case .letterDigitOrUnderscore: "Any letter, number, or underscore"
            case .capitalizedWord: "A capitalized word (Apple)"
            case .startOfLine: "Start of line"
            case .endOfLine: "End of line"
            }
        }

        var needsText: Bool { self == .exactText }

        var part: RegexPart? {
            switch self {
            case .digit: .digit
            case .letter: .letter
            case .hexDigit: .hexDigit
            case .anyCharacter: .anyCharacter
            case .wordCharacter: .wordCharacter
            case .letterDigitOrUnderscore: .letterDigitOrUnderscore
            case .capitalizedWord: .capitalizedWord
            case .startOfLine: .startOfLine
            case .endOfLine: .endOfLine
            case .exactText: nil
            }
        }
    }

    private static let repeatChoices: [RegexQuantifier] = [
        .exactly(1), .oneOrMore, .zeroOrMore, .zeroOrOne, .exactly(2), .exactly(3),
        .atLeast(2), .between(2, 4)
    ]

    init() {
        super.init(frame: .zero)
        buildView()
        configureControls()
        refreshAll()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    // MARK: - Setup

    private func configureControls() {
        for kind in PieceKind.allCases {
            let item = NSMenuItem(title: kind.title, action: nil, keyEquivalent: "")
            item.representedObject = kind.rawValue
            piecePicker.menu?.addItem(item)
        }
        piecePicker.selectItem(at: 0)
        piecePicker.isBordered = true
        piecePicker.setAccessibilityLabel("What kind of piece to add")

        pieceTextField.placeholderString = "e.g. hello"
        pieceTextField.setAccessibilityLabel("Text for the exact-text piece")
        pieceAddButton.target = self
        pieceAddButton.action = #selector(addPiece)
        piecePicker.action = #selector(pieceKindChanged)
        piecePicker.target = self
        pieceKindChanged()

        for quantifier in Self.repeatChoices {
            repeatPopUp.menu?.addItem(withTitle: quantifier.label, action: nil, keyEquivalent: "")
        }
        repeatPopUp.selectItem(at: 0)
        repeatPopUp.isBordered = true
        repeatPopUp.setAccessibilityLabel("How many times the last piece repeats")
        repeatPopUp.target = self
        repeatPopUp.action = #selector(repeatChanged)

        caseInsensitiveCheckBox.target = self
        caseInsensitiveCheckBox.action = #selector(toggleCaseInsensitive(_:))
        copyButton.target = self
        copyButton.action = #selector(copyPattern)
        resetButton.target = self
        resetButton.action = #selector(resetAll)
        exampleField.placeholderString = "Paste one example, e.g. 2024-01-31"
        exampleField.setAccessibilityLabel("Example to match")
        matchThisButton.target = self
        matchThisButton.action = #selector(matchThisExample)
        patternField.isEditable = true
        patternField.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        patternField.delegate = self
        patternField.placeholderString = "Your pattern appears here"
        patternField.setAccessibilityLabel("Pattern")

        presetTableView.dataSource = self
        presetTableView.delegate = self
        presetTableView.headerView = nil
        presetTableView.rowHeight = 48
        presetTableView.intercellSpacing = NSSize(width: 0, height: 4)
        presetTableView.allowsEmptySelection = true
        presetTableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        presetTableView.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("RegexPresetFamily")))

        testTextView.delegate = self
        testTextView.isEditable = true
        testTextView.isRichText = false
        testTextView.font = .systemFont(ofSize: 13)
        testTextView.textColor = .labelColor
        testTextView.drawsBackground = true
        testTextView.backgroundColor = .textBackgroundColor
        testTextView.string = "Paste text here to see what matches."
        previewTextView.isEditable = false
        previewTextView.isRichText = true
        previewTextView.font = .systemFont(ofSize: 13)
        previewTextView.textColor = .labelColor
        previewTextView.drawsBackground = true
        previewTextView.backgroundColor = .textBackgroundColor
    }

    private func buildView() {
        let title = NSTextField(labelWithString: "Regex Builder")
        title.font = .systemFont(ofSize: 26, weight: .bold)
        let detail = NSTextField(wrappingLabelWithString: """
            Pick a preset, paste one example, or add pieces one at a time. \
            You can also edit the pattern directly.
            """)
        detail.textColor = .secondaryLabelColor

        let presets = Self.sectionTitle("Start with a preset")
        let presetScroll = makeScrollView(document: presetTableView, height: 268)
        let example = makeExampleSection()
        let add = makeAddPieceSection()
        let patternTitle = Self.sectionTitle("Your pattern")
        let patternRow = NSStackView(views: [patternField, copyButton])
        patternRow.orientation = .horizontal
        patternRow.alignment = .centerY
        patternRow.spacing = 12
        patternField.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let testTitle = Self.sectionTitle("Test it on your own text")
        let testScroll = makeScrollView(document: testTextView, height: 110)
        let previewTitle = Self.sectionTitle("Matches highlighted")
        let previewScroll = makeScrollView(document: previewTextView, height: 110)

        let stack = NSStackView(views: [
            title, detail,
            presets, presetScroll,
            example,
            add,
            patternTitle, patternRow, explanationLabel, statusLabel,
            testTitle, testScroll,
            previewTitle, previewScroll,
            resetButton
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        configureSettingsPageStack(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    private func makeScrollView(document: NSView, height: CGFloat) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.documentView = document
        scrollView.heightAnchor.constraint(equalToConstant: height).isActive = true
        return scrollView
    }

    private func makeExampleSection() -> NSView {
        let exampleTitle = Self.sectionTitle("Or paste one example")
        let exampleHint = NSTextField(wrappingLabelWithString: """
            Type or paste one thing you want to find, like 2024-01-31, and we \
            build a pattern that matches things shaped like it.
            """)
        exampleHint.textColor = .secondaryLabelColor
        let exampleRow = NSStackView(views: [exampleField, matchThisButton])
        exampleRow.orientation = .horizontal
        exampleRow.alignment = .centerY
        exampleRow.spacing = 12
        exampleField.widthAnchor.constraint(equalToConstant: 320).isActive = true
        let stack = NSStackView(views: [exampleTitle, exampleHint, exampleRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        return stack
    }

    private func makeAddPieceSection() -> NSView {
        let title = Self.sectionTitle("Or add a piece")
        let hint = NSTextField(wrappingLabelWithString: """
            Choose what kind of piece to add, then press Add piece. \
            The last piece can be repeated with the repeat choices below.
            """)
        hint.textColor = .secondaryLabelColor
        let row = NSStackView(views: [piecePicker, pieceTextField, pieceAddButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        pieceTextField.widthAnchor.constraint(equalToConstant: 220).isActive = true
        let repeatRow = NSStackView(views: [
            NSTextField(labelWithString: "Repeat last piece:"),
            repeatPopUp
        ])
        repeatRow.orientation = .horizontal
        repeatRow.alignment = .centerY
        repeatRow.spacing = 12
        let stack = NSStackView(views: [title, hint, row, repeatRow, caseInsensitiveCheckBox])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        return stack
    }

    private static func sectionTitle(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 17, weight: .semibold)
        label.alignment = .left
        return label
    }
}

// MARK: - Actions

extension RegexBuilderView {
    @objc private func matchThisExample() {
        let example = exampleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !example.isEmpty else { return }
        state.matchExample(example)
        testTextView.string = example
        exampleField.stringValue = ""
        refreshAll()
    }

    @objc private func pieceKindChanged() {
        pieceTextField.isEnabled = selectedKind?.needsText ?? false
    }

    @objc private func repeatChanged() {
        let index = repeatPopUp.indexOfSelectedItem
        guard Self.repeatChoices.indices.contains(index) else { return }
        state.setRepeat(Self.repeatChoices[index])
        refreshAll()
    }

    private var selectedKind: PieceKind? {
        PieceKind(rawValue: piecePicker.selectedItem?.representedObject as? String ?? "")
    }

    @objc private func addPiece() {
        guard let kind = selectedKind else { return }
        if kind.needsText {
            let text = pieceTextField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            pieceTextField.stringValue = ""
            state.addPiece(part: .literal(text), quantifier: selectedRepeat)
        } else if let part = kind.part {
            state.addPiece(part: part, quantifier: selectedRepeat)
        } else {
            return
        }
        // Reset the repeat choice so the next piece starts from
        // "Exactly 1 time" instead of inheriting a stale selection.
        repeatPopUp.selectItem(at: 0)
        refreshAll()
    }

    private var selectedRepeat: RegexQuantifier? {
        guard repeatPopUp.isEnabled else { return nil }
        let index = repeatPopUp.indexOfSelectedItem
        return Self.repeatChoices.indices.contains(index) ? Self.repeatChoices[index] : nil
    }

    @objc private func toggleCaseInsensitive(_ sender: NSButton) {
        state.setCaseInsensitive(sender.state == .on)
        refreshAll()
    }

    @objc private func copyPattern() {
        let pattern = patternField.stringValue
        guard !pattern.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(pattern, forType: .string)
        statusLabel.stringValue = "Copied to clipboard."
    }

    @objc private func resetAll() {
        state.reset()
        appliedPresetByFamily = [:]
        presetTableView.reloadData()
        caseInsensitiveCheckBox.state = .off
        testTextView.string = ""
        refreshAll()
    }
}

// MARK: - Refresh

extension RegexBuilderView {
    /// Rebuild the pattern display, explanation, status, and preview
    /// from one captured match result. The pattern compiles at most
    /// once per refresh; status count and preview highlights derive
    /// from that single result.
    private func refreshAll() {
        if !state.patternIsHandEdited {
            patternField.stringValue = state.displayPattern
        }
        let pattern = patternField.stringValue
        copyButton.isEnabled = !pattern.isEmpty
        if !state.patternIsHandEdited {
            explanationLabel.stringValue = RegexBuilder.explanation(for: state.steps)
        }
        // Explanation for a hand edit depends on whether the pattern
        // compiles, which is known only after the background match.
        scheduleMatch(pattern: pattern)
        // The repeat pop-up only matters when the last piece can take
        // a repeat; anchors (start/end of line) take none.
        repeatPopUp.isEnabled = state.steps.last?.part.takesQuantifier ?? false
    }

    /// Debounce matching so a catastrophic hand-edited pattern does
    /// not freeze the main thread on every keystroke. The match runs
    /// off the main actor; only the newest generation renders.
    private func scheduleMatch(pattern: String) {
        matchTask?.cancel()
        matchGeneration += 1
        let generation = matchGeneration
        let text = testTextView.string
        let caseInsensitive = state.caseInsensitive
        let handEdited = state.patternIsHandEdited
        matchTask = Task(priority: .userInitiated) { [weak self] in
            // Debounce on the main actor (cheap; just waits), then run
            // the potentially expensive match off the main actor so a
            // catastrophic hand-edited pattern cannot freeze the UI.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            let result = await Self.matchOffMainActor(
                in: text, pattern: pattern, caseInsensitive: caseInsensitive)
            guard !Task.isCancelled, generation == self.matchGeneration else { return }
            if handEdited {
                self.explanationLabel.stringValue = result.isValid
                    ? "Hand-edited pattern."
                    : "This pattern cannot be used. Check the pattern for a typo."
            }
            self.refreshStatus(pattern: pattern, ranges: result.ranges, isValid: result.isValid)
            self.refreshPreview(ranges: result.ranges)
        }
    }

    /// Runs `RegexBuilder.match` off the main actor without inheriting
    /// the caller's isolation. The closure is nonisolated and captures
    /// only `Sendable` values, so the child task runs on the global
    /// executor; cancellation is handled by the owning `matchTask`.
    nonisolated private static func matchOffMainActor(
        in text: String, pattern: String, caseInsensitive: Bool
    ) async -> (isValid: Bool, ranges: [NSRange]) {
        await Task(priority: .userInitiated) {
            RegexBuilder.match(
                in: text, pattern: pattern, caseInsensitive: caseInsensitive)
        }.value
    }

    private func refreshStatus(pattern: String, ranges: [NSRange], isValid: Bool) {
        if state.patternIsHandEdited {
            if isValid {
                statusLabel.stringValue = countText(ranges.count)
            } else {
                statusLabel.stringValue = "This pattern cannot be used."
            }
        } else if let reason = RegexBuilder.invalidReason(for: state.steps) {
            statusLabel.stringValue = reason
        } else {
            statusLabel.stringValue = countText(ranges.count)
        }
        statusLabel.textColor = .secondaryLabelColor
    }

    private func countText(_ count: Int) -> String {
        count == 0 ? "No matches in your test text yet."
            : "Found \(count) match\(count == 1 ? "" : "es")."
    }

    private func refreshPreview(ranges: [NSRange]) {
        let text = testTextView.string
        let attributed = NSMutableAttributedString(
            string: text,
            attributes: [
                .font: NSFont.systemFont(ofSize: 13),
                .foregroundColor: NSColor.labelColor
            ]
        )
        for range in ranges where range.length > 0 {
            attributed.addAttribute(
                .backgroundColor,
                value: NSColor.controlAccentColor.withAlphaComponent(0.25),
                range: range
            )
        }
        previewTextView.textStorage?.setAttributedString(attributed)
    }
}

// MARK: - Preset table

extension RegexBuilderView: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        RegexBuilderPresets.families.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard RegexBuilderPresets.families.indices.contains(row) else { return nil }
        let family = RegexBuilderPresets.families[row]
        let preset = appliedPresetByFamily[family.title] ?? family.presets.first
        let titleField = NSTextField(labelWithString: family.title)
        titleField.font = .systemFont(ofSize: 13, weight: .semibold)
        let blurbField = NSTextField(labelWithString: preset?.blurb ?? "")
        blurbField.font = .systemFont(ofSize: 12)
        blurbField.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [titleField, blurbField])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard presetTableView.selectedRow >= 0,
              RegexBuilderPresets.families.indices.contains(presetTableView.selectedRow) else { return }
        let family = RegexBuilderPresets.families[presetTableView.selectedRow]
        if family.hasVariations {
            showVariationPicker(for: family)
        } else if let preset = family.presets.first {
            dismissVariationPopover()
            apply(preset, familyTitle: family.title)
        }
    }

    func apply(_ preset: RegexPreset, familyTitle: String? = nil) {
        state.applyPreset(preset)
        if let familyTitle { appliedPresetByFamily[familyTitle] = preset }
        testTextView.string = preset.sampleText
        // viewFor reads appliedPresetByFamily; cached row views keep
        // the old blurb until the table rebuilds them.
        presetTableView.reloadData()
        refreshAll()
    }
}

// MARK: - Editing

extension RegexBuilderView: NSTextViewDelegate, NSTextFieldDelegate {
    func textDidChange(_ notification: Notification) {
        refreshAll()
    }

    func controlTextDidChange(_ obj: Notification) {
        if obj.object as? NSTextField === patternField {
            state.setHandEditedPattern()
            refreshAll()
        }
    }
}

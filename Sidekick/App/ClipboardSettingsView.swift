import AppKit

@MainActor
final class ClipboardSettingsView: NSView {
    private let settings: AppSettings
    private let clearURLsAvailable: Bool
    private let imageOpeningApplicationPicker: ClipboardImageOpeningApplicationPickerView
    private let imageConversionSwitch = NSSwitch()
    private let automaticImageConversionSwitch = NSSwitch()
    private let imageOutputFormatPopup = NSPopUpButton()
    private let markdownSwitch = NSSwitch()
    private let clearURLsSwitch = NSSwitch()
    private let clipboardToastSwitch = NSSwitch()
    private let autoDeleteConvertedClipboardSwitch = NSSwitch()
    private let autoDeleteDelaySlider = NSSlider()
    private let autoDeleteDelayLabel = NSTextField(labelWithString: "")
    private let clipboardTokenCountsSwitch = NSSwitch()

    private let pauseSettingsView: ClipboardPauseSettingsView
    private let exclusionApplicationsView: ClipboardExcludedApplicationsView

    init(
        settings: AppSettings,
        imageOpeningApplicationPicker: ClipboardImageOpeningApplicationPickerView,
        clearURLsAvailable: Bool,
        onPauseClipboardToasts: @escaping (TimeInterval?) -> Void,
        onResumeClipboardToasts: @escaping () -> Void,
        clipboardToastStatus: @escaping () -> ClipboardToastState.Status?,
        onCleanMarkdownNow: @escaping () -> Void
    ) {
        self.settings = settings
        self.imageOpeningApplicationPicker = imageOpeningApplicationPicker
        self.clearURLsAvailable = clearURLsAvailable
        self.pauseSettingsView = ClipboardPauseSettingsView(
            settings: settings,
            onPauseClipboardToasts: onPauseClipboardToasts,
            onResumeClipboardToasts: onResumeClipboardToasts,
            clipboardToastStatus: clipboardToastStatus,
            onCleanMarkdownNow: onCleanMarkdownNow
        )
        self.exclusionApplicationsView = ClipboardExcludedApplicationsView(settings: settings)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        buildView()
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func refresh() {
        imageConversionSwitch.state = settings.imageConversionEnabled ? .on : .off
        automaticImageConversionSwitch.state = settings.automaticImageConversionEnabled ? .on : .off
        autoDeleteConvertedClipboardSwitch.state =
            settings.clipboardImageConversionAutoDeleteEnabled ? .on : .off
        autoDeleteDelaySlider.integerValue = settings.clipboardImageConversionAutoDeleteMinutes
        refreshAutoDeleteDelayControls()
        markdownSwitch.state = settings.markdownClipboardCleanerEnabled ? .on : .off
        clearURLsSwitch.state = clearURLsAvailable && settings.clearURLsClipboardEnabled ? .on : .off
        clearURLsSwitch.isEnabled = clearURLsAvailable
        clipboardToastSwitch.state = settings.clipboardToastEnabled ? .on : .off
        clipboardTokenCountsSwitch.state = settings.clipboardTokenCountsEnabled ? .on : .off
        let selectedFormat = ClipboardImageFormat.availableForEncoding
            .firstIndex(of: settings.imageOutputFormat) ?? 0
        imageOutputFormatPopup.selectItem(at: selectedFormat)
        pauseSettingsView.refresh()
        exclusionApplicationsView.refresh()
        imageOpeningApplicationPicker.refresh()
    }




    @objc private func toggleImageConversion() {
        settings.imageConversionEnabled = imageConversionSwitch.state == .on
    }

    @objc private func toggleAutomaticImageConversion() {
        settings.automaticImageConversionEnabled = automaticImageConversionSwitch.state == .on
    }

    @objc private func toggleAutoDeleteConvertedClipboard() {
        settings.clipboardImageConversionAutoDeleteEnabled =
            autoDeleteConvertedClipboardSwitch.state == .on
        refreshAutoDeleteDelayControls()
    }

    @objc private func selectAutoDeleteDelay() {
        settings.clipboardImageConversionAutoDeleteMinutes = autoDeleteDelaySlider.integerValue
        refreshAutoDeleteDelayControls()
    }

    @objc private func selectImageOutputFormat() {
        guard let rawValue = imageOutputFormatPopup.selectedItem?.representedObject as? String,
              let format = ClipboardImageFormat(rawValue: rawValue) else {
            return
        }
        settings.imageOutputFormat = format
    }

    @objc private func toggleMarkdown() {
        settings.markdownClipboardCleanerEnabled = markdownSwitch.state == .on
    }

    @objc private func toggleClearURLs() {
        settings.clearURLsClipboardEnabled = clearURLsSwitch.state == .on
    }

    @objc private func toggleClipboardToast() {
        settings.clipboardToastEnabled = clipboardToastSwitch.state == .on
    }

    @objc private func toggleClipboardTokenCounts() {
        settings.clipboardTokenCountsEnabled = clipboardTokenCountsSwitch.state == .on
    }

    private func buildView() {
        let title = NSTextField(labelWithString: "Clipboard")
        title.font = .systemFont(ofSize: 26, weight: .bold)
        title.alignment = .left

        let detail = NSTextField(wrappingLabelWithString: "Choose how Sidekick handles copied content.")
        detail.textColor = .secondaryLabelColor
        detail.alignment = .left

        let sectionTitle = NSTextField(labelWithString: "Clipboard tools")
        sectionTitle.font = .systemFont(ofSize: 17, weight: .semibold)
        sectionTitle.alignment = .left
        configureSwitches()

        let stack = NSStackView(
            views: [
                title,
                detail,
                imageOpeningApplicationPicker,
                makeSeparator(),
                sectionTitle,
                makeImageOutputFormatRow(),
                makeSeparator()
            ] + makeToolRows() + [
                makeSeparator(),
                makeClipboardNotificationSettings(),
                makeSeparator(),
                pauseSettingsView,
                makeSeparator(),
                exclusionApplicationsView
            ]
        )
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        configureSettingsPageStack(stack)
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    private func configureSwitches() {
        imageConversionSwitch.target = self
        imageConversionSwitch.action = #selector(toggleImageConversion)
        imageConversionSwitch.setAccessibilityLabel("Convert clipboard images")
        automaticImageConversionSwitch.target = self
        automaticImageConversionSwitch.action = #selector(toggleAutomaticImageConversion)
        automaticImageConversionSwitch.setAccessibilityLabel("Automatically convert clipboard images")
        autoDeleteConvertedClipboardSwitch.target = self
        autoDeleteConvertedClipboardSwitch.action = #selector(toggleAutoDeleteConvertedClipboard)
        autoDeleteConvertedClipboardSwitch.setAccessibilityLabel("Automatically delete converted clipboard images")
        autoDeleteConvertedClipboardSwitch.identifier =
            NSUserInterfaceItemIdentifier("AutoDeleteConvertedClipboard")
        let minuteRange = AppSettings.clipboardImageConversionAutoDeleteMinuteRange
        autoDeleteDelaySlider.target = self
        autoDeleteDelaySlider.action = #selector(selectAutoDeleteDelay)
        autoDeleteDelaySlider.minValue = Double(minuteRange.lowerBound)
        autoDeleteDelaySlider.maxValue = Double(minuteRange.upperBound)
        autoDeleteDelaySlider.numberOfTickMarks = minuteRange.count
        autoDeleteDelaySlider.tickMarkPosition = .below
        autoDeleteDelaySlider.allowsTickMarkValuesOnly = true
        autoDeleteDelaySlider.isContinuous = false
        autoDeleteDelaySlider.setAccessibilityLabel("Converted clipboard image deletion delay in minutes")
        autoDeleteDelaySlider.identifier =
            NSUserInterfaceItemIdentifier("ClipboardConversionAutoDeleteMinutes")
        imageOutputFormatPopup.target = self
        imageOutputFormatPopup.action = #selector(selectImageOutputFormat)
        imageOutputFormatPopup.setAccessibilityLabel("Image output format")
        for format in ClipboardImageFormat.availableForEncoding {
            imageOutputFormatPopup.addItem(withTitle: format.displayName)
            imageOutputFormatPopup.lastItem?.representedObject = format.rawValue
        }
        markdownSwitch.target = self
        markdownSwitch.action = #selector(toggleMarkdown)
        markdownSwitch.setAccessibilityLabel("Clean clipboard Markdown")
        clearURLsSwitch.target = self
        clearURLsSwitch.action = #selector(toggleClearURLs)
        clearURLsSwitch.setAccessibilityLabel("Clean tracking parameters from clipboard URLs")
        clipboardToastSwitch.target = self
        clipboardToastSwitch.action = #selector(toggleClipboardToast)
        clipboardToastSwitch.setAccessibilityLabel("Clipboard notifications")
        clipboardTokenCountsSwitch.target = self
        clipboardTokenCountsSwitch.action = #selector(toggleClipboardTokenCounts)
        clipboardTokenCountsSwitch.setAccessibilityLabel("Exact clipboard token counts")
    }
    private func makeImageOutputFormatRow() -> NSView {
        let title = NSTextField(labelWithString: "Image output format")
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        let detail = NSTextField(
            wrappingLabelWithString: "Used for clipboard conversions and encoded screenshots."
        )
        detail.textColor = .secondaryLabelColor
        let labels = NSStackView(views: [title, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 4
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [labels, imageOutputFormatPopup])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 18
        return row
    }

    private func makeClipboardImageAutoDeleteSettings() -> NSView {
        let toggleRow = makeToggleRow(
            title: "Auto-delete converted clipboard images",
            detail: """
                Clear the clipboard and remove the temporary image after the selected delay,
                if the conversion is still current.
                """,
            toggle: autoDeleteConvertedClipboardSwitch
        )
        let minuteRange = AppSettings.clipboardImageConversionAutoDeleteMinuteRange
        let minimumLabel = NSTextField(labelWithString: "\(minuteRange.lowerBound) min")
        let maximumLabel = NSTextField(labelWithString: "\(minuteRange.upperBound) min")
        minimumLabel.textColor = .secondaryLabelColor
        maximumLabel.textColor = .secondaryLabelColor

        let sliderRow = NSStackView(views: [minimumLabel, autoDeleteDelaySlider, maximumLabel])
        sliderRow.orientation = .horizontal
        sliderRow.alignment = .centerY
        sliderRow.spacing = 8
        autoDeleteDelaySlider.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [toggleRow, autoDeleteDelayLabel, sliderRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        return stack
    }

    private func refreshAutoDeleteDelayControls() {
        let minutes = settings.clipboardImageConversionAutoDeleteMinutes
        autoDeleteDelaySlider.integerValue = minutes
        autoDeleteDelaySlider.isEnabled = settings.clipboardImageConversionAutoDeleteEnabled
        autoDeleteDelayLabel.stringValue = minutes == 1
            ? "Delete after 1 minute"
            : "Delete after \(minutes) minutes"
        autoDeleteDelayLabel.isEnabled = settings.clipboardImageConversionAutoDeleteEnabled
    }

    private func makeClipboardNotificationSettings() -> NSView {
        let title = NSTextField(labelWithString: "Clipboard notifications")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.alignment = .left

        let notificationRow = makeToggleRow(
            title: "Clipboard notifications",
            detail: "Show a toast when new clipboard content is detected.",
            toggle: clipboardToastSwitch
        )

        let tokenCountRow = makeToggleRow(
            title: "Exact token counts",
            detail: "Loads the token model when text is copied; uses more memory.",
            toggle: clipboardTokenCountsSwitch
        )

        let stack = NSStackView(views: [title, notificationRow, tokenCountRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 12
        return stack
    }

    private func makeToggleRow(title: String, detail: String, toggle: NSSwitch) -> NSView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        let detailLabel = NSTextField(wrappingLabelWithString: detail)
        detailLabel.textColor = .secondaryLabelColor

        let labels = NSStackView(views: [titleLabel, detailLabel])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.distribution = .fill
        labels.spacing = 4
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [labels, toggle])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 18
        return row
    }

    private func makeToolRows() -> [NSView] {
        [
            makeToolRow(
                title: "Convert clipboard images",
                detail: "Convert the current clipboard image to the selected output format.",
                shortcut: "⌘⌥⇧C",
                shortcutDescription: "Command–Option–Shift–C",
                toggle: imageConversionSwitch
            ),
            makeSeparator(),
            makeToolRow(
                title: "Automatically convert clipboard images",
                detail: "Convert new clipboard images to the selected output format and replace the clipboard.",
                shortcut: "Auto",
                shortcutDescription: "Runs when new image content appears on the clipboard.",
                toggle: automaticImageConversionSwitch
            ),
            makeSeparator(),
            makeClipboardImageAutoDeleteSettings(),
            makeSeparator(),
            makeToolRow(
                title: "Clean clipboard Markdown",
                detail: "Remove Markdown formatting while preserving readable text.",
                shortcut: "⌘⌥⇧M",
                shortcutDescription: "Command–Option–Shift–M",
                toggle: markdownSwitch
            ),
            makeSeparator(),
            makeToolRow(
                title: "Clean tracking parameters from URLs",
                detail: clearURLsAvailable
                    ? "Remove common tracking parameters from copied URLs."
                    : "ClearURLs support is unavailable in this build.",
                shortcut: "Auto",
                shortcutDescription: "Runs automatically when clipboard text changes.",
                toggle: clearURLsSwitch
            )
        ]
    }

    private func makeToolRow(
        title: String,
        detail: String,
        shortcut: String,
        shortcutDescription: String,
        toggle: NSSwitch
    ) -> NSView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.alignment = .left

        let detailLabel = NSTextField(wrappingLabelWithString: detail)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.alignment = .left

        let labels = NSStackView(views: [titleLabel, detailLabel])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.distribution = .fill
        labels.spacing = 4
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let shortcutLabel = NSTextField(labelWithString: shortcut)
        shortcutLabel.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        shortcutLabel.textColor = .secondaryLabelColor
        shortcutLabel.toolTip = shortcutDescription

        let controls = NSStackView(views: [shortcutLabel, toggle])
        controls.orientation = .horizontal
        controls.alignment = .centerY
        controls.distribution = .fill
        controls.spacing = 14
        controls.setContentHuggingPriority(.required, for: .horizontal)

        let row = NSStackView(views: [labels, controls])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 16
        return row
    }

    private func makeSeparator() -> NSBox {
        let separator = NSBox()
        separator.boxType = .separator
        separator.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return separator
    }
}

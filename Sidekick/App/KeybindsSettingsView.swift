import AppKit

@MainActor
final class KeybindsSettingsView: NSView {
    private let settings: AppSettings
    private let appLauncherShortcutRecorder: GlobalHotKeyRecorderView
    private let clipboardHistoryShortcutRecorder: GlobalHotKeyRecorderView
    private let screenshotShortcutRecorder: GlobalHotKeyRecorderView
    private let clipboardImageConversionShortcutRecorder: GlobalHotKeyRecorderView
    private let cleanMarkdownShortcutRecorder: GlobalHotKeyRecorderView
    private let onClipboardHistoryDirectPasteChange: (Bool) -> Void
    private let isClipboardHistoryPermissionGranted: () -> Bool
    private let onOpenClipboardHistoryPermissionSettings: () -> Void
    private let directPasteSwitch = NSSwitch()
    private let directPastePermissionLabel = NSTextField(wrappingLabelWithString: "")
    private let directPastePermissionButton = NSButton(title: "Open Accessibility Settings", target: nil, action: nil)

    init(
        settings: AppSettings,
        onAppLauncherShortcutChange: @escaping (GlobalHotKey.Shortcut) -> Bool,
        onAppLauncherShortcutRecordingChanged: @escaping (Bool) -> Void,
        onClipboardHistoryShortcutChange: @escaping (GlobalHotKey.Shortcut) -> Bool,
        onClipboardHistoryShortcutRecordingChanged: @escaping (Bool) -> Void,
        onScreenshotShortcutChange: @escaping (GlobalHotKey.Shortcut) -> Bool,
        onScreenshotShortcutRecordingChanged: @escaping (Bool) -> Void,
        onClipboardImageConversionShortcutChange: @escaping (GlobalHotKey.Shortcut) -> Bool,
        onClipboardImageConversionShortcutRecordingChanged: @escaping (Bool) -> Void,
        onCleanMarkdownShortcutChange: @escaping (GlobalHotKey.Shortcut) -> Bool,
        onCleanMarkdownShortcutRecordingChanged: @escaping (Bool) -> Void,
        onClipboardHistoryDirectPasteChange: @escaping (Bool) -> Void,
        isClipboardHistoryPermissionGranted: @escaping () -> Bool,
        onOpenClipboardHistoryPermissionSettings: @escaping () -> Void
    ) {
        self.settings = settings
        self.onClipboardHistoryDirectPasteChange = onClipboardHistoryDirectPasteChange
        self.isClipboardHistoryPermissionGranted = isClipboardHistoryPermissionGranted
        self.onOpenClipboardHistoryPermissionSettings = onOpenClipboardHistoryPermissionSettings
        appLauncherShortcutRecorder = GlobalHotKeyRecorderView(
            shortcut: settings.appLauncherShortcut,
            defaultShortcut: .appLauncher,
            accessibilityLabel: "App launcher shortcut",
            onShortcutChange: onAppLauncherShortcutChange,
            onRecordingChanged: onAppLauncherShortcutRecordingChanged
        )
        clipboardHistoryShortcutRecorder = GlobalHotKeyRecorderView(
            shortcut: settings.clipboardHistoryShortcut,
            defaultShortcut: .clipboardHistory,
            accessibilityLabel: "Clipboard history shortcut",
            onShortcutChange: onClipboardHistoryShortcutChange,
            onRecordingChanged: onClipboardHistoryShortcutRecordingChanged
        )
        screenshotShortcutRecorder = GlobalHotKeyRecorderView(
            shortcut: settings.screenshotSaveAndCopyShortcut,
            defaultShortcut: .screenshotSaveAndClipboard,
            accessibilityLabel: "Screenshot save-and-copy shortcut",
            onShortcutChange: onScreenshotShortcutChange,
            onRecordingChanged: onScreenshotShortcutRecordingChanged
        )
        clipboardImageConversionShortcutRecorder = GlobalHotKeyRecorderView(
            shortcut: settings.clipboardImageConversionShortcut,
            defaultShortcut: .clipboardImageConversion,
            accessibilityLabel: "Convert clipboard images shortcut",
            onShortcutChange: onClipboardImageConversionShortcutChange,
            onRecordingChanged: onClipboardImageConversionShortcutRecordingChanged
        )
        cleanMarkdownShortcutRecorder = GlobalHotKeyRecorderView(
            shortcut: settings.cleanMarkdownShortcut,
            defaultShortcut: .cleanMarkdown,
            accessibilityLabel: "Clean Markdown shortcut",
            onShortcutChange: onCleanMarkdownShortcutChange,
            onRecordingChanged: onCleanMarkdownShortcutRecordingChanged
        )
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
        appLauncherShortcutRecorder.refresh(shortcut: settings.appLauncherShortcut)
        clipboardHistoryShortcutRecorder.refresh(shortcut: settings.clipboardHistoryShortcut)
        screenshotShortcutRecorder.refresh(shortcut: settings.screenshotSaveAndCopyShortcut)
        clipboardImageConversionShortcutRecorder.refresh(shortcut: settings.clipboardImageConversionShortcut)
        cleanMarkdownShortcutRecorder.refresh(shortcut: settings.cleanMarkdownShortcut)
        directPasteSwitch.state = settings.clipboardHistoryDirectPasteEnabled ? .on : .off
        directPastePermissionLabel.stringValue = directPastePermissionDescription
        directPastePermissionButton.isHidden = !settings.clipboardHistoryDirectPasteEnabled
            || isClipboardHistoryPermissionGranted()
    }

    @objc private func toggleDirectPaste(_ sender: NSSwitch) {
        onClipboardHistoryDirectPasteChange(sender.state == .on)
        refresh()
    }

    @objc private func openDirectPastePermissionSettings() {
        onOpenClipboardHistoryPermissionSettings()
    }

    private func buildView() {
        let title = NSTextField(labelWithString: "Keybinds")
        title.font = .systemFont(ofSize: 26, weight: .bold)

        let detail = NSTextField(
            wrappingLabelWithString: "Keyboard shortcuts for Sidekick’s main actions."
        )
        detail.textColor = .secondaryLabelColor

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(title)
        stack.addArrangedSubview(detail)
        stack.setCustomSpacing(20, after: detail)
        stack.addArrangedSubview(makeShortcutRow(
            title: "App launcher shortcut",
            detail: "Press a new key combination to change it.",
            recorder: appLauncherShortcutRecorder
        ))
        stack.addArrangedSubview(makeClipboardHistorySettings())
        stack.addArrangedSubview(makeShortcutRow(
            title: "Screenshot save & copy shortcut",
            detail: "Save & Copy saves the capture to disk and copies it to the clipboard.",
            recorder: screenshotShortcutRecorder
        ))
        stack.addArrangedSubview(makeShortcutRow(
            title: "Convert clipboard images shortcut",
            detail: "Convert the current clipboard image to the selected output format.",
            recorder: clipboardImageConversionShortcutRecorder
        ))
        stack.addArrangedSubview(makeShortcutRow(
            title: "Clean Markdown shortcut",
            detail: "Remove Markdown formatting while preserving readable text.",
            recorder: cleanMarkdownShortcutRecorder
        ))

        configureSettingsPageStack(stack)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    private func makeShortcutRow(title: String, detail: String, recorder: GlobalHotKeyRecorderView) -> NSView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        let detailLabel = NSTextField(wrappingLabelWithString: detail)
        detailLabel.textColor = .secondaryLabelColor
        let labels = NSStackView(views: [titleLabel, detailLabel])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 4

        let row = NSStackView(views: [labels, recorder])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 18
        return row
    }

    private func makeClipboardHistorySettings() -> NSView {
        let title = NSTextField(labelWithString: "Clipboard history shortcut")
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        let detail = NSTextField(
            wrappingLabelWithString: "Default: ⌘⇧V. Choose another shortcut if it is already in use."
        )
        detail.textColor = .secondaryLabelColor
        let labels = NSStackView(views: [title, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 4

        let shortcutRow = NSStackView(views: [labels, clipboardHistoryShortcutRecorder])
        shortcutRow.orientation = .horizontal
        shortcutRow.alignment = .centerY
        shortcutRow.spacing = 18

        directPasteSwitch.setAccessibilityLabel("Direct paste")
        directPasteSwitch.target = self
        directPasteSwitch.action = #selector(toggleDirectPaste(_:))
        directPastePermissionLabel.textColor = .secondaryLabelColor
        directPastePermissionButton.target = self
        directPastePermissionButton.action = #selector(openDirectPastePermissionSettings)

        let permissionRow = NSStackView(views: [directPastePermissionLabel, directPastePermissionButton])
        permissionRow.orientation = .horizontal
        permissionRow.alignment = .centerY
        permissionRow.spacing = 12
        permissionRow.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let directPasteRow = NSStackView(views: [directPasteSwitch, permissionRow])
        directPasteRow.orientation = .horizontal
        directPasteRow.alignment = .centerY
        directPasteRow.spacing = 12
        directPasteRow.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [shortcutRow, directPasteRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        return stack
    }

    private var directPastePermissionDescription: String {
        guard settings.clipboardHistoryDirectPasteEnabled else {
            return "Direct paste is off. Selecting an item puts it on the clipboard."
        }
        return isClipboardHistoryPermissionGranted()
            ? "Direct paste permission is granted."
            : "Permission needed: allow Sidekick in System Settings > Privacy & Security > Accessibility."
    }
}

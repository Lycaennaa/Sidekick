import AppKit

@MainActor
final class ScreenshotSaveSettingsView: NSView, NSTextFieldDelegate {
    private let settings: AppSettings
    private let folderLabel = NSTextField(wrappingLabelWithString: "")
    private let templateField = NSTextField()
    private var isEditingFilenameTemplate = false

    init(settings: AppSettings) {
        self.settings = settings
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        buildView()
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func refresh() {
        folderLabel.stringValue = settings.screenshotSaveDirectoryURL.path
        folderLabel.toolTip = folderLabel.stringValue
        if !isEditingFilenameTemplate {
            templateField.stringValue = settings.screenshotFilenameTemplate
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard notification.object as? NSTextField === templateField else { return }
        isEditingFilenameTemplate = false
        settings.screenshotFilenameTemplate = templateField.stringValue
        refresh()
    }

    func controlTextDidChange(_ notification: Notification) {
        guard notification.object as? NSTextField === templateField else { return }
        // Commit only on end editing: writing per keystroke re-runs the
        // full settings fan-out (9 applySettings calls) for every character.
        isEditingFilenameTemplate = true
    }

    @objc private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = settings.screenshotSaveDirectoryURL
        panel.prompt = "Choose Folder"
        panel.message = "Choose where saved screenshots are written."
        panel.begin { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.settings.screenshotSaveDirectoryURL = url
            self.refresh()
        }
    }

    private func buildView() {
        let title = NSTextField(labelWithString: "Screenshot Saving")
        title.font = .systemFont(ofSize: 20, weight: .semibold)

        let description = NSTextField(
            wrappingLabelWithString: "C copies area; Shift-C details; F full screen. Save & Copy saves."
        )
        description.textColor = .secondaryLabelColor

        let folderTitle = NSTextField(labelWithString: "Save folder:")
        let chooseFolderButton = NSButton(title: "Choose…", target: self, action: #selector(chooseFolder))
        let folderRow = NSStackView(views: [folderTitle, folderLabel, chooseFolderButton])
        folderRow.orientation = .horizontal
        folderRow.alignment = .centerY
        folderRow.spacing = 8

        let templateTitle = NSTextField(labelWithString: "Filename template:")
        templateField.delegate = self
        templateField.placeholderString = ScreenshotFilenameTemplate.defaultTemplate
        let help = NSTextField(
            wrappingLabelWithString: """
                Tokens: {date}, {time}, {year}, {month}, {day}, {hour}, {minute}, \
                {second}, {windowTitle} (window captures), {random} (a random 7-character alphanumeric string). \
                Adds the selected output format.
                """
        )
        help.textColor = .secondaryLabelColor
        help.font = .systemFont(ofSize: 12)

        let stack = NSStackView(
            views: [title, description, folderRow, templateTitle, templateField, help]
        )
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            folderRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            description.widthAnchor.constraint(equalTo: stack.widthAnchor),
            folderLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
            templateField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            help.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }
}

import AppKit
import UniformTypeIdentifiers

/// Music / iTunes auto-launch blocking and replacement controls for the Music
/// settings page. The blocking switch stays disabled while the Automation
/// feature toggle is off, matching the feature-availability gate.
@MainActor
final class MusicAutoLaunchSettingsView: NSView {
    private let settings: AppSettings
    private let musicBlockingSwitch = NSSwitch()
    private let musicReplacementStatus = NSTextField(labelWithString: "")
    private let chooseReplacementButton = NSButton(title: "Choose Replacement App…", target: nil, action: nil)
    private let setReplacementWebsiteButton = NSButton(title: "Set Replacement Website URL…", target: nil, action: nil)
    private let clearReplacementButton = NSButton(title: "Clear Replacement", target: nil, action: nil)

    init(settings: AppSettings) {
        self.settings = settings
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let view = buildView()
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func refresh() {

        musicBlockingSwitch.state = settings.musicAutoLaunchBlockingEnabled ? .on : .off
        musicBlockingSwitch.isEnabled = settings.automationFeaturesEnabled
        if let replacementURL = settings.musicAutoLaunchReplacementURL {
            let name = replacementURL.isFileURL
            ? replacementURL.deletingPathExtension().lastPathComponent
            : replacementURL.host ?? replacementURL.absoluteString
            musicReplacementStatus.stringValue = "Replacement: \(name)"
            clearReplacementButton.isEnabled = true
        } else {
            musicReplacementStatus.stringValue = "Replacement: None"
            clearReplacementButton.isEnabled = false
        }
    }

    @objc private func musicBlockingChanged() {
        guard settings.automationFeaturesEnabled else { return }
        settings.musicAutoLaunchBlockingEnabled = musicBlockingSwitch.state == .on
    }

    @objc private func chooseReplacementApplication() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.prompt = "Choose"
        panel.message = "Choose an application to open when Music or iTunes launches."
        guard panel.runModal() == .OK,
        let applicationURL = panel.url,
        let replacementURL = AppSettings.validMusicAutoLaunchReplacementURL(applicationURL) else {
            return
        }
        settings.musicAutoLaunchReplacementURL = replacementURL
        refresh()
    }

    @objc private func setReplacementWebsite() {
        let alert = NSAlert()
        alert.messageText = "Set Music Replacement Website"
        alert.informativeText = "Enter an HTTP or HTTPS URL to open when Music or iTunes launches."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField()
        field.stringValue = settings.musicAutoLaunchReplacementURL?.absoluteString ?? ""
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        alert.accessoryView = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard let replacementURL = AppSettings.validMusicAutoLaunchReplacementURL(field.stringValue) else {
            showInvalidReplacementAlert()
            return
        }
        settings.musicAutoLaunchReplacementURL = replacementURL
        refresh()
    }

    @objc private func clearReplacement() {
        settings.musicAutoLaunchReplacementURL = nil
        refresh()
    }

    private func showInvalidReplacementAlert() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Invalid Music Replacement"
        alert.informativeText = "Choose an app other than Music or iTunes, or enter a valid HTTP or HTTPS URL."
        alert.runModal()
    }

    private func buildView() -> NSView {
        let title = NSTextField(labelWithString: "Prevent Music and iTunes from opening automatically")
        title.font = .systemFont(ofSize: 16, weight: .semibold)
        title.alignment = .left
        let detail = NSTextField(
        wrappingLabelWithString: "Sidekick intercepts media-key launches while running; other launches close after launch."
        )
        detail.textColor = .secondaryLabelColor
        detail.alignment = .left
        let labels = NSStackView(views: [title, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 4
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
        musicBlockingSwitch.target = self
        musicBlockingSwitch.action = #selector(musicBlockingChanged)
        musicBlockingSwitch.setAccessibilityLabel("Prevent Music and iTunes from opening automatically")
        musicReplacementStatus.textColor = .secondaryLabelColor
        chooseReplacementButton.target = self
        chooseReplacementButton.action = #selector(chooseReplacementApplication)
        setReplacementWebsiteButton.target = self
        setReplacementWebsiteButton.action = #selector(setReplacementWebsite)
        clearReplacementButton.target = self
        clearReplacementButton.action = #selector(clearReplacement)
        let topRow = NSStackView(views: [labels, musicBlockingSwitch])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 18
        let buttons = NSStackView(views: [chooseReplacementButton, setReplacementWebsiteButton, clearReplacementButton])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.spacing = 10
        let stack = NSStackView(views: [topRow, musicReplacementStatus, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        return stack
    }
}

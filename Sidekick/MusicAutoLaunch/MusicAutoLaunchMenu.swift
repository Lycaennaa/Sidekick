import AppKit
import UniformTypeIdentifiers

@MainActor
final class MusicAutoLaunchMenu: NSObject {
    private let settings: AppSettings
    private let replacementMenu = NSMenu()
    private let replacementStatusItem = NSMenuItem(title: "Replacement: None", action: nil, keyEquivalent: "")
    private let clearReplacementItem = NSMenuItem(title: "Clear Replacement", action: nil, keyEquivalent: "")

    let blockingItem = NSMenuItem(
        title: "Prevent Music and iTunes from opening automatically",
        action: nil,
        keyEquivalent: ""
    )
    let replacementItem = NSMenuItem(title: "Music Replacement…", action: nil, keyEquivalent: "")

    init(settings: AppSettings) {
        self.settings = settings
        super.init()
        configureMenu()
        refresh()
    }

    func refresh() {
        blockingItem.state = settings.musicAutoLaunchBlockingEnabled ? .on : .off
        blockingItem.isEnabled = settings.automationFeaturesEnabled
        if let replacementURL = settings.musicAutoLaunchReplacementURL {
            let name = replacementURL.isFileURL
                ? replacementURL.deletingPathExtension().lastPathComponent
                : replacementURL.host ?? replacementURL.absoluteString
            replacementStatusItem.title = "Replacement: \(name)"
            clearReplacementItem.isEnabled = true
        } else {
            replacementStatusItem.title = "Replacement: None"
            clearReplacementItem.isEnabled = false
        }
    }

    private func configureMenu() {
        blockingItem.action = #selector(toggleBlocking)
        blockingItem.target = self

        replacementMenu.autoenablesItems = false
        let explanationItem = NSMenuItem(
            title: "Sidekick intercepts media-key launches while running; other launches close after launch.",
            action: nil,
            keyEquivalent: ""
        )
        explanationItem.isEnabled = false
        replacementMenu.addItem(explanationItem)
        replacementMenu.addItem(.separator())
        replacementStatusItem.isEnabled = false
        replacementMenu.addItem(replacementStatusItem)
        replacementMenu.addItem(.separator())

        let chooseApplicationItem = NSMenuItem(
            title: "Choose Replacement App…",
            action: #selector(chooseReplacementApplication),
            keyEquivalent: ""
        )
        chooseApplicationItem.target = self
        replacementMenu.addItem(chooseApplicationItem)

        let setWebsiteItem = NSMenuItem(
            title: "Set Replacement Website URL…",
            action: #selector(setReplacementWebsite),
            keyEquivalent: ""
        )
        setWebsiteItem.target = self
        replacementMenu.addItem(setWebsiteItem)

        clearReplacementItem.action = #selector(clearReplacement)
        clearReplacementItem.target = self
        replacementMenu.addItem(clearReplacementItem)
        replacementItem.submenu = replacementMenu
    }

    @objc private func toggleBlocking() {
        guard settings.automationFeaturesEnabled else { return }
        settings.musicAutoLaunchBlockingEnabled.toggle()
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
    }

    @objc private func clearReplacement() {
        settings.musicAutoLaunchReplacementURL = nil
    }

    private func showInvalidReplacementAlert() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Invalid Music Replacement"
        alert.informativeText = "Choose an app other than Music or iTunes, or enter a valid HTTP or HTTPS URL."
        alert.runModal()
    }
}

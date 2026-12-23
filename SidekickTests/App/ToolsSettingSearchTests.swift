import Carbon.HIToolbox
import XCTest

@MainActor
final class ToolsSettingSearchTests: XCTestCase {
    func testMatchesByTitleDescriptionAndPageTitle() {
        let entries = [
            ToolsSettingSearchEntry(
                title: "Convert clipboard images",
                page: .clipboard,
                description: "Convert the current clipboard image to the selected output format."
            ),
            ToolsSettingSearchEntry(
                title: "Utility toast duration",
                page: .tunables,
                description: "Seconds; enter any positive value. Applies to clipboard and screenshot feedback."
            ),
            ToolsSettingSearchEntry(
                title: "App launcher shortcut",
                page: .keybinds,
                description: "Press a new key combination to change it."
            )
        ]

        XCTAssertEqual(
            ToolsSettingSearchEntry.matches("convert", in: entries).map(\.title),
            ["Convert clipboard images"]
        )
        XCTAssertEqual(
            ToolsSettingSearchEntry.matches("screenshot feedback", in: entries).map(\.title),
            ["Utility toast duration"]
        )
        XCTAssertEqual(
            ToolsSettingSearchEntry.matches("Keybinds", in: entries).map(\.title),
            ["App launcher shortcut"]
        )
        XCTAssertTrue(ToolsSettingSearchEntry.matches("", in: entries).isEmpty)
        XCTAssertTrue(ToolsSettingSearchEntry.matches("  ", in: entries).isEmpty)
        XCTAssertTrue(ToolsSettingSearchEntry.matches("no-such-setting", in: entries).isEmpty)
    }

    func testSearchIndexCoversEveryPage() {
        let coveredPages = Set(ToolsSettingSearchEntry.all.map(\.page))
        XCTAssertEqual(coveredPages, Set(ToolsSettingsPage.allCases))
    }

    func testSearchIndexTitlesAppearOnTheirPageViews() throws {
        let suiteName = "ToolsSettingSearchTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        let view = KeybindsSettingsView(
            settings: settings,
            onAppLauncherShortcutChange: { _ in true },
            onAppLauncherShortcutRecordingChanged: { _ in },
            onClipboardHistoryShortcutChange: { _ in true },
            onClipboardHistoryShortcutRecordingChanged: { _ in },
            onScreenshotShortcutChange: { _ in true },
            onScreenshotShortcutRecordingChanged: { _ in },
            onClipboardImageConversionShortcutChange: { _ in true },
            onClipboardImageConversionShortcutRecordingChanged: { _ in },
            onCleanMarkdownShortcutChange: { _ in true },
            onCleanMarkdownShortcutRecordingChanged: { _ in },
            onClipboardHistoryDirectPasteChange: { _ in },
            isClipboardHistoryPermissionGranted: { true },
            onOpenClipboardHistoryPermissionSettings: {}
        )
        for entry in ToolsSettingSearchEntry.all.filter({ $0.page == .keybinds }) {
            XCTAssertTrue(
                containsText(entry.title, in: view),
                "Search entry '\(entry.title)' is not shown on the Keybinds page"
            )
        }
    }

    private func containsText(_ text: String, in root: NSView) -> Bool {
        if let label = root as? NSTextField, label.stringValue == text { return true }
        if let button = root as? NSButton, button.title == text { return true }
        if let switchView = root as? NSSwitch, switchView.accessibilityLabel() == text { return true }
        return root.subviews.contains { containsText(text, in: $0) }
    }

    func testNewlyConfigurableShortcutsDefaultAndPersist() throws {
        let suiteName = "ToolsSettingSearchTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.clipboardImageConversionShortcut, .clipboardImageConversion)
        XCTAssertEqual(settings.cleanMarkdownShortcut, .cleanMarkdown)

        let conversionShortcut = try XCTUnwrap(GlobalHotKey.Shortcut.recorded(
            keyCode: UInt32(kVK_ANSI_7),
            modifiers: UInt32(cmdKey | optionKey | shiftKey),
            keyName: "7"
        ))
        let markdownShortcut = try XCTUnwrap(GlobalHotKey.Shortcut.recorded(
            keyCode: UInt32(kVK_ANSI_9),
            modifiers: UInt32(cmdKey | controlKey | shiftKey),
            keyName: "9"
        ))
        settings.clipboardImageConversionShortcut = conversionShortcut
        settings.cleanMarkdownShortcut = markdownShortcut

        XCTAssertEqual(AppSettings(defaults: defaults).clipboardImageConversionShortcut, conversionShortcut)
        XCTAssertEqual(AppSettings(defaults: defaults).cleanMarkdownShortcut, markdownShortcut)
    }

    func testShortcutConflictsCoverAllFiveOwners() throws {
        let suiteName = "ToolsSettingSearchTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        let chord = GlobalHotKey.Shortcut.clipboardHistory
        XCTAssertTrue(settings.shortcutConflictsWithSidekickShortcut(chord, excluding: .appLauncher))
        XCTAssertFalse(settings.shortcutConflictsWithSidekickShortcut(chord, excluding: .clipboardHistory))
        XCTAssertTrue(settings.shortcutConflictsWithSidekickShortcut(
            .clipboardImageConversion, excluding: .cleanMarkdown
        ))
        XCTAssertFalse(settings.shortcutConflictsWithSidekickShortcut(
            .clipboardImageConversion, excluding: .clipboardImageConversion
        ))
        XCTAssertTrue(settings.shortcutConflictsWithSidekickShortcut(
            .cleanMarkdown, excluding: .clipboardImageConversion
        ))
        XCTAssertFalse(settings.shortcutConflictsWithSidekickShortcut(
            .cleanMarkdown, excluding: .cleanMarkdown
        ))
        XCTAssertTrue(settings.shortcutConflictsWithSidekickShortcut(
            .screenshotSaveAndClipboard, excluding: .clipboardImageConversion
        ))
        XCTAssertFalse(settings.shortcutConflictsWithSidekickShortcut(
            .screenshotSaveAndClipboard, excluding: .screenshotSaveAndCopy
        ))
    }
}

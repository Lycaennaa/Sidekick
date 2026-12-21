import AppKit
import XCTest

@MainActor
final class ClipboardAutoDeleteSettingsViewTests: XCTestCase {
    func testDelaySliderAndSwitchPersistSettings() throws {
        let suiteName = "ClipboardAutoDeleteSettings.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        let view = ClipboardSettingsView(
            settings: settings,
            imageOpeningApplicationPicker: ClipboardImageOpeningApplicationPickerView(settings: settings),
            clearURLsAvailable: false,
            onPauseClipboardToasts: { _ in },
            onResumeClipboardToasts: {},
            clipboardToastStatus: { nil },
            onCleanMarkdownNow: {},
        )
        let slider = try XCTUnwrap(
            findControl(
                NSSlider.self,
                identifier: NSUserInterfaceItemIdentifier("ClipboardConversionAutoDeleteMinutes"),
                in: view
            )
        )
        XCTAssertEqual(slider.integerValue, 1)
        XCTAssertEqual(slider.minValue, 1)
        XCTAssertEqual(slider.maxValue, 60)
        slider.integerValue = 17
        guard let delayAction = slider.action else {
            return XCTFail("Clipboard conversion delay slider has no action")
        }
        XCTAssertTrue(NSApplication.shared.sendAction(delayAction, to: slider.target, from: slider))
        XCTAssertEqual(settings.clipboardImageConversionAutoDeleteMinutes, 17)
        XCTAssertNotNil(findTextField("Delete after 17 minutes", in: view))

        let autoDeleteSwitch = try XCTUnwrap(
            findControl(
                NSSwitch.self,
                identifier: NSUserInterfaceItemIdentifier("AutoDeleteConvertedClipboard"),
                in: view
            )
        )
        autoDeleteSwitch.state = .off
        guard let toggleAction = autoDeleteSwitch.action else {
            return XCTFail("Clipboard auto-delete switch has no action")
        }
        XCTAssertTrue(
            NSApplication.shared.sendAction(
                toggleAction,
                to: autoDeleteSwitch.target,
                from: autoDeleteSwitch
            )
        )
        XCTAssertFalse(settings.clipboardImageConversionAutoDeleteEnabled)
        XCTAssertFalse(slider.isEnabled)
        XCTAssertEqual(
            AppSettings(defaults: defaults).clipboardImageConversionAutoDeleteMinutes,
            17
        )
    }

    func testPausePopupRoutesIntervalAndResume() throws {
        let suiteName = "ClipboardPauseSettings.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        var pauses: [TimeInterval?] = []
        var resumeCount = 0
        var cleanCount = 0
        var isPaused = true
        let view = ClipboardSettingsView(
            settings: settings,
            imageOpeningApplicationPicker: ClipboardImageOpeningApplicationPickerView(settings: settings),
            clearURLsAvailable: false,
            onPauseClipboardToasts: { pauses.append($0) },
            onResumeClipboardToasts: {
                resumeCount += 1
                isPaused = false
            },
            clipboardToastStatus: { isPaused ? .paused : .active },
            onCleanMarkdownNow: { cleanCount += 1 }
        )
        let pausePopup = try XCTUnwrap(findPopup(withTitles: ["15 Minutes", "1 Hour", "Until Resumed"], in: view))
        pausePopup.selectItem(at: 2)
        guard let action = pausePopup.action else { return XCTFail("Pause popup has no action") }
        XCTAssertTrue(NSApplication.shared.sendAction(action, to: pausePopup.target, from: pausePopup))
        XCTAssertEqual(pauses.count, 1)
        XCTAssertNil(pauses[0])
        let resumeButton = try XCTUnwrap(findButton("Resume clipboard toasts", in: view))
        XCTAssertTrue(resumeButton.isEnabled)
        guard let resumeAction = resumeButton.action else { return XCTFail("Resume button has no action") }
        XCTAssertTrue(NSApplication.shared.sendAction(resumeAction, to: resumeButton.target, from: resumeButton))
        XCTAssertEqual(resumeCount, 1)
        XCTAssertFalse(resumeButton.isEnabled)
        let cleanButton = try XCTUnwrap(findButton("Clean Markdown Clipboard Now", in: view))
        guard let cleanAction = cleanButton.action else { return XCTFail("Clean button has no action") }
        XCTAssertTrue(NSApplication.shared.sendAction(cleanAction, to: cleanButton.target, from: cleanButton))
        XCTAssertEqual(cleanCount, 1)
    }

    func testPauseSectionIsCollapsedByDefaultAndExpandsOnDisclosure() throws {
        let suiteName = "ClipboardPauseCollapsedSettings.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        let view = ClipboardSettingsView(
            settings: settings,
            imageOpeningApplicationPicker: ClipboardImageOpeningApplicationPickerView(settings: settings),
            clearURLsAvailable: false,
            onPauseClipboardToasts: { _ in },
            onResumeClipboardToasts: {},
            clipboardToastStatus: { nil },
            onCleanMarkdownNow: {}
        )
        let disclosure = try XCTUnwrap(
            findDisclosureButton(in: view),
            "Pause section disclosure button is missing"
        )
        XCTAssertEqual(disclosure.title, "▸")
        let pausePopup = try XCTUnwrap(
            findPopup(withTitles: ["15 Minutes", "1 Hour", "Until Resumed"], in: view),
            "Pause popup is missing"
        )
        XCTAssertTrue(
            pausePopup.superview?.isHidden ?? true,
            "Pause controls must be hidden while collapsed"
        )
        XCTAssertTrue(
            findButton("Resume clipboard toasts", in: view)?.superview?.isHidden ?? true,
            "Resume button must be hidden while collapsed"
        )

        guard let disclosureAction = disclosure.action else {
            return XCTFail("Pause disclosure has no action")
        }
        XCTAssertTrue(
            NSApplication.shared.sendAction(disclosureAction, to: disclosure.target, from: disclosure)
        )
        XCTAssertEqual(disclosure.title, "▾")
        XCTAssertFalse(pausePopup.superview?.isHidden ?? true, "Pause controls must be visible after expanding")

        XCTAssertTrue(
            NSApplication.shared.sendAction(disclosureAction, to: disclosure.target, from: disclosure)
        )
        XCTAssertEqual(disclosure.title, "▸")
        XCTAssertTrue(
            pausePopup.superview?.isHidden ?? true,
            "Pause controls must be hidden after collapsing again"
        )
    }

    private func findDisclosureButton(in view: NSView) -> NSButton? {
        if let button = view as? NSButton,
           button.bezelStyle == .disclosure,
           button.accessibilityLabel() == "Toggle Pause clipboard toasts section" {
            return button
        }
        for subview in view.subviews {
            if let button = findDisclosureButton(in: subview) { return button }
        }
        return nil
    }

    func testExcludedApplicationSwitchPersistsExclusion() throws {
        let suiteName = "ClipboardExcludedApplicationsSettings.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        settings.excludedToastApplicationBundleIdentifiers = ["com.example.saved"]
        let view = ClipboardSettingsView(
            settings: settings,
            imageOpeningApplicationPicker: ClipboardImageOpeningApplicationPickerView(settings: settings),
            clearURLsAvailable: false,
            onPauseClipboardToasts: { _ in },
            onResumeClipboardToasts: {},
            clipboardToastStatus: { nil },
            onCleanMarkdownNow: {}
        )
        // The saved-but-not-running entry is listed, checked on, and toggling it off persists.
        let savedSwitch = try XCTUnwrap(findSwitch("com.example.saved", in: view))
        XCTAssertEqual(savedSwitch.state, .on)
        savedSwitch.state = .off
        guard let action = savedSwitch.action else {
            return XCTFail("Excluded application switch has no action")
        }
        XCTAssertTrue(NSApplication.shared.sendAction(action, to: savedSwitch.target, from: savedSwitch))
        XCTAssertFalse(AppSettings(defaults: defaults).excludedToastApplicationBundleIdentifiers.contains("com.example.saved"))
    }

    private func findSwitch(_ identifier: String, in view: NSView) -> NSSwitch? {
        if let switchView = view as? NSSwitch, switchView.identifier?.rawValue == identifier {
            return switchView
        }
        for subview in view.subviews {
            if let switchView = findSwitch(identifier, in: subview) { return switchView }
        }
        return nil
    }

    private func findPopup(withTitles titles: [String], in view: NSView) -> NSPopUpButton? {
        if let popup = view as? NSPopUpButton, popup.itemTitles == titles { return popup }
        for subview in view.subviews {
            if let popup = findPopup(withTitles: titles, in: subview) { return popup }
        }
        return nil
    }

    private func findButton(_ title: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == title { return button }
        for subview in view.subviews {
            if let button = findButton(title, in: subview) { return button }
        }
        return nil
    }

    private func findControl<Control: NSView>(
        _ type: Control.Type,
        identifier: NSUserInterfaceItemIdentifier,
        in view: NSView
    ) -> Control? {
        if let match = view as? Control, match.identifier == identifier { return match }
        for subview in view.subviews {
            if let match = findControl(type, identifier: identifier, in: subview) {
                return match
            }
        }
        return nil
    }

    private func findTextField(_ value: String, in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.stringValue == value { return field }
        for subview in view.subviews {
            if let field = findTextField(value, in: subview) { return field }
        }
        return nil
    }
}

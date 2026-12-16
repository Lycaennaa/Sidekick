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
            clearURLsAvailable: false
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

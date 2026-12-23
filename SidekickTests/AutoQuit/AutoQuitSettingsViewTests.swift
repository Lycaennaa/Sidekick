import XCTest

@MainActor
final class AutoQuitSettingsViewTests: XCTestCase {
    func testInitializationAndUnattachedRefreshDeferRunningAppQueries() {
        let suiteName = "AutoQuitSettingsViewTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let platform = AutoQuitPlatformStub(applications: [], inspections: [:])
        let controller = AutoQuitController(
            preferences: AutoQuitPreferences(defaults: defaults),
            platform: platform
        )

        let view = AutoQuitSettingsView(
            controller: controller,
            settings: AppSettings(defaults: defaults)
        )
        XCTAssertEqual(platform.runningApplicationsCallCount, 0)

        view.refresh()
        XCTAssertEqual(platform.runningApplicationsCallCount, 0)
    }

    func testMusicBlockingSwitchPersistsSettings() throws {
        let suiteName = "AutoQuitMusicBlockingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        let view = MusicSettingsView(settings: settings)
        let musicSwitch = try XCTUnwrap(findSwitch("Prevent Music and iTunes from opening automatically", in: view))
        musicSwitch.state = .on
        guard let action = musicSwitch.action else {
            return XCTFail("Music blocking switch has no action")
        }
        XCTAssertTrue(NSApplication.shared.sendAction(action, to: musicSwitch.target, from: musicSwitch))
        XCTAssertTrue(AppSettings(defaults: defaults).musicAutoLaunchBlockingEnabled)
        XCTAssertNotNil(findButton("Clear Replacement", in: view))
        XCTAssertNotNil(findTextField("Replacement: None", in: view))
    }

    func testAutoQuitPageDoesNotContainMusicControls() throws {
        let suiteName = "AutoQuitNoMusicTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let platform = AutoQuitPlatformStub(applications: [], inspections: [:])
        let controller = AutoQuitController(
            preferences: AutoQuitPreferences(defaults: defaults),
            platform: platform
        )
        let view = AutoQuitSettingsView(controller: controller, settings: AppSettings(defaults: defaults))
        XCTAssertNil(findSwitch("Prevent Music and iTunes from opening automatically", in: view))
        XCTAssertNil(findButton("Clear Replacement", in: view))
    }

    private func findSwitch(_ label: String, in view: NSView) -> NSSwitch? {
        if let switchView = view as? NSSwitch, switchView.accessibilityLabel() == label {
            return switchView
        }
        for subview in view.subviews {
            if let switchView = findSwitch(label, in: subview) { return switchView }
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

    private func findTextField(_ value: String, in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.stringValue == value { return field }
        for subview in view.subviews {
            if let field = findTextField(value, in: subview) { return field }
        }
        return nil
    }
}
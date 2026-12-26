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
        let musicSwitch = try XCTUnwrap(SettingsViewTestSupport.findSwitch(withAccessibilityLabel: "Prevent Music and iTunes from opening automatically", in: view))
        musicSwitch.state = .on
        guard let action = musicSwitch.action else {
            return XCTFail("Music blocking switch has no action")
        }
        XCTAssertTrue(NSApplication.shared.sendAction(action, to: musicSwitch.target, from: musicSwitch))
        XCTAssertTrue(AppSettings(defaults: defaults).musicAutoLaunchBlockingEnabled)
        XCTAssertNotNil(SettingsViewTestSupport.findButton("Clear Replacement", in: view))
        XCTAssertNotNil(SettingsViewTestSupport.findTextField("Replacement: None", in: view))
    }



}
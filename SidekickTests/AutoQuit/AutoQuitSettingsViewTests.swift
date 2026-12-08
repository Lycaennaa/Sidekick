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

        let view = AutoQuitSettingsView(controller: controller)
        XCTAssertEqual(platform.runningApplicationsCallCount, 0)

        view.refresh()
        XCTAssertEqual(platform.runningApplicationsCallCount, 0)
    }
}
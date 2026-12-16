import Foundation
import XCTest

@MainActor
final class AutoQuitPreferencesTests: XCTestCase {
    func testPreferencesStartWithInterviewDefaultsAndPersistPerAppExceptions() throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AutoQuitPreferences(defaults: defaults)

        XCTAssertFalse(preferences.isEnabled)
        XCTAssertEqual(preferences.idleTimeout, 2 * 60 * 60)
        XCTAssertEqual(preferences.forceQuitDelay, 5 * 60)
        XCTAssertFalse(preferences.lastWindowEnabled)
        XCTAssertEqual(preferences.restartPolicy, .resumeSavedTimestamps)

        preferences.setIdleQuitting(false, for: "org.example.Editor")
        preferences.setLastWindowQuitting(false, for: "org.example.Editor")
        XCTAssertFalse(preferences.idleQuittingEnabled(for: "org.example.Editor"))
        XCTAssertFalse(preferences.lastWindowQuittingEnabled(for: "org.example.Editor"))
        XCTAssertTrue(preferences.idleQuittingEnabled(for: "org.example.Other"))
    }

    func testActivityTimestampsAreBufferedAndPruned() throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AutoQuitPreferences(defaults: defaults)
        let retiredBundleIdentifier = "org.example.Retired"
        let runningBundleIdentifier = "org.example.Running"

        preferences.setActivityTimestamp(Date(), for: retiredBundleIdentifier)
        preferences.setActivityTimestamp(Date(), for: runningBundleIdentifier)
        XCTAssertNil(defaults.object(forKey: "autoQuitActivityTimestamps"))

        preferences.retainActivityTimestamps(for: [runningBundleIdentifier])
        preferences.persistActivityTimestampsIfDue(
            atUptime: ProcessInfo.processInfo.systemUptime + 31
        )

        let stored = try XCTUnwrap(defaults.dictionary(forKey: "autoQuitActivityTimestamps"))
        XCTAssertEqual(Set(stored.keys), [runningBundleIdentifier])
    }

    private func makeDefaults() throws -> (name: String, defaults: UserDefaults) {
        let name = "AutoQuitPreferencesTests.\(UUID().uuidString)"
        return (name, try XCTUnwrap(UserDefaults(suiteName: name)))
    }
}

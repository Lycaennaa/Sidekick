import AppKit
import XCTest

@MainActor
final class AutoQuitPresentationTests: XCTestCase {
    func testOptedOutSectionAndBothRulesToggleState() {
        func model(idle: Bool, lastWindow: Bool) -> AutoQuitApplicationRowModel {
            AutoQuitApplicationRowModel(
                processIdentifier: 1,
                bundleIdentifier: "org.example.App",
                name: "Example",
                icon: nil,
                idleQuittingEnabled: idle,
                lastWindowQuittingEnabled: lastWindow,
                idleToggleEnabled: true,
                lastWindowToggleEnabled: true,
                countdownText: "—",
                statusText: ""
            )
        }

        let optedOut = model(idle: false, lastWindow: false)
        XCTAssertTrue(optedOut.isFullyOptedOut)
        XCTAssertFalse(optedOut.bothRulesEnabled)

        let partiallyEnabled = model(idle: true, lastWindow: false)
        XCTAssertFalse(partiallyEnabled.isFullyOptedOut)
        XCTAssertFalse(partiallyEnabled.bothRulesEnabled)

        let bothEnabled = model(idle: true, lastWindow: true)
        XCTAssertFalse(bothEnabled.isFullyOptedOut)
        XCTAssertTrue(bothEnabled.bothRulesEnabled)
    }

    func testRowStatusReflectsEffectivePerAppRules() throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AutoQuitPreferences(defaults: defaults)
        preferences.isEnabled = true
        preferences.lastWindowEnabled = true
        let controller = AutoQuitController(preferences: preferences)
        controller.accessibilityPermissionGranted = true
        controller.inputMonitoringPermissionGranted = true

        XCTAssertEqual(
            controller.rowStatus(for: nil, idleEnabled: false, lastWindowEnabled: true),
            "Last-window rule"
        )
        XCTAssertEqual(
            controller.rowStatus(for: nil, idleEnabled: true, lastWindowEnabled: false),
            "Idle rule"
        )
        XCTAssertEqual(
            controller.rowStatus(for: nil, idleEnabled: true, lastWindowEnabled: true),
            "Idle and last-window rules"
        )
        XCTAssertEqual(
            controller.rowStatus(for: nil, idleEnabled: false, lastWindowEnabled: false),
            "Excluded"
        )
    }

    func testLastWindowPendingQuitCountdownDoesNotRequireIdleRule() throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AutoQuitPreferences(defaults: defaults)
        preferences.isEnabled = true
        let controller = AutoQuitController(preferences: preferences)
        let application = AutoQuitController.TrackedApplication(
            processIdentifier: 7,
            bundleIdentifier: "org.example.Windowless",
            name: "Windowless",
            icon: nil,
            lastActivity: Date(),
            lastActivityUptime: 0,
            pendingQuit: AutoQuitController.PendingQuit(
                reason: .lastWindow,
                notificationIdentifier: "pending-window-quit",
                countdown: .running(until: 75)
            )
        )

        XCTAssertEqual(
            controller.countdown(for: application, idleEnabled: false, nowUptime: 25),
            "Force quit in 00:50"
        )
        var pausedApplication = application
        pausedApplication.pendingQuit?.countdown = .paused(remaining: 50)
        XCTAssertEqual(
            controller.countdown(for: pausedApplication, idleEnabled: false, nowUptime: 25),
            "Force quit paused"
        )
    }

    private func makeDefaults() throws -> (name: String, defaults: UserDefaults) {
        let name = "AutoQuitPresentationTests.\(UUID().uuidString)"
        return (name, try XCTUnwrap(UserDefaults(suiteName: name)))
    }
}

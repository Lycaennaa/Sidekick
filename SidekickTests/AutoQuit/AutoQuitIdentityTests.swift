import AppKit
import XCTest

@MainActor
final class AutoQuitIdentityTests: XCTestCase {
    func testUnknownProcessIdentityDoesNotRestorePendingForceQuit() throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AutoQuitPreferences(defaults: defaults)
        let processIdentifier: pid_t = 7
        let bundleIdentifier = "org.example.Editor"
        let nowAwakeTime = ProcessInfo.processInfo.systemUptime
        preferences.setPendingQuitRecord(
            AutoQuitPreferences.PendingQuitRecord(
                processIdentifier: processIdentifier,
                bundleIdentifier: bundleIdentifier,
                launchDate: nil,
                reason: .idle,
                notificationIdentifier: "unknown-identity-notice",
                countdown: .running(untilAwakeTime: nowAwakeTime + 30),
                savedAtAwakeTime: nowAwakeTime
            )
        )
        let platform = AutoQuitPlatformStub(applications: [], inspections: [:])
        let controller = AutoQuitController(preferences: preferences, platform: platform)
        let identity = AutoQuitController.ProcessIdentity(bundleIdentifier: bundleIdentifier, launchDate: nil)

        XCTAssertEqual(controller.processIdentityMatch(identity, identity), .unknown)
        XCTAssertNil(controller.restorePendingQuit(
            for: processIdentifier,
            identity: identity,
            nowUptime: 10,
            nowAwakeTime: nowAwakeTime
        ))
        XCTAssertNil(preferences.pendingQuitRecord(for: processIdentifier))
        XCTAssertEqual(platform.removedNotices, ["unknown-identity-notice"])
    }

    func testUnknownTerminationRecordIsDiscardedByCurrentReconciliation() throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let application = try firstEligibleRunningApplication()
        let processIdentifier = application.processIdentifier
        let bundleIdentifier = try XCTUnwrap(application.bundleIdentifier)
        let preferences = AutoQuitPreferences(defaults: defaults)
        preferences.isEnabled = true
        let nowAwakeTime = ProcessInfo.processInfo.systemUptime
        preferences.setPendingQuitRecord(
            AutoQuitPreferences.PendingQuitRecord(
                processIdentifier: processIdentifier,
                bundleIdentifier: bundleIdentifier,
                launchDate: nil,
                reason: .idle,
                notificationIdentifier: "unknown-termination-notice",
                countdown: .running(untilAwakeTime: nowAwakeTime + 30),
                savedAtAwakeTime: nowAwakeTime
            )
        )
        let platform = AutoQuitPlatformStub(applications: [application], inspections: [:])
        let controller = AutoQuitController(preferences: preferences, platform: platform)
        controller.isStarted = true

        controller.applicationDidTerminate(Notification(
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            userInfo: [NSWorkspace.applicationUserInfoKey: application]
        ))

        XCTAssertNil(preferences.pendingQuitRecord(for: processIdentifier))
        XCTAssertEqual(controller.trackedApplications[processIdentifier]?.bundleIdentifier, bundleIdentifier)
        XCTAssertNil(controller.trackedApplications[processIdentifier]?.pendingQuit)
        XCTAssertEqual(platform.removedNotices, ["unknown-termination-notice"])
        controller.stop()
    }

    func testUnknownLaunchTransitionDiscardsTrackedPendingQuit() throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let application = try firstEligibleRunningApplication()
        let processIdentifier = application.processIdentifier
        let bundleIdentifier = try XCTUnwrap(application.bundleIdentifier)
        let preferences = AutoQuitPreferences(defaults: defaults)
        let platform = AutoQuitPlatformStub(applications: [application], inspections: [:])
        let controller = AutoQuitController(preferences: preferences, platform: platform)
        controller.trackedApplications[processIdentifier] = AutoQuitController.TrackedApplication(
            processIdentifier: processIdentifier,
            bundleIdentifier: bundleIdentifier,
            launchDate: nil,
            name: bundleIdentifier,
            icon: nil,
            lastActivity: Date(),
            lastActivityUptime: 0,
            pendingQuit: AutoQuitController.PendingQuit(
                reason: .idle,
                notificationIdentifier: "unknown-launch-notice",
                countdown: .running(until: 30)
            )
        )
        let identity = AutoQuitController.ProcessIdentity(bundleIdentifier: bundleIdentifier, launchDate: nil)

        XCTAssertEqual(controller.transitionTrackedApplication(to: application, identity: identity), .unknown)
        XCTAssertNil(controller.trackedApplications[processIdentifier])
        XCTAssertEqual(platform.removedNotices, ["unknown-launch-notice"])
    }

    private func firstEligibleRunningApplication() throws -> NSRunningApplication {
        guard let application = MacAutoQuitPlatform().runningApplications().first else {
            throw XCTSkip("No eligible regular app is running in this test host.")
        }
        return application
    }

    private func makeDefaults() throws -> (name: String, defaults: UserDefaults) {
        let name = "AutoQuitIdentityTests.\(UUID().uuidString)"
        return (name, try XCTUnwrap(UserDefaults(suiteName: name)))
    }
}
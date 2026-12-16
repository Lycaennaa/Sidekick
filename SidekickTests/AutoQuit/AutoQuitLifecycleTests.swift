import AppKit
import XCTest

@MainActor
final class AutoQuitLifecycleTests: XCTestCase {
    func testProcessLifecycleUsesBundleAndLaunchIdentity() throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let application = try firstEligibleRunningApplication()
        guard let launchDate = application.launchDate else {
            throw XCTSkip("The selected running application has no LaunchServices launch date.")
        }
        let processIdentifier = application.processIdentifier
        let bundleIdentifier = try XCTUnwrap(application.bundleIdentifier)
        let previousLaunchDate = launchDate.addingTimeInterval(-10)
        let preferences = AutoQuitPreferences(defaults: defaults)
        preferences.isEnabled = true
        let platform = AutoQuitPlatformStub(applications: [application], inspections: [:])
        let controller = AutoQuitController(preferences: preferences, platform: platform)

        controller.trackedApplications[processIdentifier] = AutoQuitController.TrackedApplication(
            processIdentifier: processIdentifier,
            bundleIdentifier: "org.example.PreviousProcess",
            launchDate: previousLaunchDate,
            name: "Previous Process",
            icon: nil,
            lastActivity: Date(),
            lastActivityUptime: 0,
            pendingQuit: AutoQuitController.PendingQuit(
                reason: .idle,
                notificationIdentifier: "previous-process-notice",
                countdown: .running(until: 30)
            )
        )
        controller.reconcile([application])

        XCTAssertEqual(platform.removedNotices, ["previous-process-notice"])
        XCTAssertEqual(controller.trackedApplications[processIdentifier]?.bundleIdentifier, bundleIdentifier)
        XCTAssertNil(controller.trackedApplications[processIdentifier]?.pendingQuit)

        controller.isStarted = true
        controller.trackedApplications[processIdentifier] = AutoQuitController.TrackedApplication(
            processIdentifier: processIdentifier,
            bundleIdentifier: bundleIdentifier,
            launchDate: previousLaunchDate,
            name: "Previous Instance",
            icon: nil,
            lastActivity: Date(),
            lastActivityUptime: 0,
            pendingQuit: AutoQuitController.PendingQuit(
                reason: .idle,
                notificationIdentifier: "replaced-launch-notice",
                countdown: .running(until: 30)
            )
        )
        controller.applicationDidLaunch(Notification(
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            userInfo: [NSWorkspace.applicationUserInfoKey: application]
        ))

        XCTAssertEqual(platform.removedNotices, ["previous-process-notice", "replaced-launch-notice"])
        XCTAssertEqual(controller.trackedApplications[processIdentifier]?.bundleIdentifier, bundleIdentifier)
        XCTAssertEqual(
            controller.trackedApplications[processIdentifier]?.launchDate,
            platform.processStartDate(for: processIdentifier) ?? launchDate
        )
        XCTAssertNil(controller.trackedApplications[processIdentifier]?.pendingQuit)

        var duplicateLaunchTracked = try XCTUnwrap(controller.trackedApplications[processIdentifier])
        duplicateLaunchTracked.pendingQuit = AutoQuitController.PendingQuit(
            reason: .idle,
            notificationIdentifier: "duplicate-launch-notice",
            countdown: .running(until: 30)
        )
        controller.trackedApplications[processIdentifier] = duplicateLaunchTracked
        controller.applicationDidLaunch(Notification(
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            userInfo: [NSWorkspace.applicationUserInfoKey: application]
        ))
        XCTAssertEqual(
            controller.trackedApplications[processIdentifier]?.pendingQuit?.notificationIdentifier,
            "duplicate-launch-notice"
        )
        XCTAssertEqual(platform.removedNotices.count, 2)

        let newerLaunchDate = launchDate.addingTimeInterval(10)
        platform.processStartDates[processIdentifier] = newerLaunchDate
        let newerNoticeIdentifier = "new-process-pending-notice"
        let nowAwakeTime = ProcessInfo.processInfo.systemUptime
        preferences.setPendingQuitRecord(.init(
            processIdentifier: processIdentifier, bundleIdentifier: bundleIdentifier, launchDate: newerLaunchDate,
            reason: .idle, notificationIdentifier: newerNoticeIdentifier,
            countdown: .running(untilAwakeTime: nowAwakeTime + 30), savedAtAwakeTime: nowAwakeTime
        ))
        controller.trackedApplications[processIdentifier] = .init(
            processIdentifier: processIdentifier,
            bundleIdentifier: bundleIdentifier,
            launchDate: newerLaunchDate,
            name: "Reused PID, same bundle",
            icon: nil,
            lastActivity: Date(),
            lastActivityUptime: 0,
            pendingQuit: .init(
                reason: .idle,
                notificationIdentifier: newerNoticeIdentifier,
                countdown: .running(until: 30)
            )
        )
        controller.applicationDidTerminate(Notification(
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            userInfo: [NSWorkspace.applicationUserInfoKey: application]
        ))

        XCTAssertEqual(controller.trackedApplications[processIdentifier]?.bundleIdentifier, bundleIdentifier)
        XCTAssertEqual(controller.trackedApplications[processIdentifier]?.launchDate, newerLaunchDate)
        XCTAssertEqual(
            controller.trackedApplications[processIdentifier]?.pendingQuit?.notificationIdentifier,
            newerNoticeIdentifier
        )
        XCTAssertNotNil(preferences.pendingQuitRecord(for: processIdentifier))
        XCTAssertFalse(platform.removedNotices.contains(newerNoticeIdentifier))

    }

    func testPendingQuitIsDiscardedWhenPIDAndBundleBelongToANewerLaunch() throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let application = try firstEligibleRunningApplication()
        guard let launchDate = application.launchDate else {
            throw XCTSkip("The selected running application has no LaunchServices launch date.")
        }
        let processIdentifier = application.processIdentifier
        let bundleIdentifier = try XCTUnwrap(application.bundleIdentifier)
        let preferences = AutoQuitPreferences(defaults: defaults)
        let now = ProcessInfo.processInfo.systemUptime
        preferences.setPendingQuitRecord(
            AutoQuitPreferences.PendingQuitRecord(
                processIdentifier: processIdentifier,
                bundleIdentifier: bundleIdentifier,
                launchDate: launchDate.addingTimeInterval(-1),
                reason: .idle,
                notificationIdentifier: "old-launch-notice",
                countdown: .running(untilAwakeTime: now + 30),
                savedAtAwakeTime: now
            )
        )
        let platform = AutoQuitPlatformStub(applications: [application], inspections: [:])
        let controller = AutoQuitController(preferences: preferences, platform: platform)

        controller.reconcile([application])

        XCTAssertNil(controller.trackedApplications[processIdentifier]?.pendingQuit)
        XCTAssertNil(preferences.pendingQuitRecord(for: processIdentifier))
        XCTAssertEqual(platform.removedNotices, ["old-launch-notice"])
    }

    func testIdleTimerResumesAcrossSidekickRestartByDefault() async throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AutoQuitPreferences(defaults: defaults)
        let runningApplication = try firstEligibleRunningApplication()
        let bundleIdentifier = try XCTUnwrap(runningApplication.bundleIdentifier)
        let processIdentifier = runningApplication.processIdentifier
        preferences.isEnabled = true
        XCTAssertEqual(preferences.restartPolicy, .resumeSavedTimestamps)
        preferences.idleTimeout = AutoQuitPreferences.minimumIdleTimeout
        preferences.forceQuitDelay = AutoQuitPreferences.minimumForceQuitDelay
        preferences.setActivityTimestamp(Date().addingTimeInterval(-901), for: bundleIdentifier)

        let platform = AutoQuitPlatformStub(
            applications: [runningApplication],
            inspections: [processIdentifier: completeInspection(hasVisibleWindow: true)]
        )
        let controller = AutoQuitController(preferences: preferences, platform: platform)
        defer { controller.stop() }
        let firstPoll = expectation(description: "Auto Quit completes its initial platform scan")
        firstPoll.assertForOverFulfill = false
        var changeCount = 0
        controller.onChange = {
            changeCount += 1
            firstPoll.fulfill()
        }
        controller.start()
        await fulfillment(of: [firstPoll], timeout: 2)
        changeCount = 0

        XCTAssertEqual(platform.quitRequests, [processIdentifier])
        XCTAssertNotNil(controller.trackedApplications[processIdentifier]?.pendingQuit)
        controller.stop()
        platform.quitRequests.removeAll()

        let restartedPreferences = AutoQuitPreferences(defaults: defaults)
        let restartedController = AutoQuitController(
            preferences: restartedPreferences,
            platform: platform
        )
        defer { restartedController.stop() }
        let restartPoll = expectation(description: "Restart restores the saved idle timer")
        restartedController.onChange = { restartPoll.fulfill() }
        restartedController.start()
        await fulfillment(of: [restartPoll], timeout: 2)
        XCTAssertTrue(platform.quitRequests.isEmpty)
        XCTAssertNotNil(restartedController.trackedApplications[processIdentifier]?.pendingQuit)

        let ruleChange = expectation(description: "Combined rule change publishes one update")
        restartedController.onChange = {
            changeCount += 1
            ruleChange.fulfill()
        }
        restartedController.setBothQuitting(false, for: bundleIdentifier)
        await fulfillment(of: [ruleChange], timeout: 2)

        XCTAssertNil(restartedController.trackedApplications[processIdentifier]?.pendingQuit)
        XCTAssertEqual(platform.removedNotices.count, 1)
        XCTAssertFalse(restartedPreferences.idleQuittingEnabled(for: bundleIdentifier))
        XCTAssertFalse(restartedPreferences.lastWindowQuittingEnabled(for: bundleIdentifier))
        XCTAssertEqual(changeCount, 1)
        controller.stop()
    }

    func testDisablingGlobalAutomationCancelsPendingForceQuitAcrossRestart() async throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AutoQuitPreferences(defaults: defaults)
        preferences.isEnabled = true
        let runningApplication = try firstEligibleRunningApplication()
        let bundleIdentifier = try XCTUnwrap(runningApplication.bundleIdentifier)
        let processIdentifier = runningApplication.processIdentifier
        let platform = AutoQuitPlatformStub(
            applications: [runningApplication],
            inspections: [processIdentifier: completeInspection(hasVisibleWindow: true)]
        )
        guard let launchDate = platform.processStartDate(for: processIdentifier)
                ?? runningApplication.launchDate else {
            throw XCTSkip("The selected running application has no process launch identity.")
        }
        let notificationIdentifier = "global-automation-disabled"
        preferences.setPendingQuitRecord(.init(
            processIdentifier: processIdentifier,
            bundleIdentifier: bundleIdentifier,
            launchDate: launchDate,
            reason: .idle,
            notificationIdentifier: notificationIdentifier,
            countdown: .running(untilAwakeTime: 1_010),
            savedAtAwakeTime: 1_000
        ))
        let clock = AutoQuitClockStub(activeTime: 100, awakeTimeSinceBoot: 1_000)
        let controller = AutoQuitController(preferences: preferences, platform: platform, clock: clock)
        defer { controller.stop() }
        let firstPoll = expectation(description: "Auto Quit restores the pending countdown")
        firstPoll.assertForOverFulfill = false
        controller.onChange = { firstPoll.fulfill() }
        controller.start()
        await fulfillment(of: [firstPoll], timeout: 2)
        XCTAssertNotNil(controller.trackedApplications[processIdentifier]?.pendingQuit)

        controller.stopAndCancelPendingQuits()

        XCTAssertFalse(controller.isStarted)
        XCTAssertNil(preferences.pendingQuitRecord(for: processIdentifier))
        XCTAssertEqual(platform.removedNotices, [notificationIdentifier])

        clock.activeTime = 120
        clock.awakeTimeSinceBoot = 1_020
        let restartedPreferences = AutoQuitPreferences(defaults: defaults)
        let restartedController = AutoQuitController(
            preferences: restartedPreferences,
            platform: platform,
            clock: clock
        )
        defer { restartedController.stop() }
        let restartPoll = expectation(description: "Re-enabled Auto Quit starts without the old countdown")
        restartPoll.assertForOverFulfill = false
        restartedController.onChange = { restartPoll.fulfill() }
        restartedController.start()
        await fulfillment(of: [restartPoll], timeout: 2)

        XCTAssertNil(restartedController.trackedApplications[processIdentifier]?.pendingQuit)
        XCTAssertTrue(platform.forceQuitRequests.isEmpty)
        XCTAssertFalse(platform.postedNotices.contains(notificationIdentifier))
    }

    func testPendingGraceContinuesAcrossSidekickRestart() async throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AutoQuitPreferences(defaults: defaults)
        preferences.isEnabled = true
        preferences.idleTimeout = AutoQuitPreferences.minimumIdleTimeout
        preferences.forceQuitDelay = AutoQuitPreferences.minimumForceQuitDelay
        let runningApplication = try firstEligibleRunningApplication()
        let processIdentifier = runningApplication.processIdentifier
        let platform = AutoQuitPlatformStub(
            applications: [runningApplication],
            inspections: [processIdentifier: completeInspection(hasVisibleWindow: true)]
        )
        let firstClock = AutoQuitClockStub(activeTime: 100, awakeTimeSinceBoot: 1_000)
        let firstController = AutoQuitController(
            preferences: preferences,
            platform: platform,
            clock: firstClock
        )
        firstController.isStarted = true
        await firstController.poll()
        var tracked = try XCTUnwrap(firstController.trackedApplications[processIdentifier])
        tracked.lastActivityUptime = firstClock.activeTime - preferences.idleTimeout - 1
        firstController.trackedApplications[processIdentifier] = tracked
        await firstController.poll()
        let pending = try XCTUnwrap(firstController.trackedApplications[processIdentifier]?.pendingQuit)
        guard case let .running(until: firstDueAt) = pending.countdown else {
            XCTFail("A new force-quit countdown should run")
            return
        }
        XCTAssertEqual(firstDueAt, 160, accuracy: 0.001)
        let notificationIdentifier = pending.notificationIdentifier

        firstClock.activeTime = 120
        firstClock.awakeTimeSinceBoot = 1_020
        firstController.stop()

        let restartedPreferences = AutoQuitPreferences(defaults: defaults)
        let restartedClock = AutoQuitClockStub(awakeTimeSinceBoot: 1_020)
        let restartedController = AutoQuitController(
            preferences: restartedPreferences,
            platform: platform,
            clock: restartedClock
        )
        restartedController.isStarted = true
        defer {
            firstController.stop()
            restartedController.stop()
        }
        await restartedController.poll()

        let restoredPending = try XCTUnwrap(
            restartedController.trackedApplications[processIdentifier]?.pendingQuit
        )
        guard case let .running(until: restoredDueAt) = restoredPending.countdown else {
            XCTFail("The saved force-quit countdown should resume")
            return
        }
        XCTAssertEqual(restoredDueAt, 40, accuracy: 0.001)
        XCTAssertEqual(restoredPending.notificationIdentifier, notificationIdentifier)
        XCTAssertEqual(platform.quitRequests, [processIdentifier])
        XCTAssertEqual(platform.postedNotices, [notificationIdentifier])
        XCTAssertTrue(platform.removedNotices.isEmpty)

        restartedClock.activeTime = 41
        restartedClock.awakeTimeSinceBoot = 1_061
        await restartedController.poll()
        XCTAssertEqual(platform.forceQuitRequests, [processIdentifier])
        XCTAssertNil(restartedController.trackedApplications[processIdentifier]?.pendingQuit)
        XCTAssertTrue(restartedPreferences.allPendingQuitRecords().isEmpty)
        XCTAssertEqual(platform.removedNotices, [notificationIdentifier])
    }

    func testRejectedForceQuitRequestKeepsPendingStateForRetry() async throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AutoQuitPreferences(defaults: defaults)
        preferences.isEnabled = true
        preferences.idleTimeout = AutoQuitPreferences.minimumIdleTimeout
        preferences.forceQuitDelay = AutoQuitPreferences.minimumForceQuitDelay
        let runningApplication = try firstEligibleRunningApplication()
        let processIdentifier = runningApplication.processIdentifier
        let platform = AutoQuitPlatformStub(
            applications: [runningApplication],
            inspections: [processIdentifier: completeInspection(hasVisibleWindow: true)]
        )
        let clock = AutoQuitClockStub(activeTime: 100, awakeTimeSinceBoot: 1_000)
        let controller = AutoQuitController(preferences: preferences, platform: platform, clock: clock)
        controller.isStarted = true
        defer { controller.stop() }

        await controller.poll()
        var tracked = try XCTUnwrap(controller.trackedApplications[processIdentifier])
        tracked.lastActivityUptime = clock.activeTime - preferences.idleTimeout - 1
        controller.trackedApplications[processIdentifier] = tracked
        await controller.poll()
        let notificationIdentifier = try XCTUnwrap(
            controller.trackedApplications[processIdentifier]?.pendingQuit?.notificationIdentifier
        )
        platform.forceQuitResults = [false, true]
        clock.activeTime = 161
        clock.awakeTimeSinceBoot = 1_061

        await controller.poll()
        XCTAssertEqual(platform.forceQuitRequests, [processIdentifier])
        XCTAssertNotNil(controller.trackedApplications[processIdentifier]?.pendingQuit)
        XCTAssertFalse(controller.trackedApplications[processIdentifier]?.idleForceSuppressed ?? true)
        XCTAssertNotNil(preferences.pendingQuitRecord(for: processIdentifier))
        XCTAssertTrue(platform.removedNotices.isEmpty)

        await controller.poll()
        XCTAssertEqual(platform.forceQuitRequests, [processIdentifier, processIdentifier])
        XCTAssertNil(controller.trackedApplications[processIdentifier]?.pendingQuit)
        XCTAssertNil(preferences.pendingQuitRecord(for: processIdentifier))
        XCTAssertEqual(platform.removedNotices, [notificationIdentifier])
    }

    func testSleepWakePreservesSavedActivityAndForceQuitGrace() throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AutoQuitPreferences(defaults: defaults)
        let bundleIdentifier = "org.example.Editor"
        let activity = Date(timeIntervalSince1970: 1_700_000_000)
        preferences.setActivityTimestamp(activity, for: bundleIdentifier)
        preferences.persistActivityTimestamps()
        let clock = AutoQuitClockStub(activeTime: 100, continuousTime: 1_000)
        let platform = AutoQuitPlatformStub(applications: [], inspections: [:])
        let controller = AutoQuitController(preferences: preferences, platform: platform, clock: clock)
        controller.trackedApplications[7] = AutoQuitController.TrackedApplication(
            processIdentifier: 7,
            bundleIdentifier: bundleIdentifier,
            name: "Editor",
            icon: nil,
            lastActivity: activity,
            lastActivityUptime: 40,
            pendingQuit: AutoQuitController.PendingQuit(
                reason: .idle,
                notificationIdentifier: "sleeping-quit",
                countdown: .running(until: 150)
            )
        )

        controller.systemWillSleep()
        let sleepingCountdown = try XCTUnwrap(controller.trackedApplications[7]?.pendingQuit?.countdown)
        guard case let .paused(remaining: remaining) = sleepingCountdown else {
            XCTFail("Sleep pauses the force-quit countdown")
            return
        }
        XCTAssertEqual(remaining, 50)

        clock.continuousTime += 3_600
        controller.systemDidWake()
        XCTAssertEqual(clock.activeTime, 100)
        XCTAssertEqual(clock.continuousTime, 4_600)
        let expectedActivity = activity.addingTimeInterval(3_600)
        XCTAssertEqual(preferences.activityTimestamp(for: bundleIdentifier), expectedActivity)
        let awakeApplication = try XCTUnwrap(controller.trackedApplications[7])
        XCTAssertEqual(awakeApplication.lastActivity, expectedActivity)
        XCTAssertEqual(awakeApplication.lastActivityUptime, 40)
        guard case let .running(until: dueAt) = try XCTUnwrap(awakeApplication.pendingQuit?.countdown) else {
            XCTFail("Wake resumes the same grace time on the active clock")
            return
        }
        XCTAssertEqual(dueAt, 150)
    }


    private func firstEligibleRunningApplication() throws -> NSRunningApplication {
        guard let application = MacAutoQuitPlatform().runningApplications().first else {
            throw XCTSkip("No eligible regular app is running in this test host.")
        }
        return application
    }

    private func makeDefaults() throws -> (name: String, defaults: UserDefaults) {
        let name = "AutoQuitLifecycleTests.\(UUID().uuidString)"
        return (name, try XCTUnwrap(UserDefaults(suiteName: name)))
    }
}

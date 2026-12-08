import AppKit
import XCTest

@MainActor
final class AutoQuitControllerTests: XCTestCase {

    func testTurningOffBothRulesCancelsPendingForceQuitWithOneChange() async throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AutoQuitPreferences(defaults: defaults)
        let runningApplication = try firstEligibleRunningApplication()
        let bundleIdentifier = try XCTUnwrap(runningApplication.bundleIdentifier)
        let processIdentifier = runningApplication.processIdentifier
        preferences.isEnabled = true
        preferences.restartPolicy = .resumeSavedTimestamps
        preferences.idleTimeout = AutoQuitPreferences.minimumIdleTimeout
        preferences.forceQuitDelay = AutoQuitPreferences.minimumForceQuitDelay
        preferences.setActivityTimestamp(Date().addingTimeInterval(-901), for: bundleIdentifier)

        let platform = AutoQuitPlatformStub(
            applications: [runningApplication],
            inspections: [processIdentifier: completeInspection(hasVisibleWindow: true)]
        )
        let controller = AutoQuitController(preferences: preferences, platform: platform)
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

        let ruleChange = expectation(description: "Combined rule change publishes one update")
        controller.onChange = {
            changeCount += 1
            ruleChange.fulfill()
        }
        controller.setBothQuitting(false, for: bundleIdentifier)
        await fulfillment(of: [ruleChange], timeout: 2)

        XCTAssertNil(controller.trackedApplications[processIdentifier]?.pendingQuit)
        XCTAssertEqual(platform.removedNotices.count, 1)
        XCTAssertFalse(preferences.idleQuittingEnabled(for: bundleIdentifier))
        XCTAssertFalse(preferences.lastWindowQuittingEnabled(for: bundleIdentifier))
        XCTAssertEqual(changeCount, 1)
        controller.stop()
    }

    func testCombinedRuleChangeQueuesPollAfterInFlightInspection() async throws {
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
        let controller = AutoQuitController(preferences: preferences, platform: platform)
        let initialScan = expectation(description: "Initial scan completes")
        controller.onChange = { initialScan.fulfill() }
        controller.start()
        await fulfillment(of: [initialScan], timeout: 2)

        let inspectionStarted = expectation(description: "Inspection is suspended")
        platform.suspendNextInspection { inspectionStarted.fulfill() }
        let inFlightPoll = Task { await controller.poll() }
        await fulfillment(of: [inspectionStarted], timeout: 2)

        var changeCount = 0
        let combinedChange = expectation(description: "Queued poll publishes the combined change")
        controller.onChange = {
            changeCount += 1
            combinedChange.fulfill()
        }
        controller.setBothQuitting(false, for: bundleIdentifier)
        platform.resumeSuspendedInspection()

        await fulfillment(of: [combinedChange], timeout: 2)
        await inFlightPoll.value
        XCTAssertEqual(changeCount, 1)
        XCTAssertFalse(preferences.idleQuittingEnabled(for: bundleIdentifier))
        XCTAssertFalse(preferences.lastWindowQuittingEnabled(for: bundleIdentifier))
        controller.stop()
    }

    func testDisabledAutoQuitDoesNotPollOrInstallMonitor() throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let platform = AutoQuitPlatformStub(applications: [], inspections: [:])
        let controller = AutoQuitController(
            preferences: AutoQuitPreferences(defaults: defaults),
            platform: platform
        )

        controller.start()
        defer { controller.stop() }

        XCTAssertTrue(controller.trackedApplications.isEmpty)
        XCTAssertNil(controller.pollTimer)
        XCTAssertEqual(platform.runningApplicationsCallCount, 0)
        XCTAssertEqual(platform.interactionMonitorInstallCount, 0)
    }

    func testNewWindowlessAppWaitsForVisibleWindowThenItsClosure() async throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AutoQuitPreferences(defaults: defaults)
        preferences.isEnabled = true
        preferences.lastWindowEnabled = true

        let platform = AutoQuitPlatformStub(applications: [], inspections: [:])
        let controller = AutoQuitController(preferences: preferences, platform: platform)
        let firstPoll = expectation(description: "Auto Quit observes the initial process list")
        firstPoll.assertForOverFulfill = false
        controller.onChange = { firstPoll.fulfill() }
        controller.start()
        await fulfillment(of: [firstPoll], timeout: 2)

        let application = try firstEligibleRunningApplication()
        let pid = application.processIdentifier
        platform.applications = [application]
        controller.applicationDidLaunch(Notification(
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            userInfo: [NSWorkspace.applicationUserInfoKey: application]
        ))

        platform.inspections[pid] = completeInspection(hasVisibleWindow: false)
        await controller.poll()
        XCTAssertTrue(platform.quitRequests.isEmpty)

        platform.inspections[pid] = completeInspection(hasVisibleWindow: true)
        await controller.poll()
        XCTAssertTrue(platform.quitRequests.isEmpty)

        platform.inspections[pid] = completeInspection(hasVisibleWindow: false)
        await controller.poll()
        XCTAssertEqual(platform.quitRequests, [pid])
        controller.stop()
    }


    func testLaunchAtLoginStateReadsRegisteredServiceInsteadOfPersistedMirror() throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AutoQuitPreferences(defaults: defaults)
        defaults.set(true, forKey: "autoQuitLaunchAtLogin")
        let platform = AutoQuitPlatformStub(applications: [], inspections: [:])
        let controller = AutoQuitController(preferences: preferences, platform: platform)

        XCTAssertFalse(controller.launchAtLoginEnabled)
        platform.loginItemIsRegistered = true
        XCTAssertTrue(controller.launchAtLoginEnabled)
    }

    func testIdleQuitUsesMonotonicActivityTimeInsteadOfPersistedDate() async throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AutoQuitPreferences(defaults: defaults)
        preferences.isEnabled = true
        preferences.idleTimeout = AutoQuitPreferences.minimumIdleTimeout
        let runningApplication = try firstEligibleRunningApplication()
        let pid = runningApplication.processIdentifier
        let platform = AutoQuitPlatformStub(applications: [runningApplication], inspections: [pid: completeInspection(hasVisibleWindow: true)])
        let clock = AutoQuitClockStub(activeTime: 5_000)
        let controller = AutoQuitController(preferences: preferences, platform: platform, clock: clock)
        controller.isStarted = true
        defer { controller.stop() }

        await controller.poll()
        var tracked = try XCTUnwrap(controller.trackedApplications[pid])
        tracked.lastActivity = Date().addingTimeInterval(-1_000_000)
        controller.trackedApplications[pid] = tracked
        await controller.poll()
        XCTAssertTrue(platform.quitRequests.isEmpty)

        clock.activeTime += preferences.idleTimeout + 1
        await controller.poll()
        XCTAssertEqual(platform.quitRequests, [pid])
        XCTAssertEqual(controller.trackedApplications[pid]?.pendingQuit?.reason, .idle)
    }

    func testIncompleteAccessibilityInspectionPausesPendingForceQuit() async throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AutoQuitPreferences(defaults: defaults)
        preferences.isEnabled = true
        preferences.idleTimeout = AutoQuitPreferences.minimumIdleTimeout
        preferences.forceQuitDelay = AutoQuitPreferences.minimumForceQuitDelay
        let runningApplication = try firstEligibleRunningApplication()
        let pid = runningApplication.processIdentifier
        let platform = AutoQuitPlatformStub(applications: [runningApplication], inspections: [pid: completeInspection(hasVisibleWindow: true)])
        let clock = AutoQuitClockStub()
        let controller = AutoQuitController(preferences: preferences, platform: platform, clock: clock)
        controller.isStarted = true
        defer { controller.stop() }

        await controller.poll()
        var tracked = try XCTUnwrap(controller.trackedApplications[pid])
        tracked.lastActivityUptime = clock.activeTime - preferences.idleTimeout - 1
        controller.trackedApplications[pid] = tracked
        await controller.poll()
        let countdown = try XCTUnwrap(controller.trackedApplications[pid]?.pendingQuit?.countdown)
        guard case let .running(until: dueAt) = countdown else {
            XCTFail("A new quit request starts with a running grace countdown")
            return
        }
        clock.activeTime = dueAt + 1
        platform.inspections.removeValue(forKey: pid)
        await controller.poll()

        let pending = try XCTUnwrap(controller.trackedApplications[pid]?.pendingQuit)
        XCTAssertTrue(controller.trackedApplications[pid]?.inspectionUnavailable == true)
        guard case let .paused(remaining: remaining) = pending.countdown else {
            XCTFail("Incomplete Accessibility inspection pauses the grace countdown")
            return
        }
        XCTAssertEqual(remaining, 0)
        XCTAssertTrue(platform.forceQuitRequests.isEmpty)
    }

    func testInputMonitoringRevocationDuringInspectionPreventsQuitRequest() async throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AutoQuitPreferences(defaults: defaults)
        preferences.isEnabled = true
        preferences.idleTimeout = AutoQuitPreferences.minimumIdleTimeout
        let runningApplication = try firstEligibleRunningApplication()
        let pid = runningApplication.processIdentifier
        let platform = AutoQuitPlatformStub(applications: [runningApplication], inspections: [pid: completeInspection(hasVisibleWindow: true)])
        let clock = AutoQuitClockStub()
        let controller = AutoQuitController(preferences: preferences, platform: platform, clock: clock)
        controller.isStarted = true
        defer { controller.stop() }

        await controller.poll()
        var tracked = try XCTUnwrap(controller.trackedApplications[pid])
        tracked.lastActivityUptime = clock.activeTime - preferences.idleTimeout - 1
        controller.trackedApplications[pid] = tracked
        let inspectionStarted = expectation(description: "Accessibility inspection is suspended")
        platform.suspendNextInspection { inspectionStarted.fulfill() }
        var followupChanges = 0
        let followupPoll = expectation(description: "Permission change schedules a follow-up scan")
        controller.onChange = {
            followupChanges += 1
            if followupChanges == 2 { followupPoll.fulfill() }
        }

        let inFlightPoll = Task { await controller.poll() }
        await fulfillment(of: [inspectionStarted], timeout: 2)
        platform.inputMonitoringIsTrusted = false
        platform.resumeSuspendedInspection()
        await inFlightPoll.value
        await fulfillment(of: [followupPoll], timeout: 2)

        XCTAssertFalse(controller.inputMonitoringPermissionGranted)
        XCTAssertTrue(platform.quitRequests.isEmpty)
    }

    func testEnablingLastWindowRuleWaitsForNeverVisibleAppThenQuitsAfterClosure() async throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AutoQuitPreferences(defaults: defaults)
        preferences.isEnabled = true
        let runningApplication = try firstEligibleRunningApplication()
        let bundleIdentifier = try XCTUnwrap(runningApplication.bundleIdentifier)
        let pid = runningApplication.processIdentifier
        preferences.setLastWindowQuitting(false, for: bundleIdentifier)
        let platform = AutoQuitPlatformStub(applications: [runningApplication], inspections: [pid: completeInspection(hasVisibleWindow: false)])
        let controller = AutoQuitController(preferences: preferences, platform: platform, clock: AutoQuitClockStub())
        controller.isStarted = true
        defer { controller.stop() }

        await controller.poll()
        XCTAssertFalse(controller.trackedApplications[pid]?.hasShownVisibleWindow ?? true)
        controller.isStarted = false
        controller.setLastWindowQuitting(true, for: bundleIdentifier)
        controller.setLastWindowEnabled(true)
        controller.isStarted = true
        await controller.poll()
        XCTAssertTrue(platform.quitRequests.isEmpty)

        platform.inspections[pid] = completeInspection(hasVisibleWindow: true)
        await controller.poll()
        XCTAssertTrue(platform.quitRequests.isEmpty)
        platform.inspections[pid] = completeInspection(hasVisibleWindow: false)
        await controller.poll()
        XCTAssertEqual(platform.quitRequests, [pid])
    }

    func testEnablingLastWindowRuleQuitsAnAlreadyWindowlessPreviouslyVisibleApp() async throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AutoQuitPreferences(defaults: defaults)
        preferences.isEnabled = true
        let runningApplication = try firstEligibleRunningApplication()
        let pid = runningApplication.processIdentifier
        let platform = AutoQuitPlatformStub(applications: [runningApplication], inspections: [pid: completeInspection(hasVisibleWindow: true)])
        let controller = AutoQuitController(preferences: preferences, platform: platform, clock: AutoQuitClockStub())
        controller.isStarted = true
        defer { controller.stop() }

        await controller.poll()
        platform.inspections[pid] = completeInspection(hasVisibleWindow: false)
        await controller.poll()
        XCTAssertTrue(platform.quitRequests.isEmpty)

        controller.isStarted = false
        controller.setLastWindowEnabled(true)
        controller.isStarted = true
        await controller.poll()
        XCTAssertEqual(platform.quitRequests, [pid])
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

    private var suiteName: String { "AutoQuitControllerTests.\(UUID().uuidString)" }

    private func makeDefaults() throws -> (name: String, defaults: UserDefaults) {
        let name = "AutoQuitControllerTests.\(UUID().uuidString)"
        return (name, try XCTUnwrap(UserDefaults(suiteName: name)))
    }
}

private func completeInspection(hasVisibleWindow: Bool) -> AutoQuitInspection {
    AutoQuitInspection(
        isComplete: true,
        hasVisibleWindow: hasVisibleWindow,
        isPlaybackActive: false,
        hasVisibleProgress: false,
        hasBlockingModal: false
    )
}

@MainActor
private final class AutoQuitClockStub: AutoQuitClock {
    var activeTime: TimeInterval
    var continuousTime: TimeInterval

    init(activeTime: TimeInterval = 0, continuousTime: TimeInterval = 0) {
        self.activeTime = activeTime
        self.continuousTime = continuousTime
    }
}

@MainActor
final class AutoQuitPlatformStub: AutoQuitPlatform {
    var applications: [NSRunningApplication]
    var inspections: [pid_t: AutoQuitInspection]
    var runningApplicationsCallCount = 0
    var interactionMonitorInstallCount = 0
    var quitRequests: [pid_t] = []
    var forceQuitRequests: [pid_t] = []
    var postedNotices: [String] = []
    var removedNotices: [String] = []
    var accessibilityIsTrusted = true
    var inputMonitoringIsTrusted = true
    var loginItemIsRegistered = false
    private var interactionHandler: (@MainActor @Sendable (pid_t) -> Void)?
    private var shouldSuspendNextInspection = false
    private var inspectionStartedHandler: (() -> Void)?
    private var inspectionContinuation: CheckedContinuation<Void, Never>?

    init(applications: [NSRunningApplication], inspections: [pid_t: AutoQuitInspection]) {
        self.applications = applications
        self.inspections = inspections
    }

    func runningApplications() -> [NSRunningApplication] {
        runningApplicationsCallCount += 1
        return applications
    }
    func accessibilityTrusted(prompt: Bool) -> Bool { accessibilityIsTrusted }
    func inputMonitoringTrusted() -> Bool { inputMonitoringIsTrusted }
    func requestInputMonitoring() -> Bool { inputMonitoringIsTrusted }

    func installInteractionMonitor(
        onInteraction: @escaping @MainActor @Sendable (pid_t) -> Void
    ) -> Any? {
        interactionMonitorInstallCount += 1
        interactionHandler = onInteraction
        return NSObject()
    }

    func removeInteractionMonitor(_ token: Any) {
        interactionHandler = nil
    }

    func suspendNextInspection(onStarted: @escaping () -> Void) {
        shouldSuspendNextInspection = true
        inspectionStartedHandler = onStarted
    }

    func resumeSuspendedInspection() {
        inspectionContinuation?.resume()
        inspectionContinuation = nil
    }

    func inspect(processIdentifiers: [pid_t]) async -> [pid_t: AutoQuitInspection] {
        if shouldSuspendNextInspection {
            shouldSuspendNextInspection = false
            inspectionStartedHandler?()
            inspectionStartedHandler = nil
            await withCheckedContinuation { continuation in
                inspectionContinuation = continuation
            }
        }
        return inspections.filter { processIdentifiers.contains($0.key) }
    }

    func sendQuit(to application: NSRunningApplication) -> Bool {
        quitRequests.append(application.processIdentifier)
        return true
    }

    func forceQuit(_ application: NSRunningApplication) -> Bool {
        forceQuitRequests.append(application.processIdentifier)
        return true
    }

    func requestNotificationAuthorization() {}

    func postForceQuitNotice(identifier: String, applicationName: String, delay: TimeInterval) {
        postedNotices.append(identifier)
    }

    func removeForceQuitNotice(identifier: String) {
        removedNotices.append(identifier)
    }

    func setLaunchAtLogin(_ enabled: Bool) throws {
        loginItemIsRegistered = enabled
    }

    var isRegisteredAtLogin: Bool { loginItemIsRegistered }
}

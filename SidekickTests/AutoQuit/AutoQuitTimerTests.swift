import AppKit
import CoreFoundation
import XCTest

@MainActor
final class AutoQuitTimerTests: XCTestCase {
    func testPollTimerFiresWhileAppKitTracksEvents() async throws {
        let (suiteName, defaults) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AutoQuitPreferences(defaults: defaults)
        preferences.isEnabled = true
        let platform = AutoQuitPlatformStub(applications: [], inspections: [:])
        let controller = AutoQuitController(preferences: preferences, platform: platform)
        defer { controller.stop() }

        let initialPoll = expectation(description: "Initial Auto Quit scan completes")
        controller.onChange = { initialPoll.fulfill() }
        controller.start()
        await fulfillment(of: [initialPoll], timeout: 2)

        let trackedModePoll = expectation(description: "Auto Quit scans during event tracking")
        controller.onChange = { trackedModePoll.fulfill() }
        let previousScanCount = platform.runningApplicationsCallCount
        let timer = try XCTUnwrap(controller.pollTimer)
        timer.fireDate = Date().addingTimeInterval(0.01)
        CFRunLoopWakeUp(CFRunLoopGetMain())
        runEventTrackingRunLoop(until: Date().addingTimeInterval(0.2))
        XCTAssertGreaterThan(timer.fireDate.timeIntervalSinceNow, 3)
        await fulfillment(of: [trackedModePoll], timeout: 2)

        XCTAssertGreaterThan(platform.runningApplicationsCallCount, previousScanCount)
    }

    private func runEventTrackingRunLoop(until deadline: Date) {
        _ = RunLoop.main.run(mode: .eventTracking, before: deadline)
    }

    private func makeDefaults() throws -> (name: String, defaults: UserDefaults) {
        let name = "AutoQuitTimerTests.\(UUID().uuidString)"
        return (name, try XCTUnwrap(UserDefaults(suiteName: name)))
    }
}
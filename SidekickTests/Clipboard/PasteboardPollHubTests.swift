@testable import Sidekick
import XCTest

@MainActor
final class PasteboardPollHubTests: XCTestCase {
    private final class Owner {}

    func testFanOutPollsEveryRegisteredConsumer() {
        let hub = PasteboardPollHub()
        let first = Owner()
        let second = Owner()
        var firstCalls = 0
        var secondCalls = 0
        _ = hub.register(owner: first) { firstCalls += 1 }
        _ = hub.register(owner: second) { secondCalls += 1 }
        hub.pollAll()
        XCTAssertEqual(firstCalls, 1)
        XCTAssertEqual(secondCalls, 1)
        hub.pollAll()
        XCTAssertEqual(firstCalls, 2)
        XCTAssertEqual(secondCalls, 2)
    }

    func testUnregisterStopsPollingForThatConsumerOnly() {
        let hub = PasteboardPollHub()
        let first = Owner()
        let second = Owner()
        var firstCalls = 0
        var secondCalls = 0
        let firstID = hub.register(owner: first) { firstCalls += 1 }
        _ = hub.register(owner: second) { secondCalls += 1 }
        hub.unregister(firstID)
        hub.pollAll()
        XCTAssertEqual(firstCalls, 0)
        XCTAssertEqual(secondCalls, 1)
    }

    func testDeadOwnerIsDroppedOnNextPoll() {
        let hub = PasteboardPollHub()
        var calls = 0
        do {
            let owner = Owner()
            _ = hub.register(owner: owner) { calls += 1 }
        }
        // The owner is released; the next fan-out must prune it without
        // calling its closure.
        hub.pollAll()
        XCTAssertEqual(calls, 0)
    }

    @MainActor
    func testConsumerWiredThroughHubPollsOnFanOut() async throws {
        let suiteName = "PasteboardPollHubConsumer.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        settings.automaticImageConversionEnabled = true
        settings.imageOutputFormat = .webP
        let pasteboard = makePasteboard()
        defer { pasteboard.clearContents() }

        let hub = PasteboardPollHub()
        let detected = expectation(description: "Hub fan-out drives detection")
        let controller = ClipboardAutoImageConversionController(
            settings: settings,
            pasteboard: pasteboard,
            pollHub: hub,
            onCaptureResult: { _, _ in detected.fulfill() }
        )
        controller.start()
        defer { controller.terminate() }

        // The hub's tick is what drives the consumer; without a shared
        // hub this fan-out would never reach the controller.
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setData(try pngData(width: 2, height: 2), forType: .png))
        hub.pollAll()
        await fulfillment(of: [detected], timeout: 5)
    }

}

import AppKit
import CoreGraphics
import XCTest

@MainActor
extension FinderCutPasteShortcutControllerTests {
    func testPasteDuringValidationIsReplayedAsMoveAfterTheSameCutValidates() async throws {
        let cutStarted = expectation(description: "Cut starts")
        let pasteboardReady = expectation(description: "Captured selection validates")
        var reportedBaselineChangeCount: Int?
        let scenario = try FinderCutPasteControllerScenario(
            pasteboardName: "FinderCutPastePendingMove",
            onCutStarted: { changeCount in
                reportedBaselineChangeCount = changeCount
                cutStarted.fulfill()
            },
            onCutPasteboardReady: { _ in pasteboardReady.fulfill() },
            onCutCancelled: { _ in XCTFail("Matching selection should keep the cut active") }
        )
        defer { scenario.cleanup() }
        let controller = scenario.controller
        let pasteboard = scenario.pasteboard
        let finderApplication = scenario.finderApplication
        let authorizationGate = scenario.authorizationGate
        let postedEvents = scenario.postedEvents
        let baselineChangeCount = scenario.baselineChangeCount
        let fileURL = scenario.fileURL(named: "selected.txt")

        let xKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "x")))
        let vKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "v")))
        let cKeyCode = try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "c"))
        let cutDown = try sendKeyEvent(keyCode: xKeyCode, type: .keyDown, to: controller)
        XCTAssertEqual(cutDown.getIntegerValueField(.keyboardEventKeycode), cKeyCode)
        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyUp, to: controller)
        await fulfillment(of: [cutStarted], timeout: 1)

        pasteboard.clearContents()
        let item = NSPasteboardItem()
        XCTAssertTrue(item.setString(fileURL.absoluteString, forType: .fileURL))
        XCTAssertTrue(pasteboard.writeObjects([item]))
        XCTAssertEqual(reportedBaselineChangeCount, baselineChangeCount)
        XCTAssertNotEqual(pasteboard.changeCount, reportedBaselineChangeCount)
        XCTAssertNil(try sendKeyEventResult(keyCode: vKeyCode, type: .keyDown, to: controller))
        XCTAssertNil(try sendKeyEventResult(keyCode: vKeyCode, type: .keyUp, to: controller))
        XCTAssertNil(try sendKeyEventResult(keyCode: vKeyCode, type: .keyDown, to: controller))
        XCTAssertNil(try sendKeyEventResult(keyCode: vKeyCode, type: .keyUp, to: controller))
        XCTAssertTrue(postedEvents.events.isEmpty)
        XCTAssertNil(try sendKeyEventResult(
            keyCode: vKeyCode,
            type: .keyDown,
            isRepeat: true,
            to: controller
        ))

        await authorizationGate.waitUntilStarted()
        let authorizationWasReleased = await authorizationGate.allow()
        XCTAssertTrue(authorizationWasReleased)
        await fulfillment(of: [pasteboardReady], timeout: 5)
        XCTAssertEqual(postedEvents.events.count, 4)
        XCTAssertEqual(postedEvents.events.map(\.type), [.keyDown, .keyUp, .keyDown, .keyUp])
        XCTAssertTrue(postedEvents.events.allSatisfy { $0.processIdentifier == finderApplication.processIdentifier })
        XCTAssertTrue(postedEvents.events[0...1].allSatisfy { $0.flags.contains(.maskAlternate) })
        XCTAssertTrue(postedEvents.events[2...3].allSatisfy { !$0.flags.contains(.maskAlternate) })
        XCTAssertTrue(postedEvents.events.allSatisfy { $0.flags.contains(.maskCommand) })
        XCTAssertTrue(postedEvents.events.allSatisfy(\.isReplay))
        let laterPaste = try sendKeyEvent(keyCode: vKeyCode, type: .keyDown, to: controller)
        XCTAssertFalse(laterPaste.flags.contains(.maskAlternate))
        _ = try sendKeyEvent(keyCode: vKeyCode, type: .keyUp, to: controller)
    }

    func testPasteQueueOverflowReplaysCapturedPastesAsCopies() async throws {
        let cutStarted = expectation(description: "Cut starts")
        let cutCancelled = expectation(description: "Overflow cancels the pending cut")
        let pasteboardReady = expectation(description: "Overflow must not later validate the cut")
        pasteboardReady.isInverted = true
        let scenario = try FinderCutPasteControllerScenario(
            pasteboardName: "FinderCutPasteQueueOverflow",
            onCutStarted: { _ in cutStarted.fulfill() },
            onCutPasteboardReady: { _ in pasteboardReady.fulfill() },
            onCutCancelled: { _ in cutCancelled.fulfill() }
        )
        defer { scenario.cleanup() }
        let controller = scenario.controller
        let pasteboard = scenario.pasteboard
        let finderApplication = scenario.finderApplication
        let authorizationGate = scenario.authorizationGate
        let postedEvents = scenario.postedEvents
        let fileURL = scenario.fileURL(named: "selected.txt")

        let xKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "x")))
        let vKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "v")))
        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyDown, to: controller)
        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyUp, to: controller)
        await fulfillment(of: [cutStarted], timeout: 1)
        await authorizationGate.waitUntilStarted()

        pasteboard.clearContents()
        let item = NSPasteboardItem()
        XCTAssertTrue(item.setString(fileURL.absoluteString, forType: .fileURL))
        XCTAssertTrue(pasteboard.writeObjects([item]))

        for _ in 0..<FinderCutPastePendingPasteEventQueue.maximumPendingPasteCount {
            XCTAssertNil(try sendKeyEventResult(keyCode: vKeyCode, type: .keyDown, to: controller))
            XCTAssertNil(try sendKeyEventResult(keyCode: vKeyCode, type: .keyUp, to: controller))
        }

        let overflowDown = try sendKeyEvent(keyCode: vKeyCode, type: .keyDown, to: controller)
        XCTAssertTrue(overflowDown.flags.contains(.maskCommand))
        XCTAssertFalse(overflowDown.flags.contains(.maskAlternate))
        let overflowUp = try sendKeyEvent(keyCode: vKeyCode, type: .keyUp, to: controller)
        XCTAssertTrue(overflowUp.flags.contains(.maskCommand))
        XCTAssertFalse(overflowUp.flags.contains(.maskAlternate))
        await fulfillment(of: [cutCancelled], timeout: 1)

        let expectedTypes = (0..<FinderCutPastePendingPasteEventQueue.maximumPendingPasteCount)
            .flatMap { _ in [CGEventType.keyDown, .keyUp] }
        XCTAssertEqual(postedEvents.events.map(\.type), expectedTypes)
        XCTAssertTrue(postedEvents.events.allSatisfy { $0.processIdentifier == finderApplication.processIdentifier })
        XCTAssertTrue(postedEvents.events.allSatisfy { $0.flags.contains(.maskCommand) })
        XCTAssertFalse(postedEvents.events.contains { $0.flags.contains(.maskAlternate) })
        XCTAssertTrue(postedEvents.events.allSatisfy(\.isReplay))

        let authorizationWasReleased = await authorizationGate.allow()
        XCTAssertTrue(authorizationWasReleased)
        await fulfillment(of: [pasteboardReady], timeout: 0.2)
    }

    func testPasteDuringValidationIsCancelledWhenFinderDestinationChanges() async throws {
        let cutStarted = expectation(description: "Cut starts")
        let pasteboardReady = expectation(description: "Cut validates")
        let scenario = try FinderCutPasteControllerScenario(
            pasteboardName: "FinderCutPasteDestinationRace",
            destinationURL: URL(fileURLWithPath: "/destination-a"),
            onCutStarted: { _ in cutStarted.fulfill() },
            onCutPasteboardReady: { _ in pasteboardReady.fulfill() },
            onCutCancelled: { _ in XCTFail("Matching selection should keep the cut active") }
        )
        defer { scenario.cleanup() }
        let controller = scenario.controller
        let pasteboard = scenario.pasteboard
        let authorizationGate = scenario.authorizationGate
        let postedEvents = scenario.postedEvents
        let destinationBox = scenario.destinationBox
        let fileURL = scenario.fileURL(named: "selected.txt")

        let xKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "x")))
        let vKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "v")))
        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyDown, to: controller)
        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyUp, to: controller)
        await fulfillment(of: [cutStarted], timeout: 1)
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        XCTAssertTrue(item.setString(fileURL.absoluteString, forType: .fileURL))
        XCTAssertTrue(pasteboard.writeObjects([item]))
        XCTAssertNil(try sendKeyEventResult(keyCode: vKeyCode, type: .keyDown, to: controller))
        XCTAssertNil(try sendKeyEventResult(keyCode: vKeyCode, type: .keyUp, to: controller))

        await authorizationGate.waitUntilStarted()
        destinationBox.currentContext = FinderCutPasteDestinationContext(
            windowURL: URL(fileURLWithPath: "/destination-b"),
            focusedItemURL: nil
        )
        let authorizationWasReleased = await authorizationGate.allow()
        XCTAssertTrue(authorizationWasReleased)
        await fulfillment(of: [pasteboardReady], timeout: 5)
        XCTAssertTrue(postedEvents.events.isEmpty)
    }

    func testCancellingPendingPastesReleasesDeferredMoveForRetry() async throws {
        let cutStarted = expectation(description: "Cut starts")
        let pasteboardReady = expectation(description: "File selection validation completes")
        let scenario = try FinderCutPasteControllerScenario(
            pasteboardName: "FinderCutPasteCancelledReservation",
            destinationURL: URL(fileURLWithPath: "/destination-a"),
            onCutStarted: { _ in cutStarted.fulfill() },
            onCutPasteboardReady: { _ in pasteboardReady.fulfill() },
            onCutCancelled: { _ in XCTFail("Cut was canceled during selection validation") },
            onAutomationUnavailable: { XCTFail("Finder Automation unexpectedly became unavailable") }
        )
        defer { scenario.cleanup() }
        let controller = scenario.controller
        let pasteboard = scenario.pasteboard
        let authorizationGate = scenario.authorizationGate
        let postedEvents = scenario.postedEvents
        let fileURL = scenario.fileURL(named: "selected.txt")

        let cutKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "x")))
        let pasteKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "v")))
        _ = try sendKeyEvent(keyCode: cutKeyCode, type: .keyDown, to: controller)
        _ = try sendKeyEvent(keyCode: cutKeyCode, type: .keyUp, to: controller)
        await fulfillment(of: [cutStarted], timeout: 1)

        pasteboard.clearContents()
        let pasteItem = NSPasteboardItem()
        XCTAssertTrue(pasteItem.setString(fileURL.absoluteString, forType: .fileURL))
        XCTAssertTrue(pasteboard.writeObjects([pasteItem]))
        XCTAssertNil(try sendKeyEventResult(keyCode: pasteKeyCode, type: .keyDown, to: controller))
        await authorizationGate.waitUntilStarted()
        let authorizationWasReleased = await authorizationGate.allow()
        XCTAssertTrue(authorizationWasReleased)
        await fulfillment(of: [pasteboardReady], timeout: 5)

        controller.deactivateEventTap()
        XCTAssertTrue(postedEvents.events.isEmpty)
        let retryPasteDown = try sendKeyEvent(keyCode: pasteKeyCode, type: .keyDown, to: controller)
        XCTAssertTrue(retryPasteDown.flags.contains(.maskAlternate))
        let retryPasteUp = try sendKeyEvent(keyCode: pasteKeyCode, type: .keyUp, to: controller)
        XCTAssertTrue(retryPasteUp.flags.contains(.maskAlternate))
    }

    func testDestinationChangeCancelsDeferredMoveAndKeepsCutForRetry() async throws {
        let cutStarted = expectation(description: "Cut starts")
        let pasteboardReady = expectation(description: "Paste validation completes before release")
        let scenario = try FinderCutPasteControllerScenario(
            pasteboardName: "FinderCutPasteLateDestinationRace",
            destinationURL: URL(fileURLWithPath: "/destination-a"),
            onCutStarted: { _ in cutStarted.fulfill() },
            onCutPasteboardReady: { _ in pasteboardReady.fulfill() }
        )
        defer { scenario.cleanup() }
        let controller = scenario.controller
        let pasteboard = scenario.pasteboard
        let authorizationGate = scenario.authorizationGate
        let postedEvents = scenario.postedEvents
        let destinationBox = scenario.destinationBox
        let fileURL = scenario.fileURL(named: "selected.txt")

        let xKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "x")))
        let vKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "v")))
        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyDown, to: controller)
        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyUp, to: controller)
        await fulfillment(of: [cutStarted], timeout: 1)

        pasteboard.clearContents()
        let item = NSPasteboardItem()
        XCTAssertTrue(item.setString(fileURL.absoluteString, forType: .fileURL))
        XCTAssertTrue(pasteboard.writeObjects([item]))
        XCTAssertNil(try sendKeyEventResult(keyCode: vKeyCode, type: .keyDown, to: controller))
        await authorizationGate.waitUntilStarted()
        let authorizationWasReleased = await authorizationGate.allow()
        XCTAssertTrue(authorizationWasReleased)
        await fulfillment(of: [pasteboardReady], timeout: 5)
        XCTAssertTrue(postedEvents.events.isEmpty)

        destinationBox.currentContext = FinderCutPasteDestinationContext(
            windowURL: URL(fileURLWithPath: "/destination-b"),
            focusedItemURL: nil
        )
        XCTAssertNil(try sendKeyEventResult(keyCode: vKeyCode, type: .keyUp, to: controller))
        XCTAssertTrue(postedEvents.events.isEmpty)
        destinationBox.currentContext = FinderCutPasteDestinationContext(
            windowURL: URL(fileURLWithPath: "/destination-a"),
            focusedItemURL: nil
        )
        let retryPasteDown = try sendKeyEvent(keyCode: vKeyCode, type: .keyDown, to: controller)
        XCTAssertTrue(retryPasteDown.flags.contains(.maskAlternate))
        let retryPasteUp = try sendKeyEvent(keyCode: vKeyCode, type: .keyUp, to: controller)
        XCTAssertTrue(retryPasteUp.flags.contains(.maskAlternate))
    }

    func testFocusChangeToFinderTextFieldBeforePasteKeyUpCancelsReplay() async throws {
        let cutStarted = expectation(description: "Cut starts")
        let pasteboardReady = expectation(description: "Paste validation completes before release")
        let scenario = try FinderCutPasteControllerScenario(
            pasteboardName: "FinderCutPasteLateFocusRace",
            destinationURL: URL(fileURLWithPath: "/destination-a"),
            onCutStarted: { _ in cutStarted.fulfill() },
            onCutPasteboardReady: { _ in pasteboardReady.fulfill() }
        )
        defer { scenario.cleanup() }
        let controller = scenario.controller
        let pasteboard = scenario.pasteboard
        let authorizationGate = scenario.authorizationGate
        let postedEvents = scenario.postedEvents
        let focusBox = scenario.focusBox
        let fileURL = scenario.fileURL(named: "selected.txt")

        let xKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "x")))
        let vKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "v")))
        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyDown, to: controller)
        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyUp, to: controller)
        await fulfillment(of: [cutStarted], timeout: 1)

        pasteboard.clearContents()
        let item = NSPasteboardItem()
        XCTAssertTrue(item.setString(fileURL.absoluteString, forType: .fileURL))
        XCTAssertTrue(pasteboard.writeObjects([item]))
        XCTAssertNil(try sendKeyEventResult(keyCode: vKeyCode, type: .keyDown, to: controller))
        await authorizationGate.waitUntilStarted()
        let authorizationWasReleased = await authorizationGate.allow()
        XCTAssertTrue(authorizationWasReleased)
        await fulfillment(of: [pasteboardReady], timeout: 5)
        XCTAssertTrue(postedEvents.events.isEmpty)

        focusBox.currentDisposition = .textEntry
        XCTAssertNil(try sendKeyEventResult(keyCode: vKeyCode, type: .keyUp, to: controller))
        XCTAssertTrue(postedEvents.events.isEmpty)
    }

    func testAccessibilityRevocationBetweenPasteEventsPreservesNativePairing() async throws {
        let cutStarted = expectation(description: "Cut starts")
        let cutCancelled = expectation(description: "Trust revocation cancels the pending cut")
        var cutBecameReady = false
        let scenario = try FinderCutPasteControllerScenario(
            pasteboardName: "FinderCutPasteTrustRace",
            onCutStarted: { _ in cutStarted.fulfill() },
            onCutPasteboardReady: { _ in cutBecameReady = true },
            onCutCancelled: { _ in cutCancelled.fulfill() }
        )
        defer { scenario.cleanup() }
        let controller = scenario.controller
        let pasteboard = scenario.pasteboard
        let finderApplication = scenario.finderApplication
        let authorizationGate = scenario.authorizationGate
        let postedEvents = scenario.postedEvents
        let trustBox = scenario.trustBox
        let fileURL = scenario.fileURL(named: "selected.txt")

        let xKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "x")))
        let vKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "v")))
        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyDown, to: controller)
        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyUp, to: controller)
        await fulfillment(of: [cutStarted], timeout: 1)
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        XCTAssertTrue(item.setString(fileURL.absoluteString, forType: .fileURL))
        XCTAssertTrue(pasteboard.writeObjects([item]))
        XCTAssertNil(try sendKeyEventResult(keyCode: vKeyCode, type: .keyDown, to: controller))

        await authorizationGate.waitUntilStarted()
        trustBox.isTrusted = false
        XCTAssertNil(try sendKeyEventResult(
            keyCode: vKeyCode,
            type: .keyDown,
            isRepeat: true,
            to: controller
        ))
        let authorizationWasReleased = await authorizationGate.allow()
        XCTAssertTrue(authorizationWasReleased)
        await fulfillment(of: [cutCancelled], timeout: 5)
        XCTAssertFalse(cutBecameReady)
        XCTAssertEqual(postedEvents.events.map(\.type), [.keyDown])
        XCTAssertTrue(postedEvents.events.allSatisfy { $0.processIdentifier == finderApplication.processIdentifier })
        XCTAssertTrue(postedEvents.events.allSatisfy { $0.flags.contains(.maskCommand) })
        XCTAssertFalse(postedEvents.events.contains { $0.flags.contains(.maskAlternate) })
        XCTAssertTrue(postedEvents.events.allSatisfy(\.isReplay))
        let nativePasteKeyUp = try XCTUnwrap(
            sendKeyEventResult(keyCode: vKeyCode, type: .keyUp, to: controller)
        )
        XCTAssertTrue(nativePasteKeyUp.flags.contains(.maskCommand))
        XCTAssertFalse(nativePasteKeyUp.flags.contains(.maskAlternate))
    }

    func testAccessibilityRevocationAfterValidationBeforePasteKeyUpUsesNativePairing() async throws {
        let cutStarted = expectation(description: "Cut starts")
        let pasteboardReady = expectation(description: "Pending paste validates before key-up")
        let scenario = try FinderCutPasteControllerScenario(
            pasteboardName: "FinderCutPasteValidatedTrustRace",
            onCutStarted: { _ in cutStarted.fulfill() },
            onCutPasteboardReady: { _ in pasteboardReady.fulfill() }
        )
        defer { scenario.cleanup() }
        let controller = scenario.controller
        let pasteboard = scenario.pasteboard
        let finderApplication = scenario.finderApplication
        let authorizationGate = scenario.authorizationGate
        let postedEvents = scenario.postedEvents
        let trustBox = scenario.trustBox
        let fileURL = scenario.fileURL(named: "selected.txt")

        let xKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "x")))
        let vKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "v")))
        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyDown, to: controller)
        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyUp, to: controller)
        await fulfillment(of: [cutStarted], timeout: 1)

        pasteboard.clearContents()
        let item = NSPasteboardItem()
        XCTAssertTrue(item.setString(fileURL.absoluteString, forType: .fileURL))
        XCTAssertTrue(pasteboard.writeObjects([item]))
        XCTAssertNil(try sendKeyEventResult(keyCode: vKeyCode, type: .keyDown, to: controller))
        await authorizationGate.waitUntilStarted()
        let authorizationWasReleased = await authorizationGate.allow()
        XCTAssertTrue(authorizationWasReleased)
        await fulfillment(of: [pasteboardReady], timeout: 5)
        XCTAssertTrue(postedEvents.events.isEmpty)

        trustBox.isTrusted = false
        let physicalPasteKeyUp = try sendKeyEvent(keyCode: vKeyCode, type: .keyUp, to: controller)
        XCTAssertTrue(physicalPasteKeyUp.flags.contains(.maskCommand))
        XCTAssertFalse(physicalPasteKeyUp.flags.contains(.maskAlternate))
        XCTAssertEqual(postedEvents.events.map(\.type), [.keyDown])
        XCTAssertTrue(postedEvents.events.allSatisfy { $0.processIdentifier == finderApplication.processIdentifier })
        XCTAssertTrue(postedEvents.events.allSatisfy { $0.flags.contains(.maskCommand) })
        XCTAssertFalse(postedEvents.events.contains { $0.flags.contains(.maskAlternate) })
        XCTAssertTrue(postedEvents.events.allSatisfy(\.isReplay))
    }
}

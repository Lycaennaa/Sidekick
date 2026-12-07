import AppKit
import CoreGraphics
import XCTest

@MainActor
extension FinderCutPasteShortcutControllerTests {
    func testAccessibilityRevocationDoesNotReplayIntoChangedFinderDestination() async throws {
        let cutStarted = expectation(description: "Cut starts")
        let cutCancelled = expectation(description: "Trust loss clears the pending cut")
        var cutBecameReady = false
        let scenario = try FinderCutPasteControllerScenario(
            pasteboardName: "FinderCutPasteRevokedDestination",
            destinationURL: URL(fileURLWithPath: "/destination-a"),
            onCutStarted: { _ in cutStarted.fulfill() },
            onCutPasteboardReady: { _ in cutBecameReady = true },
            onCutCancelled: { _ in cutCancelled.fulfill() }
        )
        defer { scenario.cleanup() }

        let controller = scenario.controller
        let authorizationGate = scenario.authorizationGate
        let postedEvents = scenario.postedEvents
        let destinationBox = scenario.destinationBox
        let trustBox = scenario.trustBox
        let fileURL = scenario.fileURL(named: "selected.txt")
        let xKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "x")))
        let vKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "v")))

        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyDown, to: controller)
        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyUp, to: controller)
        await fulfillment(of: [cutStarted], timeout: 1)

        scenario.writeFileURLs([fileURL])
        XCTAssertNil(try sendKeyEventResult(keyCode: vKeyCode, type: .keyDown, to: controller))
        await authorizationGate.waitUntilStarted()
        _ = try sendKeyEvent(keyCode: 126, type: .keyDown, to: controller)
        _ = try sendKeyEvent(keyCode: 126, type: .keyUp, to: controller)
        _ = try sendMouseDownEvent(to: controller)
        let destinationReadCountBeforeRevocation = destinationBox.readCount

        destinationBox.currentContext = FinderCutPasteDestinationContext(
            windowURL: URL(fileURLWithPath: "/destination-b"),
            focusedItemURL: nil
        )
        trustBox.isTrusted = false
        let pasteKeyUp = try sendKeyEvent(keyCode: vKeyCode, type: .keyUp, to: controller)
        XCTAssertEqual(pasteKeyUp.getIntegerValueField(.keyboardEventKeycode), Int64(vKeyCode))
        XCTAssertTrue(pasteKeyUp.flags.contains(.maskCommand))
        XCTAssertFalse(pasteKeyUp.flags.contains(.maskAlternate))
        XCTAssertEqual(destinationBox.readCount, destinationReadCountBeforeRevocation)
        XCTAssertTrue(postedEvents.events.isEmpty)

        let authorizationWasReleased = await authorizationGate.allow()
        XCTAssertTrue(authorizationWasReleased)
        await fulfillment(of: [cutCancelled], timeout: 5)
        XCTAssertFalse(cutBecameReady)
    }

    func testAccessibilityRevocationReplaysUnchangedPasteWithoutReadingAccessibility() async throws {
        let cutStarted = expectation(description: "Cut starts")
        let cutCancelled = expectation(description: "Trust loss clears the pending cut")
        let scenario = try FinderCutPasteControllerScenario(
            pasteboardName: "FinderCutPasteRevokedUnchangedDestination",
            destinationURL: URL(fileURLWithPath: "/destination-a"),
            onCutStarted: { _ in cutStarted.fulfill() },
            onCutCancelled: { _ in cutCancelled.fulfill() }
        )
        defer { scenario.cleanup() }

        let controller = scenario.controller
        let authorizationGate = scenario.authorizationGate
        let postedEvents = scenario.postedEvents
        let destinationBox = scenario.destinationBox
        let trustBox = scenario.trustBox
        let fileURL = scenario.fileURL(named: "selected.txt")
        let xKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "x")))
        let vKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "v")))

        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyDown, to: controller)
        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyUp, to: controller)
        await fulfillment(of: [cutStarted], timeout: 1)

        scenario.writeFileURLs([fileURL])
        XCTAssertNil(try sendKeyEventResult(keyCode: vKeyCode, type: .keyDown, to: controller))
        await authorizationGate.waitUntilStarted()
        let destinationReadCountBeforeRevocation = destinationBox.readCount
        trustBox.isTrusted = false

        let pasteKeyUp = try sendKeyEvent(keyCode: vKeyCode, type: .keyUp, to: controller)
        XCTAssertEqual(pasteKeyUp.getIntegerValueField(.keyboardEventKeycode), Int64(vKeyCode))
        XCTAssertTrue(pasteKeyUp.flags.contains(.maskCommand))
        XCTAssertFalse(pasteKeyUp.flags.contains(.maskAlternate))
        XCTAssertEqual(destinationBox.readCount, destinationReadCountBeforeRevocation)
        XCTAssertEqual(postedEvents.events.map(\.type), [.keyDown])
        XCTAssertTrue(postedEvents.events.allSatisfy { !$0.flags.contains(.maskAlternate) })
        XCTAssertTrue(
            postedEvents.events.allSatisfy {
                $0.processIdentifier == scenario.finderApplication.processIdentifier
            }
        )

        let authorizationWasReleased = await authorizationGate.allow()
        XCTAssertTrue(authorizationWasReleased)
        await fulfillment(of: [cutCancelled], timeout: 5)
    }


    func testAccessibilityRevocationBeforeKeyDownInvalidatesCapturedDestination() async throws {
        let cutStarted = expectation(description: "Cut starts")
        let cutCancelled = expectation(description: "Trust loss clears the pending cut")
        let accessibilityUnavailable = expectation(description: "Accessibility loss is reported")
        let scenario = try FinderCutPasteControllerScenario(
            pasteboardName: "FinderCutPasteKeyDownAfterRevocation",
            destinationURL: URL(fileURLWithPath: "/destination-a"),
            onCutStarted: { _ in cutStarted.fulfill() },
            onCutCancelled: { _ in cutCancelled.fulfill() },
            onAccessibilityUnavailable: { accessibilityUnavailable.fulfill() }
        )
        defer { scenario.cleanup() }

        let controller = scenario.controller
        let authorizationGate = scenario.authorizationGate
        let postedEvents = scenario.postedEvents
        let destinationBox = scenario.destinationBox
        let trustBox = scenario.trustBox
        let fileURL = scenario.fileURL(named: "selected.txt")
        let xKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "x")))
        let vKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "v")))

        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyDown, to: controller)
        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyUp, to: controller)
        await fulfillment(of: [cutStarted], timeout: 1)

        scenario.writeFileURLs([fileURL])
        XCTAssertNil(try sendKeyEventResult(keyCode: vKeyCode, type: .keyDown, to: controller))
        await authorizationGate.waitUntilStarted()
        let destinationReadCountBeforeRevocation = destinationBox.readCount
        destinationBox.currentContext = FinderCutPasteDestinationContext(
            windowURL: URL(fileURLWithPath: "/destination-b"),
            focusedItemURL: nil
        )
        trustBox.isTrusted = false

        let navigationKeyDown = try sendKeyEvent(keyCode: 126, type: .keyDown, to: controller)
        XCTAssertEqual(navigationKeyDown.getIntegerValueField(.keyboardEventKeycode), 126)
        XCTAssertEqual(destinationBox.readCount, destinationReadCountBeforeRevocation)
        XCTAssertTrue(postedEvents.events.isEmpty)
        await fulfillment(of: [accessibilityUnavailable], timeout: 1)
        _ = try sendKeyEvent(keyCode: vKeyCode, type: .keyUp, to: controller)

        let authorizationWasReleased = await authorizationGate.allow()
        XCTAssertTrue(authorizationWasReleased)
        await fulfillment(of: [cutCancelled], timeout: 5)
    }

    func testAccessibilityRevocationBeforeMouseDownInvalidatesAndReportsLoss() async throws {
        let cutStarted = expectation(description: "Cut starts")
        let cutCancelled = expectation(description: "Trust loss clears the pending cut")
        let accessibilityUnavailable = expectation(description: "Accessibility loss is reported")
        let scenario = try FinderCutPasteControllerScenario(
            pasteboardName: "FinderCutPasteMouseDownAfterRevocation",
            destinationURL: URL(fileURLWithPath: "/destination-a"),
            onCutStarted: { _ in cutStarted.fulfill() },
            onCutCancelled: { _ in cutCancelled.fulfill() },
            onAccessibilityUnavailable: { accessibilityUnavailable.fulfill() }
        )
        defer { scenario.cleanup() }

        let controller = scenario.controller
        let authorizationGate = scenario.authorizationGate
        let postedEvents = scenario.postedEvents
        let destinationBox = scenario.destinationBox
        let trustBox = scenario.trustBox
        let fileURL = scenario.fileURL(named: "selected.txt")
        let xKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "x")))
        let vKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "v")))

        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyDown, to: controller)
        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyUp, to: controller)
        await fulfillment(of: [cutStarted], timeout: 1)

        scenario.writeFileURLs([fileURL])
        XCTAssertNil(try sendKeyEventResult(keyCode: vKeyCode, type: .keyDown, to: controller))
        await authorizationGate.waitUntilStarted()
        let destinationReadCountBeforeRevocation = destinationBox.readCount
        destinationBox.currentContext = FinderCutPasteDestinationContext(
            windowURL: URL(fileURLWithPath: "/destination-b"),
            focusedItemURL: nil
        )
        trustBox.isTrusted = false

        _ = try sendMouseDownEvent(to: controller)
        XCTAssertEqual(destinationBox.readCount, destinationReadCountBeforeRevocation)
        XCTAssertTrue(postedEvents.events.isEmpty)
        await fulfillment(of: [accessibilityUnavailable], timeout: 1)
        _ = try sendKeyEvent(keyCode: vKeyCode, type: .keyUp, to: controller)

        let authorizationWasReleased = await authorizationGate.allow()
        XCTAssertTrue(authorizationWasReleased)
        await fulfillment(of: [cutCancelled], timeout: 5)
    }
    func testAccessibilityRevocationCompletesOutstandingCutKeyUpRewrite() async throws {
        let cutStarted = expectation(description: "Cut starts")
        let cutCancelled = expectation(description: "Trust loss clears the pending cut")
        let scenario = try FinderCutPasteControllerScenario(
            pasteboardName: "FinderCutPasteRevokedHeldCutKey",
            onCutStarted: { _ in cutStarted.fulfill() },
            onCutCancelled: { _ in cutCancelled.fulfill() }
        )
        defer { scenario.cleanup() }

        let controller = scenario.controller
        let authorizationGate = scenario.authorizationGate
        let postedEvents = scenario.postedEvents
        let trustBox = scenario.trustBox
        let fileURL = scenario.fileURL(named: "selected.txt")
        let xKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "x")))
        let cKeyCode = try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "c"))
        let vKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "v")))

        let cutKeyDown = try sendKeyEvent(keyCode: xKeyCode, type: .keyDown, to: controller)
        XCTAssertEqual(cutKeyDown.getIntegerValueField(.keyboardEventKeycode), cKeyCode)
        await fulfillment(of: [cutStarted], timeout: 1)
        await authorizationGate.waitUntilStarted()

        scenario.writeFileURLs([fileURL])
        XCTAssertNil(try sendKeyEventResult(keyCode: vKeyCode, type: .keyDown, to: controller))
        trustBox.isTrusted = false

        let cutKeyUp = try sendKeyEvent(keyCode: xKeyCode, type: .keyUp, to: controller)
        XCTAssertEqual(cutKeyUp.getIntegerValueField(.keyboardEventKeycode), cKeyCode)
        let laterCutKeyUp = try sendKeyEvent(keyCode: xKeyCode, type: .keyUp, to: controller)
        XCTAssertEqual(laterCutKeyUp.getIntegerValueField(.keyboardEventKeycode), Int64(xKeyCode))

        let pasteKeyUp = try sendKeyEvent(keyCode: vKeyCode, type: .keyUp, to: controller)
        XCTAssertEqual(pasteKeyUp.getIntegerValueField(.keyboardEventKeycode), Int64(vKeyCode))
        XCTAssertFalse(pasteKeyUp.flags.contains(.maskAlternate))
        XCTAssertEqual(postedEvents.events.map(\.type), [.keyDown])
        XCTAssertTrue(postedEvents.events.allSatisfy { !$0.flags.contains(.maskAlternate) })

        let authorizationWasReleased = await authorizationGate.allow()
        XCTAssertTrue(authorizationWasReleased)
        await fulfillment(of: [cutCancelled], timeout: 5)
    }
}

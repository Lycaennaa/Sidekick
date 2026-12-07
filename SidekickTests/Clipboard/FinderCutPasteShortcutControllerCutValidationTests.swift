import AppKit
import CoreGraphics
import XCTest

@MainActor
extension FinderCutPasteShortcutControllerTests {
    func testSelectionSnapshotRemainsBoundAcrossPasteboardValidationRetry() async throws {
        let cutStarted = expectation(description: "Cut starts with a captured Finder selection")
        let cutCancelled = expectation(description: "Replacement clipboard contents cancel the original cut")
        var cutBecameReady = false
        let selectionSnapshot = FinderCutPasteSelectionBox(currentSelection: [])
        var selectionReadCount = 0
        let scenario = try FinderCutPasteControllerScenario(
            pasteboardName: "FinderCutPasteSelectionRace",
            fileNames: ["original-a.txt", "original-b.txt", "replacement-a.txt", "replacement-b.txt"],
            selectedFileNames: ["original-a.txt", "original-b.txt"],
            onCutStarted: { _ in cutStarted.fulfill() },
            onCutPasteboardReady: { _ in cutBecameReady = true },
            onCutCancelled: { _ in cutCancelled.fulfill() },
            finderSelectionReader: { _, _ in
                selectionReadCount += 1
                return .selected(selectionSnapshot.currentSelection)
            }
        )
        defer { scenario.cleanup() }
        let originalURLs = [
            scenario.fileURL(named: "original-a.txt"),
            scenario.fileURL(named: "original-b.txt")
        ]
        let replacementURLs = [
            scenario.fileURL(named: "replacement-a.txt"),
            scenario.fileURL(named: "replacement-b.txt")
        ]
        selectionSnapshot.currentSelection = Set(originalURLs)
        let authorizationGate = scenario.authorizationGate
        let controller = scenario.controller

        let xKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "x")))
        let cKeyCode = try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "c"))
        let cutDown = try sendKeyEvent(keyCode: xKeyCode, type: .keyDown, to: controller)
        XCTAssertEqual(cutDown.getIntegerValueField(.keyboardEventKeycode), cKeyCode)
        await fulfillment(of: [cutStarted], timeout: 1)
        await authorizationGate.waitUntilStarted()
        XCTAssertEqual(selectionReadCount, 1)


        scenario.writeFileURLs(originalURLs)
        try await Task.sleep(nanoseconds: 100_000_000)
        selectionSnapshot.currentSelection = Set(replacementURLs)
        scenario.writeFileURLs(replacementURLs)
        try await Task.sleep(nanoseconds: 100_000_000)
        let authorizationWasReleased = await authorizationGate.allow()
        XCTAssertTrue(authorizationWasReleased)

        await fulfillment(of: [cutCancelled], timeout: 5)
        XCTAssertFalse(cutBecameReady)
        XCTAssertEqual(selectionReadCount, 1)
    }

    func testPasteDuringValidationFallsBackToNativePasteWhenSelectionMismatches() async throws {
        let cutStarted = expectation(description: "Cut starts")
        let cutCancelled = expectation(description: "Mismatched clipboard cancels the cut")
        var cutBecameReady = false
        let scenario = try FinderCutPasteControllerScenario(
            pasteboardName: "FinderCutPastePendingCopy",
            fileNames: ["selected.txt", "unrelated.txt"],
            selectedFileNames: ["selected.txt"],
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
        let unrelatedURL = scenario.fileURL(named: "unrelated.txt")

        let xKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "x")))
        let vKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "v")))
        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyDown, to: controller)
        _ = try sendKeyEvent(keyCode: xKeyCode, type: .keyUp, to: controller)
        await fulfillment(of: [cutStarted], timeout: 1)

        pasteboard.clearContents()
        let item = NSPasteboardItem()
        XCTAssertTrue(item.setString(unrelatedURL.absoluteString, forType: .fileURL))
        XCTAssertTrue(pasteboard.writeObjects([item]))
        XCTAssertNil(try sendKeyEventResult(keyCode: vKeyCode, type: .keyDown, to: controller))
        XCTAssertNil(try sendKeyEventResult(keyCode: vKeyCode, type: .keyUp, to: controller))
        XCTAssertTrue(postedEvents.events.isEmpty)

        await authorizationGate.waitUntilStarted()
        let authorizationWasReleased = await authorizationGate.allow()
        XCTAssertTrue(authorizationWasReleased)
        await fulfillment(of: [cutCancelled], timeout: 5)
        XCTAssertFalse(cutBecameReady)
        XCTAssertEqual(postedEvents.events.count, 2)
        XCTAssertEqual(postedEvents.events.map(\.type), [.keyDown, .keyUp])
        XCTAssertTrue(postedEvents.events.allSatisfy { $0.processIdentifier == finderApplication.processIdentifier })
        XCTAssertTrue(postedEvents.events.allSatisfy { $0.flags.contains(.maskCommand) })
        XCTAssertFalse(postedEvents.events.contains { $0.flags.contains(.maskAlternate) })
    }
}

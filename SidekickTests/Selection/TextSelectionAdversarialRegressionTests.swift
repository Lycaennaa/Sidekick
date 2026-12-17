import AppKit
import ApplicationServices
import XCTest

private struct ImmediateSelectionTokenCounter: ClipboardTokenCounting {
    func countTokens(in text: String) async -> Int {
        text.count
    }
}

private struct PendingSelectionTokenCounter: ClipboardTokenCounting {
    func countTokens(in text: String) async throws -> Int {
        try await Task.sleep(for: .seconds(30))
        return text.count
    }
}

@MainActor
private final class AccessibilityTrustProbe {
    var isTrusted = true
}

@MainActor
private final class SelectionReadValidityProbe {
    var isValid = true
    var foregroundProcessIdentifier: pid_t?
}

private final class AccessibilitySelectionOutcomeSequence: @unchecked Sendable {
    // SAFETY: The outcomes and invocation count are accessed only under `lock`; the sequence lives through worker reads.
    private let lock = NSLock()
    private var outcomes: [AccessibilitySelectionReadOutcome]
    private var readCount = 0

    init(_ outcomes: [AccessibilitySelectionReadOutcome]) {
        self.outcomes = outcomes
    }

    var invocationCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return readCount
    }

    func next() -> AccessibilitySelectionReadOutcome {
        lock.lock()
        defer { lock.unlock() }
        readCount += 1
        guard !outcomes.isEmpty else { return .none }
        return outcomes.removeFirst()
    }
}

private func accessibilitySelectionOutcome(
    text: String,
    range: AccessibilityTextRange?,
    bundleIdentifier: String?,
    focusedElement: AccessibilityElementReference,
    selectedTextBounds: CGRect? = nil
) -> AccessibilitySelectionReadOutcome {
    .selection(AccessibilitySelectionSnapshot(
        id: UUID(),
        text: text,
        selectedRange: range,
        applicationBundleIdentifier: bundleIdentifier,
        selectedTextBounds: selectedTextBounds,
        focusedElement: focusedElement,
        isEditable: false
    ))
}

@MainActor
private struct SelectionControllerFixture {
    let suiteName: String
    let pasteboard: NSPasteboard
    let defaults: UserDefaults
    let settings: AppSettings
    let trustProbe: AccessibilityTrustProbe
    let popup: TextSelectionPopupController
    let controller: TextSelectionController

    init(
        words: Bool = true,
        characters: Bool = false,
        tokens: Bool = false,
        actions: Set<TextSelectionAction> = [.copy],
        trustProbe: AccessibilityTrustProbe = AccessibilityTrustProbe(),
        tokenizer: any ClipboardTokenCounting = ImmediateSelectionTokenCounter()
    ) throws {
        _ = NSApplication.shared
        let suiteName = "TextSelectionAdversarialTests.\(UUID().uuidString)"
        let pasteboard = NSPasteboard(name: .init("TextSelectionAdversarialTests.\(UUID().uuidString)"))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        let settings = AppSettings(defaults: defaults)
        settings.selectionWordCountsEnabled = words
        settings.selectionCharacterCountsEnabled = characters
        settings.selectionTokenCountsEnabled = tokens
        settings.selectionEnabledActions = actions
        let reader = CrossAppTextSelectionReader(
            accessibilityTrustCheck: { trustProbe.isTrusted }
        )
        let popup = TextSelectionPopupController()
        self.suiteName = suiteName
        self.defaults = defaults
        self.settings = settings
        self.trustProbe = trustProbe
        self.pasteboard = pasteboard
        self.popup = popup
        self.controller = TextSelectionController(
            settings: settings,
            tokenizer: tokenizer,
            reader: reader,
            popup: popup,
            pasteboard: pasteboard,
        )
    }

    func present(_ text: String) {
        let capture = CrossAppTextSelection(
            id: UUID(),
            text: text,
            applicationBundleIdentifier: "app.sidekick.adversarial-test",
            placementBounds: nil,
            selectedRange: nil,
            focusedElement: AccessibilityElementReference(AXUIElementCreateSystemWide()),
            isEditable: false
        )
        let analysis = TextSelectionPresentationAnalysis(
            metrics: TextSelectionMetricsCalculator.measure(text),
            localFileURL: nil
        )
        _ = controller.present(capture, analysis: analysis)
    }

    func cleanup() {
        controller.stop()
        pasteboard.releaseGlobally()
        defaults.removePersistentDomain(forName: suiteName)
    }
}

@MainActor
final class TextSelectionAdversarialRegressionTests: XCTestCase {
    func testDeleteAuthorizationCanBeRevokedAfterClaimBeforeCommit() {
        let authorization = AccessibilityDeleteAuthorization()
        let range = AccessibilityTextRange(location: 4, length: 8)

        XCTAssertTrue(authorization.claim(
            expectedText: "selection",
            currentText: "selection",
            expectedRange: range,
            currentRange: range
        ))

        authorization.invalidate()

        XCTAssertFalse(authorization.commit())
    }

    func testPlacementProbeRangeUsesCapturedOccurrenceAndRejectsUnrelatedChildText() throws {
        let selectedText = "😀 abcdefghijklmnopqrstuvwxyz0123456789"
        let probe = try XCTUnwrap(CrossAppTextSelectionReader.placementProbeRange(in: selectedText))
        let separator = " between "
        let secondLocation = selectedText.utf16.count + separator.utf16.count
        let sourceValue = selectedText + separator + selectedText
        let capturedRange = AccessibilityTextRange(
            location: secondLocation,
            length: selectedText.utf16.count
        )

        let mappedRange = try XCTUnwrap(
            CrossAppTextSelectionReader.selectedTextProbeRange(
                in: sourceValue,
                for: selectedText,
                selectedRange: capturedRange
            )
        )
        XCTAssertEqual(mappedRange.location, secondLocation + probe.range.location)
        XCTAssertEqual(mappedRange.length, probe.range.length)

        XCTAssertNil(
            CrossAppTextSelectionReader.selectedTextProbeRange(
                in: probe.text,
                for: selectedText,
                selectedRange: AccessibilityTextRange(location: 0, length: selectedText.utf16.count)
            )
        )
        XCTAssertNil(
            CrossAppTextSelectionReader.selectedTextProbeRange(
                in: sourceValue,
                for: selectedText,
                selectedRange: AccessibilityTextRange(
                    location: secondLocation + 1,
                    length: selectedText.utf16.count
                )
            )
        )
    }

    func testAccessibilityWorkerWaitsForBusyReadInsteadOfDroppingNextSelection() async {
        let firstStarted = DispatchSemaphore(value: 0)
        let releaseFirst = DispatchSemaphore(value: 0)
        let worker = AccessibilitySelectionWorker(readOperation: { query in
            if query.processIdentifier == 101 {
                firstStarted.signal()
                releaseFirst.wait()
            }
            return .selection(AccessibilitySelectionSnapshot(
                id: UUID(),
                text: "process-\(query.processIdentifier)",
                selectedRange: nil,
                applicationBundleIdentifier: query.bundleIdentifier,
                selectedTextBounds: nil,
                focusedElement: AccessibilityElementReference(AXUIElementCreateSystemWide()),
                isEditable: false
            ))
        })

        let firstTask = Task.detached {
            await worker.readSelection(
                processIdentifier: 101,
                bundleIdentifier: "app.first",
                excluding: []
            )
        }
        defer { releaseFirst.signal() }
        XCTAssertEqual(firstStarted.wait(timeout: .now() + 1), .success)
        firstTask.cancel()

        let secondTask = Task.detached {
            await worker.readSelection(
                processIdentifier: 102,
                bundleIdentifier: "app.second",
                excluding: []
            )
        }
        try? await Task.sleep(for: .milliseconds(30))
        releaseFirst.signal()

        let secondResult = await secondTask.value
        XCTAssertEqual(secondResult?.text, "process-102")
        _ = await firstTask.value
    }
    func testAccessibilityMissDoesNotCreateSelectionWhileValidityRemainsTrue() async throws {
        let application = try anotherRunningApplication()
        let worker = AccessibilitySelectionWorker(readOperation: { _ in .none })
        let reader = CrossAppTextSelectionReader(
            worker: worker,
            accessibilityTrustCheck: { true }
        )

        let selection = await reader.readSelection(
            from: application,
            excluding: [],
            isStillValid: { true }
        )

        XCTAssertNil(selection)
    }

    func testInvalidatedAccessibilityReadRejectsLateSelection() async throws {
        let application = try anotherRunningApplication()
        let bundleIdentifier = application.bundleIdentifier
        let readStarted = expectation(description: "Accessibility read started")
        let releaseRead = DispatchSemaphore(value: 0)
        let worker = AccessibilitySelectionWorker(readOperation: { _ in
            readStarted.fulfill()
            releaseRead.wait()
            return .selection(AccessibilitySelectionSnapshot(
                id: UUID(),
                text: "stale selection",
                selectedRange: nil,
                applicationBundleIdentifier: bundleIdentifier,
                selectedTextBounds: nil,
                focusedElement: AccessibilityElementReference(AXUIElementCreateSystemWide()),
                isEditable: false
            ))
        })
        let reader = CrossAppTextSelectionReader(
            worker: worker,
            accessibilityTrustCheck: { true }
        )
        let validityProbe = SelectionReadValidityProbe()
        let captureTask = Task { @MainActor in
            await reader.readSelection(
                from: application,
                excluding: [],
                isStillValid: { validityProbe.isValid }
            )
        }
        defer { releaseRead.signal() }

        await fulfillment(of: [readStarted], timeout: 2)
        validityProbe.isValid = false
        releaseRead.signal()

        let selection = await captureTask.value
        XCTAssertNil(selection)
    }

    func testForegroundChangeDuringAccessibilityReadRejectsLateSelection() async throws {
        let application = try anotherRunningApplication()
        let bundleIdentifier = application.bundleIdentifier
        let targetProcessIdentifier = application.processIdentifier
        let readStarted = expectation(description: "Accessibility read started")
        let releaseRead = DispatchSemaphore(value: 0)
        let worker = AccessibilitySelectionWorker(readOperation: { _ in
            readStarted.fulfill()
            releaseRead.wait()
            return .selection(AccessibilitySelectionSnapshot(
                id: UUID(),
                text: "stale selection",
                selectedRange: nil,
                applicationBundleIdentifier: bundleIdentifier,
                selectedTextBounds: nil,
                focusedElement: AccessibilityElementReference(AXUIElementCreateSystemWide()),
                isEditable: false
            ))
        })
        let reader = CrossAppTextSelectionReader(
            worker: worker,
            accessibilityTrustCheck: { true }
        )
        let validityProbe = SelectionReadValidityProbe()
        validityProbe.foregroundProcessIdentifier = targetProcessIdentifier
        let captureTask = Task { @MainActor in
            await reader.readSelection(
                from: application,
                excluding: [],
                isStillValid: {
                    validityProbe.foregroundProcessIdentifier == targetProcessIdentifier
                }
            )
        }
        defer { releaseRead.signal() }

        await fulfillment(of: [readStarted], timeout: 2)
        validityProbe.foregroundProcessIdentifier = ProcessInfo.processInfo.processIdentifier
        releaseRead.signal()

        let selection = await captureTask.value
        XCTAssertNil(selection)
    }

    func testAXRevalidationRejectsChangedTextDuringSuspension() async throws {
        try await assertAXSelectionChangeIsRejected(
            initialText: "original selection",
            initialRange: AccessibilityTextRange(location: 4, length: 8),
            currentText: "changed selection",
            currentRange: AccessibilityTextRange(location: 4, length: 8)
        )
    }

    func testAXRevalidationRejectsChangedRangeDuringSuspension() async throws {
        try await assertAXSelectionChangeIsRejected(
            initialText: "unchanged selection",
            initialRange: AccessibilityTextRange(location: 4, length: 8),
            currentText: "unchanged selection",
            currentRange: AccessibilityTextRange(location: 14, length: 8)
        )
    }
    func testAXRevalidationRejectsChangedBoundsDuringSuspension() async throws {
        try await assertAXSelectionChangeIsRejected(
            initialText: "unchanged selection",
            initialRange: AccessibilityTextRange(location: 4, length: 8),
            currentText: "unchanged selection",
            currentRange: AccessibilityTextRange(location: 4, length: 8),
            initialSelectedTextBounds: CGRect(x: 80, y: 80, width: 72, height: 20),
            currentSelectedTextBounds: CGRect(x: 180, y: 200, width: 72, height: 20)
        )
    }

    private func assertAXSelectionChangeIsRejected(
        initialText: String,
        initialRange: AccessibilityTextRange,
        currentText: String,
        currentRange: AccessibilityTextRange,
        initialSelectedTextBounds: CGRect? = nil,
        currentSelectedTextBounds: CGRect? = nil
    ) async throws {
        let application = try anotherRunningApplication()
        let focusedElement = AccessibilityElementReference(AXUIElementCreateSystemWide())
        let bundleIdentifier = application.bundleIdentifier
        let outcomes = AccessibilitySelectionOutcomeSequence([
            accessibilitySelectionOutcome(
                text: initialText,
                range: initialRange,
                bundleIdentifier: bundleIdentifier,
                focusedElement: focusedElement,
                selectedTextBounds: initialSelectedTextBounds
            ),
            accessibilitySelectionOutcome(
                text: currentText,
                range: currentRange,
                bundleIdentifier: bundleIdentifier,
                focusedElement: focusedElement,
                selectedTextBounds: currentSelectedTextBounds
            )
        ])
        let worker = AccessibilitySelectionWorker(readOperation: { _ in outcomes.next() })
        let reader = CrossAppTextSelectionReader(
            worker: worker,
            accessibilityTrustCheck: { true }
        )
        guard let capture = await reader.readSelection(from: application, excluding: []) else {
            XCTFail("The first AX selection should be captured.")
            return
        }

        // This suspension stands in for presentation analysis before the controller's revalidation.
        await Task.yield()
        let selectionMatches = await reader.matchesCurrentSelection(
            capture,
            from: application,
            excluding: [],
            isStillValid: { true }
        )

        XCTAssertFalse(selectionMatches)
        XCTAssertEqual(outcomes.invocationCount, 2)
    }

    private func anotherRunningApplication() throws -> NSRunningApplication {
        guard let application = NSWorkspace.shared.runningApplications.first(where: {
            $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
        }) else {
            throw XCTSkip("A second running app is required to exercise cross-app selection.")
        }
        return application
    }

    func testControllerDropsSelectionWhenNoToolbarContentCanBeShown() throws {
        let fixture = try SelectionControllerFixture(words: false, characters: false, tokens: false, actions: [])
        defer { fixture.cleanup() }

        fixture.present("hidden selection")
        XCTAssertFalse(fixture.popup.isVisible)

        fixture.settings.selectionEnabledActions = [.copy]
        fixture.controller.applySettings()

        XCTAssertFalse(fixture.popup.isVisible)
    }

    func testControllerRetainsSelectionWhileEnabledTokenCountIsPending() throws {
        let fixture = try SelectionControllerFixture(
            words: false,
            characters: false,
            tokens: true,
            actions: [],
            tokenizer: PendingSelectionTokenCounter()
        )
        defer { fixture.cleanup() }

        fixture.present("selection waiting for tokens")
        XCTAssertFalse(fixture.popup.isVisible)

        fixture.settings.selectionTokenCountsEnabled = false
        fixture.settings.selectionEnabledActions = [.copy]
        fixture.controller.applySettings()

        XCTAssertTrue(fixture.popup.isVisible)
    }

    func testKeyDownDismissesPopupAndPreventsCopyOfOldSelection() async throws {
        let fixture = try SelectionControllerFixture()
        defer { fixture.cleanup() }

        fixture.pasteboard.clearContents()
        XCTAssertTrue(fixture.pasteboard.setString("clipboard sentinel", forType: .string))
        fixture.present("old selected text")
        XCTAssertTrue(fixture.popup.isVisible)

        let pointerOverPopup = CGPoint(x: fixture.popup.frame.midX, y: fixture.popup.frame.midY)
        fixture.controller.handleDismissalInput(
            isKeyDown: false,
            isEscape: false,
            pointerLocation: pointerOverPopup
        )
        XCTAssertTrue(fixture.popup.isVisible)

        fixture.controller.handleDismissalInput(
            isKeyDown: true,
            isEscape: false,
            pointerLocation: pointerOverPopup
        )
        XCTAssertFalse(fixture.popup.isVisible)
        await fixture.controller.perform(.copy)

        XCTAssertEqual(fixture.pasteboard.string(forType: .string), "clipboard sentinel")
    }

    func testRevokedAccessibilityTrustClearsPopupBeforeCopy() async throws {
        let trustProbe = AccessibilityTrustProbe()
        let fixture = try SelectionControllerFixture(trustProbe: trustProbe)
        defer { fixture.cleanup() }

        fixture.pasteboard.clearContents()
        XCTAssertTrue(fixture.pasteboard.setString("clipboard sentinel", forType: .string))
        fixture.present("private selected text")
        XCTAssertTrue(fixture.popup.isVisible)

        trustProbe.isTrusted = false
        await fixture.controller.perform(.copy)

        XCTAssertFalse(fixture.popup.isVisible)
        XCTAssertEqual(fixture.pasteboard.string(forType: .string), "clipboard sentinel")
    }

}

import AppKit
import ApplicationServices
import XCTest

private actor ControlledClipboardTokenizer: ClipboardTokenCounting {
    private var requestedTexts = Set<String>()
    private var continuations: [String: CheckedContinuation<Int, Never>] = [:]
    private var requestWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    func countTokens(in text: String) async throws -> Int {
        await withCheckedContinuation { continuation in
            requestedTexts.insert(text)
            continuations[text] = continuation
            requestWaiters.removeValue(forKey: text)?.forEach { $0.resume() }
        }
    }

    func waitUntilRequested(_ text: String) async {
        guard !requestedTexts.contains(text) else { return }
        await withCheckedContinuation { continuation in
            requestWaiters[text, default: []].append(continuation)
        }
    }

    func complete(_ text: String, with count: Int) {
        continuations.removeValue(forKey: text)?.resume(returning: count)
    }
}
private actor SelectionCutCommitGate {
    private var releaseContinuation: CheckedContinuation<Void, Never>?
    private var waitingContinuation: CheckedContinuation<Void, Never>?
    private var isWaiting = false
    private var isReleased = false

    func pause() async {
        guard !isReleased else { return }
        await withCheckedContinuation { continuation in
            releaseContinuation = continuation
            isWaiting = true
            waitingContinuation?.resume()
            waitingContinuation = nil
        }
    }

    func waitUntilPaused() async {
        guard !isWaiting else { return }
        await withCheckedContinuation { waitingContinuation = $0 }
    }

    func release() {
        isReleased = true
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}
private actor SelectionSourceProbe {
    private var selectedText: String
    private let selectedRange: AccessibilityTextRange

    init(text: String, range: AccessibilityTextRange) {
        selectedText = text
        selectedRange = range
    }

    func delete(using authorization: AccessibilityDeleteAuthorization) -> Bool {
        guard authorization.claim(
            expectedText: selectedText,
            currentText: selectedText,
            expectedRange: selectedRange,
            currentRange: selectedRange
        ), authorization.commit() else {
            return false
        }
        selectedText = ""
        return true
    }

    func currentText() -> String { selectedText }
}

@MainActor
final class TextSelectionFeatureTests: XCTestCase {
    func testMetricsCountWordsAndExcludeWhitespaceFromCharacters() {
        let metrics = TextSelectionMetricsCalculator.measure("one two\nç")

        XCTAssertEqual(metrics.wordCount, 3)
        XCTAssertEqual(metrics.nonWhitespaceCharacterCount, 7)
        XCTAssertNil(metrics.tokenCount)
    }

    func testPopupCentersAboveSelectionBoundsOnRealScreen() throws {
        _ = NSApplication.shared
        let popup = TextSelectionPopupController()
        let screen = try XCTUnwrap(NSScreen.main)
        let selectionBounds = CGRect(
            x: screen.visibleFrame.midX - 130,
            y: screen.visibleFrame.midY,
            width: 260,
            height: 18
        )
        defer { popup.dismiss() }

        showPopup(popup, at: selectionBounds)

        XCTAssertTrue(popup.isVisible)
        XCTAssertTrue(screen.visibleFrame.contains(popup.frame))
        XCTAssertEqual(popup.frame.midX, selectionBounds.midX, accuracy: 1)
        XCTAssertGreaterThan(popup.frame.minY, selectionBounds.maxY)
    }

    func testPopupMovesBelowSelectionWhenThereIsNoRoomAbove() throws {
        _ = NSApplication.shared
        let popup = TextSelectionPopupController()
        let screen = try XCTUnwrap(NSScreen.main)
        let selectionBounds = CGRect(
            x: screen.visibleFrame.midX - 60,
            y: screen.visibleFrame.maxY - 20,
            width: 120,
            height: 12
        )
        defer { popup.dismiss() }

        showPopup(popup, at: selectionBounds)

        XCTAssertTrue(popup.isVisible)
        XCTAssertTrue(screen.visibleFrame.contains(popup.frame))
        XCTAssertLessThan(popup.frame.maxY, selectionBounds.minY)
    }

    func testPopupUsesTopCenteredFallbackWithoutSelectionBounds() throws {
        _ = NSApplication.shared
        let popup = TextSelectionPopupController()
        let screen = try XCTUnwrap(NSScreen.main)
        defer { popup.dismiss() }

        showPopup(popup, at: nil)

        XCTAssertTrue(popup.isVisible)
        XCTAssertTrue(screen.visibleFrame.contains(popup.frame))
        XCTAssertEqual(popup.frame.midX, screen.visibleFrame.midX, accuracy: 1)
        XCTAssertGreaterThan(popup.frame.minY, screen.visibleFrame.midY)
    }

    func testPopupWaitsForEnabledTokenCountBeforeShowing() throws {
        _ = NSApplication.shared
        let popup = TextSelectionPopupController()
        let screen = try XCTUnwrap(NSScreen.main)
        let selectionBounds = CGRect(
            x: screen.visibleFrame.midX - 100,
            y: screen.visibleFrame.midY,
            width: 200,
            height: 16
        )
        defer { popup.dismiss() }

        showPopup(popup, at: selectionBounds, tokenCount: nil, tokenCountPending: true)
        XCTAssertFalse(popup.isVisible)

        showPopup(popup, at: selectionBounds, tokenCount: 5)
        XCTAssertTrue(popup.isVisible)
        XCTAssertEqual(popup.frame.midX, selectionBounds.midX, accuracy: 1)
    }

    func testPopupShowsOtherCountsWhenTokenCountIsDisabledAndPending() throws {
        _ = NSApplication.shared
        let popup = TextSelectionPopupController()
        let screen = try XCTUnwrap(NSScreen.main)
        defer { popup.dismiss() }

        popup.show(
            metrics: TextSelectionMetrics(
                wordCount: 3,
                nonWhitespaceCharacterCount: 11,
                tokenCount: nil
            ),
            visibility: TextSelectionCountVisibility(words: true, characters: true, tokens: false),
            tokenCountPending: true,
            selectionBounds: CGRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY, width: 1, height: 12)
        )

        XCTAssertTrue(popup.isVisible)
    }
    func testAccessibilityPointBoundsConvertDirectlyToAppKitPointsOnPrimaryScreen() throws {
        let primaryScreenFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let accessibilityBounds = CGRect(x: 30, y: 50, width: 160, height: 14)

        let appKitBounds = try XCTUnwrap(
            TextSelectionPlacementResolver.appKitBounds(
                fromAccessibilityPointBounds: accessibilityBounds,
                primaryScreenFrame: primaryScreenFrame
            )
        )

        XCTAssertEqual(appKitBounds.minX, 30, accuracy: 0.5)
        XCTAssertEqual(appKitBounds.maxY, 850, accuracy: 0.5)
        XCTAssertEqual(appKitBounds.width, 160, accuracy: 0.5)
        XCTAssertEqual(appKitBounds.height, 14, accuracy: 0.5)
    }

    func testAccessibilityPointBoundsPreserveSecondaryDisplayCoordinates() throws {
        let primaryScreenFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let rightDisplayBounds = CGRect(x: 1840, y: 50, width: 160, height: 14)
        let leftDisplayBounds = CGRect(x: -885, y: 180, width: 120, height: 18)

        let rightAppKit = try XCTUnwrap(
            TextSelectionPlacementResolver.appKitBounds(
                fromAccessibilityPointBounds: rightDisplayBounds,
                primaryScreenFrame: primaryScreenFrame
            )
        )
        let leftAppKit = try XCTUnwrap(
            TextSelectionPlacementResolver.appKitBounds(
                fromAccessibilityPointBounds: leftDisplayBounds,
                primaryScreenFrame: primaryScreenFrame
            )
        )

        XCTAssertEqual(rightAppKit.minX, 1840, accuracy: 0.5)
        XCTAssertEqual(rightAppKit.minY, 836, accuracy: 0.5)
        XCTAssertEqual(rightAppKit.width, 160, accuracy: 0.5)
        XCTAssertEqual(rightAppKit.height, 14, accuracy: 0.5)

        XCTAssertEqual(leftAppKit.minX, -885, accuracy: 0.5)
        XCTAssertEqual(leftAppKit.minY, 702, accuracy: 0.5)
        XCTAssertEqual(leftAppKit.width, 120, accuracy: 0.5)
        XCTAssertEqual(leftAppKit.height, 18, accuracy: 0.5)
    }

    func testSelectionPlacementProbeTargetsTheMiddleOfASelection() {
        let probe = CrossAppTextSelectionReader.placementProbe(
            in: "abcdefghijklmnopqrstuvwxyz0123456789"
        )
        XCTAssertEqual(probe, "ghijklmnopqrstuvwxyz0123")
    }

    func testVisibleSelectionActionsFollowOrderAndHideCutForReadOnlyText() {
        let visible = TextSelectionAction.visibleActions(
            order: [.search, .cut, .copy],
            enabled: [.copy, .cut, .search],
            canCut: false
        )
        XCTAssertEqual(visible, [.search, .copy])

        let editable = TextSelectionAction.visibleActions(
            order: [.search, .cut, .copy],
            enabled: [.copy, .cut],
            canCut: true
        )
        XCTAssertEqual(editable, [.cut, .copy])
    }

    func testSearchURLEncodesTheSelectionForConfiguredEngine() throws {
        let url = try XCTUnwrap(TextSelectionSearchEngine.duckDuckGo.url(for: "two words & more"))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.host, "duckduckgo.com")
        XCTAssertEqual(components.path, "/")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "q" })?.value, "two words & more")
    }

    func testFinderPathResolverUnwrapsBalancedQuoteWrappers() {
        let expectedURL = Bundle.main.bundleURL.standardizedFileURL
        let path = expectedURL.path
        let wrappedSelections = [
            "`\(path)`",
            "'\(path)'",
            "\"\(path)\"",
            "‘\(path)’",
            "“\(path)”"
        ]

        for selection in wrappedSelections {
            XCTAssertEqual(
                TextSelectionActionPerformer.localFileURL(for: selection),
                expectedURL,
                selection
            )
        }

        XCTAssertNil(TextSelectionActionPerformer.localFileURL(for: "'\(path)"))
    }


    func testCopyWritesSelectionToAnInjectedPasteboard() {
        let pasteboard = NSPasteboard(name: .init("TextSelectionFeatureTests.Copy.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        let didCopy = TextSelectionActionPerformer.copyToClipboard(
            "selection clipboard probe",
            pasteboard: pasteboard
        )

        XCTAssertTrue(didCopy)
        XCTAssertEqual(pasteboard.string(forType: .string), "selection clipboard probe")
    }

    func testCutCopiesTextBeforeDeletingSelection() async {
        let selectedText = "cut selection probe"
        let pasteboard = NSPasteboard(name: .init("TextSelectionFeatureTests.Cut.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        var textSeenByDelete: String?

        let didCut = await TextSelectionActionPerformer.cutSelection(selectedText, pasteboard: pasteboard) {
            textSeenByDelete = pasteboard.string(forType: .string)
            return true
        }

        XCTAssertTrue(didCut)
        XCTAssertEqual(textSeenByDelete, selectedText)
    }

    func testDeleteAuthorizationRejectsIdenticalTextAtDifferentSelectedRange() {
        let authorization = AccessibilityDeleteAuthorization()

        XCTAssertFalse(authorization.claim(
            expectedText: "repeat",
            currentText: "repeat",
            expectedRange: AccessibilityTextRange(location: 4, length: 6),
            currentRange: AccessibilityTextRange(location: 21, length: 6)
        ))
    }

    func testDefaultAccessibilityWorkerReadsSelectionFromRealTextView() async throws {
        _ = NSApplication.shared
        guard CrossAppTextSelectionReader().isAccessibilityTrusted else {
            throw XCTSkip("Accessibility permission is required for the real platform adapter test.")
        }

        let window = NSWindow(
            contentRect: CGRect(x: 100, y: 100, width: 480, height: 220),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let textView = NSTextView(frame: window.contentView?.bounds ?? .zero)
        textView.string = "before selection after"
        window.contentView = textView
        // This test drives a real AX delete through the text view, so
        // the window must be genuinely visible: an invisible
        // (alphaValue 0) window makes AXUIElementSetAttributeValue
        // block indefinitely. The host app stays inert in test mode,
        // so this one small window is the only thing shown.
        // `makeKeyAndOrderFront` also activates the test host, but
        // this single test cannot run without it: `orderFront`
        // alone never exposes the selection to AX, and the delete
        // then fails. Keep the activation; the host itself does no
        // feature work under SIDEKICK_TEST_MODE.
        window.makeKeyAndOrderFront(nil)
        XCTAssertTrue(window.makeFirstResponder(textView))
        textView.setSelectedRange(NSRange(location: 7, length: 9))
        defer { window.close() }

        try await Task.sleep(for: .milliseconds(100))
        let worker = AccessibilitySelectionWorker()
        let snapshot = await worker.readSelection(
            processIdentifier: ProcessInfo.processInfo.processIdentifier,
            bundleIdentifier: "app.sidekick.accessibility-test",
            excluding: []
        )
        let selection = try XCTUnwrap(snapshot)
        XCTAssertEqual(selection.text, "selection")
        let selectedRange = try XCTUnwrap(selection.selectedRange)
        XCTAssertTrue(selection.isEditable)
        if let rawBounds = selection.selectedTextBounds,
           let primaryScreen = NSScreen.screens.first {
            let converted = try XCTUnwrap(
                TextSelectionPlacementResolver.appKitBounds(
                    fromAccessibilityPointBounds: rawBounds,
                    primaryScreenFrame: primaryScreen.frame
                )
            )
            XCTAssertTrue(window.frame.intersects(converted))
        }

        let didDelete = await worker.deleteSelectedText(
            in: selection.focusedElement,
            expectedText: selection.text,
            expectedRange: selectedRange,
            authorization: AccessibilityDeleteAuthorization()
        )

        XCTAssertTrue(didDelete)
        XCTAssertEqual(textView.string, "before  after")

    }

    func testSelectionReplacementRevokesPendingCutAndTokenResults() async throws {
        _ = NSApplication.shared
        let reader = CrossAppTextSelectionReader(accessibilityTrustCheck: { true })
        let suiteName = "TextSelectionControllerTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        settings.selectionTokenCountsEnabled = true
        let tokenizer = ControlledClipboardTokenizer()
        let popup = TextSelectionPopupController()
        let controller = TextSelectionController(
            settings: settings,
            tokenizer: tokenizer,
            reader: reader,
            popup: popup,
            tokenGraceDuration: .seconds(5)
        )
        let element = AccessibilityElementReference(AXUIElementCreateSystemWide())
        func analysis(_ text: String) -> TextSelectionPresentationAnalysis {
            TextSelectionPresentationAnalysis(
                metrics: TextSelectionMetricsCalculator.measure(text),
                localFileURL: nil
            )
        }
        func selection(
            _ text: String,
            range: AccessibilityTextRange? = nil,
            editable: Bool = false
        ) -> CrossAppTextSelection {
            CrossAppTextSelection(
                id: UUID(),
                text: text,
                applicationBundleIdentifier: "app.sidekick.selection-test",
                placementBounds: nil,
                selectedRange: range,
                focusedElement: element,
                isEditable: editable
            )
        }

        let firstText = "first selected text"
        let capturedRange = AccessibilityTextRange(location: 7, length: firstText.count)
        let firstCapture = selection(firstText, range: capturedRange, editable: true)
        let firstTask = try XCTUnwrap(controller.present(firstCapture, analysis: analysis(firstText)))
        await tokenizer.waitUntilRequested(firstText)
        let authorization = try XCTUnwrap(controller.beginCutAuthorization(for: firstCapture.id))
        let gate = SelectionCutCommitGate()
        let source = SelectionSourceProbe(text: firstText, range: capturedRange)
        let cutTask = Task.detached {
            await gate.pause()
            return await source.delete(using: authorization)
        }
        await gate.waitUntilPaused()

        let secondText = "second selected text"
        let secondTask = try XCTUnwrap(controller.present(selection(secondText), analysis: analysis(secondText)))
        await tokenizer.waitUntilRequested(secondText)
        await gate.release()
        let didDelete = await cutTask.value
        let remainingText = await source.currentText()
        XCTAssertFalse(didDelete)
        XCTAssertEqual(remainingText, firstText)

        await tokenizer.complete(firstText, with: 4)
        await firstTask.value
        XCTAssertFalse(popup.isVisible)
        await tokenizer.complete(secondText, with: 5)
        await secondTask.value
        XCTAssertTrue(popup.isVisible)
        popup.dismiss()

    }


    private func showPopup(
        _ popup: TextSelectionPopupController,
        at selectionBounds: CGRect?,
        tokenCount: Int? = 5,
        tokenCountPending: Bool = false
    ) {
        popup.show(
            metrics: TextSelectionMetrics(
                wordCount: 3,
                nonWhitespaceCharacterCount: 11,
                tokenCount: tokenCount
            ),
            visibility: TextSelectionCountVisibility(words: true, characters: true, tokens: true),
            tokenCountPending: tokenCountPending,
            selectionBounds: selectionBounds
        )
    }

}
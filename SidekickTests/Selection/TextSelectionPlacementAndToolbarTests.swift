import AppKit
import ApplicationServices
import XCTest

private actor ControlledSelectionTokenizer: ClipboardTokenCounting {
    private var continuation: CheckedContinuation<Int, Never>?
    private var requestedContinuation: CheckedContinuation<Void, Never>?
    private var requested = false

    func countTokens(in text: String) async -> Int {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            self.requested = true
            requestedContinuation?.resume()
            requestedContinuation = nil
        }
    }

    func waitUntilRequested() async {
        guard !requested else { return }
        await withCheckedContinuation { requestedContinuation = $0 }
    }

    func complete(with count: Int) {
        continuation?.resume(returning: count)
        continuation = nil
    }
}

@MainActor
final class TextSelectionPlacementAndToolbarTests: XCTestCase {
    func testResolveAnchorBoundsRejectsDistantContainerAndFallsBackToGesture() throws {
        let screenFrames = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
        let distantHeaderBounds = CGRect(x: 200, y: 780, width: 700, height: 40)
        let gesture = TextSelectionGesture(
            startPoint: CGPoint(x: 240, y: 120),
            endPoint: CGPoint(x: 400, y: 120),
            clickCount: 1,
            didDrag: true,
            isShiftExtended: false
        )

        let resolved = try XCTUnwrap(TextSelectionPlacementResolver.resolveAnchorBounds(
            accessibilityBounds: distantHeaderBounds,
            gesture: gesture,
            screenFrames: screenFrames
        ))

        XCTAssertEqual(resolved.midX, 320, accuracy: 0.5)
        XCTAssertEqual(resolved.midY, 120, accuracy: 0.5)
    }

    func testResolveAnchorBoundsPreservesMultiLineSelectionTopAboveSelectedParagraph() throws {
        let screenFrames = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
        let multiLineBounds = CGRect(x: 100, y: 200, width: 500, height: 110)
        let gesture = TextSelectionGesture(
            startPoint: CGPoint(x: 110, y: 300),
            endPoint: CGPoint(x: 420, y: 210),
            clickCount: 1,
            didDrag: true,
            isShiftExtended: false
        )

        let resolved = try XCTUnwrap(TextSelectionPlacementResolver.resolveAnchorBounds(
            accessibilityBounds: multiLineBounds,
            gesture: gesture,
            screenFrames: screenFrames
        ))

        XCTAssertEqual(resolved.midX, 350, accuracy: 0.5)
        XCTAssertEqual(resolved.maxY, 310, accuracy: 0.5)
        XCTAssertEqual(resolved.minY, 200, accuracy: 0.5)
    }

    func testMultiLineFallbackAnchorSpansTopToBottomSoToolbarNeverCoversText() throws {
        let screenFrames = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
        let gesture = TextSelectionGesture(
            startPoint: CGPoint(x: 100, y: 310),
            endPoint: CGPoint(x: 500, y: 200),
            clickCount: 1,
            didDrag: true,
            isShiftExtended: false
        )

        let resolved = try XCTUnwrap(TextSelectionPlacementResolver.resolveAnchorBounds(
            accessibilityBounds: nil,
            gesture: gesture,
            screenFrames: screenFrames
        ))

        XCTAssertEqual(resolved.midX, 300, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(resolved.maxY, 320)
        XCTAssertLessThanOrEqual(resolved.minY, 190)
    }

    func testResolveAnchorBoundsCorrectsShiftedCrossNodeSingleLineAccessibilityBounds() throws {
        let screenFrames = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
        let shiftedInlineBadgeBounds = CGRect(x: 490, y: 400, width: 240, height: 22)
        let gesture = TextSelectionGesture(
            startPoint: CGPoint(x: 80, y: 410),
            endPoint: CGPoint(x: 515, y: 411),
            clickCount: 1,
            didDrag: true,
            isShiftExtended: false
        )

        let resolved = try XCTUnwrap(TextSelectionPlacementResolver.resolveAnchorBounds(
            accessibilityBounds: shiftedInlineBadgeBounds,
            gesture: gesture,
            screenFrames: screenFrames
        ))

        XCTAssertEqual(resolved.minX, 80, accuracy: 0.5)
        XCTAssertEqual(resolved.width, 435, accuracy: 0.5)
        XCTAssertEqual(resolved.minY, 400, accuracy: 0.5)
        XCTAssertEqual(resolved.height, 22, accuracy: 0.5)
    }

    func testResolveAnchorBoundsNarrowsSuspiciousFullWidthContainerDuringShortDrag() throws {
        let screenFrames = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
        let wideContainerBounds = CGRect(x: 40, y: 400, width: 1200, height: 24)
        let gesture = TextSelectionGesture(
            startPoint: CGPoint(x: 110, y: 410),
            endPoint: CGPoint(x: 330, y: 412),
            clickCount: 1,
            didDrag: true,
            isShiftExtended: false
        )

        let resolved = try XCTUnwrap(TextSelectionPlacementResolver.resolveAnchorBounds(
            accessibilityBounds: wideContainerBounds,
            gesture: gesture,
            screenFrames: screenFrames
        ))

        XCTAssertEqual(resolved.minX, 110, accuracy: 0.5)
        XCTAssertEqual(resolved.width, 220, accuracy: 0.5)
        XCTAssertEqual(resolved.minY, 400, accuracy: 0.5)
        XCTAssertEqual(resolved.height, 24, accuracy: 0.5)
    }

    func testPopupPlacementShiftsCaretTowardEdgeClampedSelectionAndFlipsWhenNearTop() {
        let visibleFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let layout = TextSelectionPopupLayoutSpec(
            panelSize: CGSize(width: 280, height: 43),
            bodyCornerRadius: 18,
            caretHalfWidth: 7.5,
            selectionGap: 4
        )
        let leftEdgeSelection = CGRect(x: 30, y: 400, width: 40, height: 18)

        let leftPlacement = TextSelectionPlacementResolver.popupPlacement(
            for: leftEdgeSelection,
            layout: layout,
            visibleFrame: visibleFrame
        )
        XCTAssertEqual(leftPlacement.caretPlacement, .below)
        XCTAssertEqual(leftPlacement.origin.x, 6, accuracy: 0.5)
        XCTAssertEqual(leftPlacement.caretOffsetX, 44, accuracy: 0.5)

        let topEdgeSelection = CGRect(x: 600, y: 878, width: 120, height: 16)
        let flippedPlacement = TextSelectionPlacementResolver.popupPlacement(
            for: topEdgeSelection,
            layout: layout,
            visibleFrame: visibleFrame
        )
        XCTAssertEqual(flippedPlacement.caretPlacement, .above)
        XCTAssertLessThan(flippedPlacement.origin.y + layout.panelSize.height, topEdgeSelection.minY)
    }

    func testGestureTrackerAcceptsSelectionGesturesAndRejectsPlainOrCommandClicks() {
        var tracker = TextSelectionGestureTracker()

        tracker.mouseDown(at: CGPoint(x: 100, y: 200), clickCount: 1, modifiers: [])
        XCTAssertNil(tracker.mouseUp(at: CGPoint(x: 101, y: 201), clickCount: 1, modifiers: []))

        tracker.mouseDown(at: CGPoint(x: 100, y: 200), clickCount: 1, modifiers: [.command])
        tracker.mouseDragged(to: CGPoint(x: 240, y: 200))
        XCTAssertNil(tracker.mouseUp(at: CGPoint(x: 240, y: 200), clickCount: 1, modifiers: [.command]))

        tracker.mouseDown(at: CGPoint(x: 100, y: 200), clickCount: 1, modifiers: [])
        tracker.mouseDragged(to: CGPoint(x: 240, y: 202))
        let drag = tracker.mouseUp(at: CGPoint(x: 240, y: 202), clickCount: 1, modifiers: [])
        XCTAssertEqual(drag?.didDrag, true)
        XCTAssertEqual(drag?.anchorRect.midX ?? 0, 170, accuracy: 0.5)

        tracker.mouseDown(at: CGPoint(x: 300, y: 250), clickCount: 2, modifiers: [])
        let doubleClick = tracker.mouseUp(at: CGPoint(x: 300, y: 250), clickCount: 2, modifiers: [])
        XCTAssertEqual(doubleClick?.clickCount, 2)

        tracker.mouseDown(at: CGPoint(x: 350, y: 250), clickCount: 1, modifiers: [.shift])
        let shiftClick = tracker.mouseUp(at: CGPoint(x: 350, y: 250), clickCount: 1, modifiers: [.shift])
        XCTAssertEqual(shiftClick?.isShiftExtended, true)
    }

    func testFinderPathResolverRejectsCommentsNonexistentPathsAndMultilineText() {
        XCTAssertNil(TextSelectionActionPerformer.localFileURL(for: "// SAFETY: cal"))
        XCTAssertNil(TextSelectionActionPerformer.localFileURL(for: "  // comment/path "))
        XCTAssertNil(
            TextSelectionActionPerformer.localFileURL(for: "/nonexistent/sidekick/path-\(UUID().uuidString)")
        )
        XCTAssertNil(TextSelectionActionPerformer.localFileURL(for: "/tmp\nsecond line"))
        XCTAssertEqual(
            TextSelectionActionPerformer.localFileURL(for: Bundle.main.bundleURL.path),
            Bundle.main.bundleURL.standardizedFileURL
        )
    }

    func testStatsFormatterUsesSpacedNumbersAndSingularPluralUnitsAcrossThemes() throws {
        let singular = try XCTUnwrap(TextSelectionStatsFormatter.format(
            metrics: TextSelectionMetrics(wordCount: 1, nonWhitespaceCharacterCount: 1, tokenCount: 1),
            visibility: TextSelectionCountVisibility(words: true, characters: true, tokens: true),
            palette: TextSelectionToolbarPalette.resolved(for: .light)
        ))
        XCTAssertEqual(singular.plainText, "1 word, 1 char, 1 token")
        XCTAssertEqual(singular.attributedString.string, "1 word   ·   1 char   ·   1 token")

        let plural = try XCTUnwrap(TextSelectionStatsFormatter.format(
            metrics: TextSelectionMetrics(wordCount: 7, nonWhitespaceCharacterCount: 38, tokenCount: 8),
            visibility: TextSelectionCountVisibility(words: true, characters: true, tokens: true),
            palette: TextSelectionToolbarPalette.resolved(for: .amoledBlack)
        ))
        XCTAssertEqual(plural.plainText, "7 words, 38 chars, 8 tokens")
        XCTAssertEqual(plural.attributedString.string, "7 words   ·   38 chars   ·   8 tokens")
    }

    func testControllerShowsAfterTokenGraceExpiresAndUpdatesWhenTokensArrive() async throws {
        _ = NSApplication.shared
        let suiteName = "SelectionGraceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        settings.selectionWordCountsEnabled = true
        settings.selectionCharacterCountsEnabled = true
        settings.selectionTokenCountsEnabled = true

        let tokenizer = ControlledSelectionTokenizer()
        let popup = TextSelectionPopupController(reduceMotion: { true })
        let controller = TextSelectionController(
            settings: settings,
            tokenizer: tokenizer,
            reader: CrossAppTextSelectionReader(accessibilityTrustCheck: { true }),
            popup: popup,
            tokenGraceDuration: .milliseconds(25)
        )
        defer { controller.stop() }

        let screen = try XCTUnwrap(NSScreen.main)
        let selectionBounds = CGRect(
            x: screen.visibleFrame.midX - 80,
            y: screen.visibleFrame.midY,
            width: 160,
            height: 18
        )
        let capture = CrossAppTextSelection(
            id: UUID(),
            text: "hello grace window",
            applicationBundleIdentifier: "app.sidekick.test",
            placementBounds: selectionBounds,
            selectedRange: nil,
            focusedElement: nil,
            isEditable: false
        )
        let analysis = TextSelectionPresentationAnalysis(
            metrics: TextSelectionMetricsCalculator.measure(capture.text),
            localFileURL: nil
        )

        let tokenTask = try XCTUnwrap(controller.present(capture, analysis: analysis))
        await tokenizer.waitUntilRequested()
        XCTAssertFalse(popup.isVisible)

        let didAppearAfterGrace = await waitUntil(timeout: .seconds(1)) { popup.isVisible }
        XCTAssertTrue(didAppearAfterGrace)
        let widthWithoutTokens = popup.frame.width

        await tokenizer.complete(with: 3)
        await tokenTask.value
        XCTAssertTrue(popup.isVisible)
        XCTAssertGreaterThan(popup.frame.width, widthWithoutTokens)
    }

    func testControllerDismissesOnRealScrollAndWorkspaceChangeAndUpdatesCaretAndTheme() throws {
        _ = NSApplication.shared
        let suiteName = "SelectionDismissTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        settings.selectionTokenCountsEnabled = false

        let popup = TextSelectionPopupController(reduceMotion: { true })
        let controller = TextSelectionController(
            settings: settings,
            tokenizer: ControlledSelectionTokenizer(),
            reader: CrossAppTextSelectionReader(accessibilityTrustCheck: { true }),
            popup: popup
        )
        defer { controller.stop() }

        let screen = try XCTUnwrap(NSScreen.main)
        let selectionBounds = CGRect(
            x: screen.visibleFrame.midX - 60,
            y: screen.visibleFrame.midY,
            width: 120,
            height: 18
        )
        let capture = CrossAppTextSelection(
            id: UUID(),
            text: "scroll test selection",
            applicationBundleIdentifier: nil,
            placementBounds: selectionBounds,
            selectedRange: nil,
            focusedElement: nil,
            isEditable: false
        )
        let analysis = TextSelectionPresentationAnalysis(
            metrics: TextSelectionMetricsCalculator.measure(capture.text),
            localFileURL: nil
        )

        _ = controller.present(capture, analysis: analysis)
        XCTAssertTrue(popup.isVisible)
        XCTAssertEqual(popup.currentCaretPlacement, .below)

        controller.refreshAppearance()
        XCTAssertTrue(popup.isVisible)

        controller.handleScrollDismissal(deltaX: 0.1, deltaY: 0.1)
        XCTAssertTrue(popup.isVisible)

        controller.handleScrollDismissal(deltaX: 0, deltaY: 4)
        XCTAssertFalse(popup.isVisible)

        _ = controller.present(capture, analysis: analysis)
        XCTAssertTrue(popup.isVisible)
        controller.handleWorkspaceChange()
        XCTAssertFalse(popup.isVisible)
    }

    private func waitUntil(
        timeout: Duration,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition() {
            if clock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }
}

@MainActor
final class TextSelectionChromePolicyTests: XCTestCase {
    func testChromePolicyBlocksWindowChromeAndInteractiveControlsWhileAllowingTextAndCustomApps() {
        XCTAssertTrue(TextSelectionChromePolicy.isNonTextChrome(
            role: kAXScrollBarRole,
            subrole: nil,
            ancestorRoles: []
        ))
        XCTAssertTrue(TextSelectionChromePolicy.isNonTextChrome(
            role: kAXStaticTextRole,
            subrole: nil,
            ancestorRoles: [kAXToolbarRole]
        ))
        XCTAssertTrue(TextSelectionChromePolicy.isNonTextChrome(
            role: kAXButtonRole,
            subrole: kAXCloseButtonSubrole,
            ancestorRoles: []
        ))
        XCTAssertTrue(TextSelectionChromePolicy.isNonTextInteractiveControl(role: kAXButtonRole))
        XCTAssertTrue(TextSelectionChromePolicy.isNonTextInteractiveControl(role: kAXPopUpButtonRole))
        XCTAssertTrue(TextSelectionChromePolicy.isNonTextInteractiveControl(
            role: kAXStaticTextRole,
            ancestorRoles: [kAXButtonRole]
        ))
        XCTAssertTrue(TextSelectionChromePolicy.isNonTextInteractiveControl(
            role: kAXStaticTextRole,
            ancestorRoles: ["AXTabButton"]
        ))
        XCTAssertTrue(TextSelectionChromePolicy.isNonTextInteractiveControl(role: kAXTabGroupRole))

        XCTAssertFalse(TextSelectionChromePolicy.isNonTextChrome(
            role: kAXStaticTextRole,
            subrole: nil,
            ancestorRoles: ["AXWebArea", kAXGroupRole]
        ))
        XCTAssertFalse(TextSelectionChromePolicy.isNonTextChrome(
            role: kAXWindowRole,
            subrole: nil,
            ancestorRoles: []
        ))
        XCTAssertFalse(TextSelectionChromePolicy.isNonTextInteractiveControl(role: "AXLink"))
        XCTAssertFalse(TextSelectionChromePolicy.isNonTextInteractiveControl(role: kAXTextAreaRole))
        XCTAssertFalse(TextSelectionChromePolicy.isNonTextInteractiveControl(
            role: kAXStaticTextRole,
            ancestorRoles: [kAXTabGroupRole]
        ))
    }

    func testAccessibilityWorkerIgnoresButtonBeforeStaleSelection() async throws {
        _ = NSApplication.shared
        guard CrossAppTextSelectionReader().isAccessibilityTrusted else {
            throw XCTSkip("Accessibility permission is required for the real AX control test.")
        }
        let primaryScreen = try XCTUnwrap(NSScreen.screens.first)
        let window = NSWindow(
            contentRect: CGRect(x: 160, y: 160, width: 420, height: 220),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let container = NSView(frame: CGRect(x: 0, y: 0, width: 420, height: 220))
        let textView = NSTextView(frame: CGRect(x: 20, y: 80, width: 380, height: 120))
        textView.string = "before stale selection after"
        let button = NSButton(title: "Click Me", target: nil, action: nil)
        button.frame = CGRect(x: 20, y: 20, width: 160, height: 36)
        container.addSubview(textView)
        container.addSubview(button)
        window.contentView = container
        window.orderFrontInvisibleInTests(makeKey: true)
        XCTAssertTrue(window.makeFirstResponder(textView))
        textView.setSelectedRange(NSRange(location: 7, length: 15))
        defer { window.close() }

        try await Task.sleep(for: .milliseconds(100))
        let buttonFrameInWindow = button.convert(button.bounds, to: nil)
        let buttonFrameOnScreen = window.convertToScreen(buttonFrameInWindow)
        let buttonCenterAppKit = CGPoint(x: buttonFrameOnScreen.midX, y: buttonFrameOnScreen.midY)
        let buttonCenterQuartz = CGPoint(
            x: buttonCenterAppKit.x - primaryScreen.frame.minX,
            y: primaryScreen.frame.maxY - buttonCenterAppKit.y
        )

        let outcome = await AccessibilitySelectionWorker().readSelection(
            query: AccessibilitySelectionQuery(
                processIdentifier: ProcessInfo.processInfo.processIdentifier,
                bundleIdentifier: "app.sidekick.accessibility-test",
                excludedBundleIdentifiers: [],
                quartzSamplePoints: [buttonCenterQuartz]
            )
        )
        guard case .ignoredControl = outcome else {
            XCTFail("Expected button hit to return .ignoredControl before stale focused selection, got \(outcome)")
            return
        }
    }
}

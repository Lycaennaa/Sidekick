import AppKit
import ApplicationServices
@testable import Sidekick
import XCTest

private struct ImmediateSelectionTokenCounter: ClipboardTokenCounting {
    func countTokens(in text: String) async throws -> Int {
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
private struct SelectionControllerFixture {
    let suiteName: String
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
        self.popup = popup
        self.controller = TextSelectionController(
            settings: settings,
            tokenizer: tokenizer,
            reader: reader,
            popup: popup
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
        let worker = AccessibilitySelectionWorker(readOperation: { processIdentifier, bundleIdentifier, _ in
            if processIdentifier == 101 {
                firstStarted.signal()
                releaseFirst.wait()
            }
            return AccessibilitySelectionSnapshot(
                id: UUID(),
                text: "process-\(processIdentifier)",
                selectedRange: nil,
                applicationBundleIdentifier: bundleIdentifier,
                selectedRangeBounds: nil,
                selectedTextBounds: nil,
                focusedElementBounds: nil,
                focusedElement: AccessibilityElementReference(AXUIElementCreateSystemWide()),
                isEditable: false
            )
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

        try await withPreservedGeneralPasteboard {
            NSPasteboard.general.clearContents()
            XCTAssertTrue(NSPasteboard.general.setString("clipboard sentinel", forType: .string))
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

            XCTAssertEqual(NSPasteboard.general.string(forType: .string), "clipboard sentinel")
        }
    }

    func testRevokedAccessibilityTrustClearsPopupBeforeCopy() async throws {
        let trustProbe = AccessibilityTrustProbe()
        let fixture = try SelectionControllerFixture(trustProbe: trustProbe)
        defer { fixture.cleanup() }

        try await withPreservedGeneralPasteboard {
            NSPasteboard.general.clearContents()
            XCTAssertTrue(NSPasteboard.general.setString("clipboard sentinel", forType: .string))
            fixture.present("private selected text")
            XCTAssertTrue(fixture.popup.isVisible)

            trustProbe.isTrusted = false
            await fixture.controller.perform(.copy)

            XCTAssertFalse(fixture.popup.isVisible)
            XCTAssertEqual(NSPasteboard.general.string(forType: .string), "clipboard sentinel")
        }
    }

    private func withPreservedGeneralPasteboard(
        _ operation: () async throws -> Void
    ) async throws {
        let pasteboard = NSPasteboard.general
        var savedItems: [[(NSPasteboard.PasteboardType, Data)]] = []
        for item in pasteboard.pasteboardItems ?? [] {
            var representations: [(NSPasteboard.PasteboardType, Data)] = []
            for type in item.types {
                guard let data = item.data(forType: type) else {
                    throw XCTSkip("The current pasteboard contains a promised representation.")
                }
                representations.append((type, data))
            }
            savedItems.append(representations)
        }

        defer {
            pasteboard.clearContents()
            let restoredItems = savedItems.map { representations in
                let item = NSPasteboardItem()
                for (type, data) in representations {
                    item.setData(data, forType: type)
                }
                return item
            }
            if !restoredItems.isEmpty {
                pasteboard.writeObjects(restoredItems)
            }
        }
        try await operation()
    }
}
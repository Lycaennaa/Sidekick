import AppKit
import XCTest

@MainActor
final class FinderCutPasteSelectionReaderTests: XCTestCase {
    func testValidationRequiresExactFinderSelectionAndCurrentPasteboard() async throws {
        let pasteboard = NSPasteboard(name: .init("FinderCutPasteSelection.\(UUID().uuidString)"))
        defer {
            pasteboard.clearContents()
            pasteboard.releaseGlobally()
        }

        let rootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let selectedURLs = [
            rootURL.appendingPathComponent("selected-a.txt"),
            rootURL.appendingPathComponent("selected-b.txt")
        ]
        try writeFileURLs(selectedURLs, to: pasteboard)
        let capture = FinderCutPasteSelectionReader.CutCapture(
            selection: .selected(Set(selectedURLs)),
            authorizationTask: Task.detached { .allowed }
        )
        let selectedChangeCount = pasteboard.changeCount
        let matchingValidation = await FinderCutPasteSelectionReader.validate(
            pasteboard: pasteboard,
            expectedChangeCount: selectedChangeCount,
            capture: capture
        )
        XCTAssertEqual(matchingValidation, .matchesSelection)

        let unrelatedURL = rootURL.appendingPathComponent("unrelated.txt")
        try writeFileURLs([unrelatedURL], to: pasteboard)
        let unrelatedChangeCount = pasteboard.changeCount
        let mismatchedValidation = await FinderCutPasteSelectionReader.validate(
            pasteboard: pasteboard,
            expectedChangeCount: unrelatedChangeCount,
            capture: capture
        )
        XCTAssertEqual(mismatchedValidation, .doesNotMatchSelection)
    }

    func testCaptureKeepsTheSelectionReadAtTheCutEvent() async {
        let originalSelection = Set([URL(fileURLWithPath: "/first.txt")])
        let laterSelection = Set([URL(fileURLWithPath: "/later.txt")])
        var currentSelection = originalSelection
        var accessibilityBudget = FinderAccessibilityMessageBudget()
        let capture = FinderCutPasteSelectionReader.captureCut(
            processIdentifier: 123,
            accessibilityBudget: &accessibilityBudget,
            selectionReader: { _, _ in .selected(currentSelection) },
            authorizationReader: { .allowed }
        )

        currentSelection = laterSelection
        XCTAssertEqual(capture.selection, .selected(originalSelection))
        let authorizationStatus = await capture.authorizationStatus()
        XCTAssertEqual(authorizationStatus, .allowed)
    }

    func testAccessibilitySelectionSnapshotHasAFiniteEventTapBudget() {
        XCTAssertEqual(FinderCutPasteSelectionReader.maximumSelectedItemCount, 40)
        XCTAssertEqual(FinderCutPasteSelectionReader.maximumSynchronousAccessibilityRequests, 64)
        XCTAssertEqual(
            FinderCutPasteSelectionReader.maximumSynchronousAccessibilityMessagingDuration,
            0.128,
            accuracy: 0.0001
        )
    }

    func testSelectionLimitIsReportedForOversizedFinderSelection() async {
        let pasteboard = NSPasteboard(name: .init("FinderCutPasteSelectionLimit.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let capture = FinderCutPasteSelectionReader.CutCapture(
            selection: .selectionLimitExceeded,
            authorizationTask: Task.detached { .allowed }
        )

        let validation = await FinderCutPasteSelectionReader.validate(
            pasteboard: pasteboard,
            expectedChangeCount: pasteboard.changeCount,
            capture: capture
        )
        XCTAssertEqual(validation, .selectionLimitExceeded)
    }

    private func writeFileURLs(_ urls: [URL], to pasteboard: NSPasteboard) throws {
        pasteboard.clearContents()
        let items = urls.map { url in
            let item = NSPasteboardItem()
            XCTAssertTrue(item.setString(url.absoluteString, forType: .fileURL))
            return item
        }
        XCTAssertTrue(pasteboard.writeObjects(items))
    }
}

import AppKit
import ApplicationServices
import XCTest

@MainActor
final class FinderOpenTrashAlertTests: XCTestCase {
    func testMatcherRequiresTrashOpenStateAndExactApplicationName() {
        let alert = "The item “Firefox” can’t be moved to the Trash because it’s open."

        XCTAssertTrue(
            FinderOpenTrashAlertMatcher.matches(
                dialogText: alert,
                applicationNames: ["Firefox"]
            )
        )
        XCTAssertFalse(
            FinderOpenTrashAlertMatcher.matches(
                dialogText: "Firefox can’t be moved to the Trash because you don’t have permission.",
                applicationNames: ["Firefox"]
            )
        )
        XCTAssertFalse(
            FinderOpenTrashAlertMatcher.matches(
                dialogText: alert,
                applicationNames: ["Firefox Developer Edition"]
            )
        )
    }

    func testDialogMatcherRecognizesSystemDialogSubrole() {
        XCTAssertTrue(
            FinderOpenTrashAlertMatcher.isDialog(
                role: "AXWindow",
                subrole: "AXSystemDialog"
            )
        )
        XCTAssertFalse(
            FinderOpenTrashAlertMatcher.isDialog(
                role: "AXWindow",
                subrole: "AXStandardWindow"
            )
        )
    }

    func testAccessibilityMessageBudgetHonorsConfiguredLimit() {
        let element = AXUIElementCreateApplication(NSRunningApplication.current.processIdentifier)
        var budget = FinderAccessibilityMessageBudget(maximumRequests: 2)

        XCTAssertTrue(budget.beginRequest(on: element))
        XCTAssertTrue(budget.beginRequest(on: element))
        XCTAssertFalse(budget.beginRequest(on: element))
    }

    func testSelectionCachePreservesLastAppWhenModalMakesSelectionUnavailable() {
        var cache = FinderOpenTrashAlertSelectionCache()
        let applicationURL = URL(fileURLWithPath: "/Applications/Firefox.app")
        cache.update(
            with: .selected([applicationURL]),
            isSelectionChange: true
        )

        cache.update(with: .unavailable, isSelectionChange: false)

        XCTAssertEqual(cache.applicationURL, applicationURL.standardizedFileURL)
    }

    func testSelectionChangeToNonAppClearsCachedApplication() {
        var cache = FinderOpenTrashAlertSelectionCache()
        let applicationURL = URL(fileURLWithPath: "/Applications/Firefox.app")
        cache.update(
            with: .selected([applicationURL]),
            isSelectionChange: true
        )

        cache.update(
            with: .selected([URL(fileURLWithPath: "/example/notes.txt")]),
            isSelectionChange: true
        )

        XCTAssertNil(cache.applicationURL)
    }

    func testMonitorRegistersWithRunningFinderWhenAccessibilityIsGranted() throws {
        guard AXIsProcessTrusted() else {
            throw XCTSkip("The test host needs Accessibility permission for this live Finder check.")
        }
        guard let finder = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier == "com.apple.finder" && !$0.isTerminated
        }) else {
            throw XCTSkip("Finder is not running.")
        }

        let monitor = FinderOpenTrashAlertMonitor { _ in
            XCTFail("No alert should be handled while this test only registers the observer.")
        }
        monitor.start()
        defer { monitor.stop() }

        XCTAssertTrue(monitor.isObservingFinder)
        XCTAssertEqual(
            monitor.currentFinderProcessIdentifier,
            finder.processIdentifier
        )
    }
}
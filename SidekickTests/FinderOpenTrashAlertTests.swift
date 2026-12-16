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

    func testGatekeeperAgentMatcherUsesCoreServicesUIAgentIdentifier() {
        XCTAssertTrue(
            FinderGatekeeperAlertMonitor.isGatekeeperUIAgent(
                bundleIdentifier: "com.apple.coreservices.uiagent"
            )
        )
        XCTAssertFalse(
            FinderGatekeeperAlertMonitor.isGatekeeperUIAgent(
                bundleIdentifier: "com.apple.finder"
            )
        )
    }

    func testMonitorHandlesWarningFromGatekeeperAgentWithoutFinderSelection() {
        let expectedApplicationName = "StreamNook"
        let dialogText = "“StreamNook.app” Not Opened. Move to Trash Done"
        let gatekeeperProcessIdentifier = NSRunningApplication.current.processIdentifier
        var handledWarning: FinderGatekeeperWarning?
        let monitor = FinderGatekeeperAlertMonitor(
            onWarning: { handledWarning = $0 },
            gatekeeperProcessIdentifier: { gatekeeperProcessIdentifier },
            frontmostProcessIdentifier: { nil },
            isGatekeeperProcess: { $0 == gatekeeperProcessIdentifier },
            readWarning: { processIdentifier in
                XCTAssertEqual(processIdentifier, gatekeeperProcessIdentifier)
                return FinderGatekeeperWarning(
                    applicationName: expectedApplicationName,
                    dialogText: dialogText,
                    applicationURL: nil
                )
            }
        )

        XCTAssertTrue(
            monitor.inspect(
                finderProcessIdentifier: nil,
                finderHasFocusedDialog: false
            )
        )
        XCTAssertEqual(handledWarning?.applicationURL, nil)
        XCTAssertEqual(handledWarning?.applicationName, expectedApplicationName)
    }

    func testMonitorChecksFrontmostProcessWhenItIsVerifiedGatekeeperAgent() {
        let expectedApplicationName = "StreamNook"
        let dialogText = "“StreamNook.app” Not Opened. Move to Trash Done"
        let frontmostProcessIdentifier = NSRunningApplication.current.processIdentifier
        var handledWarning: FinderGatekeeperWarning?
        let monitor = FinderGatekeeperAlertMonitor(
            onWarning: { handledWarning = $0 },
            gatekeeperProcessIdentifier: { nil },
            frontmostProcessIdentifier: { frontmostProcessIdentifier },
            isGatekeeperProcess: { $0 == frontmostProcessIdentifier },
            readWarning: { processIdentifier in
                XCTAssertEqual(processIdentifier, frontmostProcessIdentifier)
                return FinderGatekeeperWarning(
                    applicationName: expectedApplicationName,
                    dialogText: dialogText,
                    applicationURL: nil
                )
            }
        )

        XCTAssertTrue(
            monitor.inspect(
                finderProcessIdentifier: nil,
                finderHasFocusedDialog: false
            )
        )
        XCTAssertEqual(handledWarning?.applicationURL, nil)
        XCTAssertEqual(handledWarning?.applicationName, expectedApplicationName)
    }

    func testMonitorDoesNotReadWarningFromUnverifiedFrontmostProcess() {
        let frontmostProcessIdentifier = NSRunningApplication.current.processIdentifier
        var didReadWarning = false
        var handledWarning: FinderGatekeeperWarning?
        let monitor = FinderGatekeeperAlertMonitor(
            onWarning: { handledWarning = $0 },
            gatekeeperProcessIdentifier: { nil },
            frontmostProcessIdentifier: { frontmostProcessIdentifier },
            isGatekeeperProcess: { _ in false },
            readWarning: { _ in
                didReadWarning = true
                return FinderGatekeeperWarning(
                    applicationName: "StreamNook",
                    dialogText: "“StreamNook.app” Not Opened. Move to Trash Done",
                    applicationURL: nil
                )
            }
        )

        XCTAssertFalse(
            monitor.inspect(
                finderProcessIdentifier: nil,
                finderHasFocusedDialog: false
            )
        )
        XCTAssertFalse(didReadWarning)
        XCTAssertNil(handledWarning)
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

        let monitor = FinderOpenTrashAlertMonitor(
            onOpenTrashAlert: { _ in
                XCTFail("No alert should be handled while this test only registers the observer.")
            },
            onGatekeeperWarning: { _ in
                XCTFail("No Gatekeeper warning should be handled while this test only registers the observer.")
            }
        )
        monitor.start()
        defer { monitor.stop() }

        XCTAssertTrue(monitor.isObservingFinder)
        XCTAssertEqual(
            monitor.currentFinderProcessIdentifier,
            finder.processIdentifier
        )
    }
}
import AppKit
import XCTest

@MainActor
final class BrowserLinkPickerControllerTests: XCTestCase {
    func testPickerWrapsTheDestinationAndClickingBravePrivateCompletes() throws {
        let brave = BrowserApplication(
            applicationURL: URL(fileURLWithPath: "/Applications/Brave Browser.app", isDirectory: true),
            bundleIdentifier: "com.brave.Browser",
            name: "Brave Browser",
            family: .brave,
            privateArguments: ["--incognito"]
        )
        let link = try XCTUnwrap(URL(string: "https://example.com/a/very/long/cleaned/destination?with=a/long/query/value"))
        var selected: [BrowserDestination]?
        let picker = BrowserLinkPickerController(links: [link], applications: [brave]) {
            selected = $0
        }

        let window = try XCTUnwrap(picker.window)
        XCTAssertTrue(window.styleMask.contains(.borderless))
        let contentView = try XCTUnwrap(window.contentView)
        let linkLabel = try XCTUnwrap(textFields(in: contentView).first {
            $0.identifier?.rawValue == "active-link"
        })
        XCTAssertEqual(linkLabel.lineBreakMode, .byCharWrapping)
        XCTAssertGreaterThan(linkLabel.maximumNumberOfLines, 1)
        XCTAssertLessThan(window.frame.height, 300)
        XCTAssertFalse(textFields(in: contentView).contains {
            $0.stringValue.contains("Tracking cleaned and supported redirects expanded offline")
        })
        let browserIcon = try XCTUnwrap(buttons(in: contentView).first {
            $0.identifier?.rawValue == "browser-icon-0"
        })
        XCTAssertGreaterThanOrEqual(browserIcon.frame.width, 76)

        let privateButton = try XCTUnwrap(buttons(in: contentView).first {
            $0.identifier?.rawValue == "browser-destination-1"
        })
        privateButton.performClick(nil)

        let destination = try XCTUnwrap(selected?.first)
        XCTAssertEqual(destination.destination, .privateWindow)
        XCTAssertEqual(destination.launchArguments, ["--incognito"])
    }

    func testPickerCancelsAfterFiveSecondsOfInactivity() async throws {
        let brave = BrowserApplication(
            applicationURL: URL(fileURLWithPath: "/Applications/Brave Browser.app", isDirectory: true),
            bundleIdentifier: "com.brave.Browser",
            name: "Brave Browser",
            family: .brave,
            privateArguments: ["--incognito"]
        )
        let link = try XCTUnwrap(URL(string: "https://example.com/timeout"))
        let timeout = ControlledPickerTimeout()
        var completionWasCalled = false
        var selection: [BrowserDestination]?
        var completionContinuation: CheckedContinuation<Void, Never>?
        let picker = BrowserLinkPickerController(
            links: [link],
            applications: [brave],
            waitForDismissalTimeout: { nanoseconds in
                try await timeout.wait(nanoseconds: nanoseconds)
            }
        ) {
            completionWasCalled = true
            selection = $0
            completionContinuation?.resume()
            completionContinuation = nil
        }

        picker.showWindow(nil)
        let window = try XCTUnwrap(picker.window)
        XCTAssertTrue(window.isVisible)
        let scheduledTimeout = await timeout.waitUntilScheduled()
        XCTAssertEqual(scheduledTimeout, 5_000_000_000)

        timeout.fire()
        await withCheckedContinuation { continuation in
            if completionWasCalled {
                continuation.resume()
            } else {
                completionContinuation = continuation
            }
        }

        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(completionWasCalled)
        XCTAssertNil(selection)
    }

    func testInteractionMonitorIncludesScrollWheelActivity() {
        XCTAssertTrue(BrowserLinkPickerController.interactionEventMask.contains(.scrollWheel))
    }

    func testPanelPlacementStaysNearCursorWithinVisibleFrame() {
        let visibleFrame = NSRect(x: -100, y: -50, width: 1_000, height: 700)
        let panelSize = NSSize(width: 500, height: 300)
        let origin = BrowserLinkPickerController.panelOrigin(
            near: NSPoint(x: -80, y: -30),
            panelSize: panelSize,
            visibleFrame: visibleFrame
        )
        let frame = NSRect(origin: origin, size: panelSize)

        XCTAssertEqual(origin.x, visibleFrame.minX)
        XCTAssertEqual(origin.y, -18)
        XCTAssertGreaterThanOrEqual(frame.minX, visibleFrame.minX)
        XCTAssertLessThanOrEqual(frame.maxX, visibleFrame.maxX)
        XCTAssertGreaterThanOrEqual(frame.minY, visibleFrame.minY)
        XCTAssertLessThanOrEqual(frame.maxY, visibleFrame.maxY)
    }

    func testPanelSizeFitsNarrowCursorDisplayWithManyBrowsers() throws {
        let visibleFrame = NSRect(x: 1_600, y: 0, width: 800, height: 600)
        let link = try XCTUnwrap(URL(string: "https://example.com/destination"))
        let panelSize = BrowserLinkPickerController.panelSize(
            for: [link],
            applicationCount: 8,
            visibleFrame: visibleFrame
        )
        XCTAssertEqual(panelSize.width, 768)
        XCTAssertLessThanOrEqual(panelSize.height, visibleFrame.height - 32)

        let origin = BrowserLinkPickerController.panelOrigin(
            near: NSPoint(x: visibleFrame.maxX - 2, y: visibleFrame.minY + 2),
            panelSize: panelSize,
            visibleFrame: visibleFrame
        )
        let panelFrame = NSRect(origin: origin, size: panelSize)
        XCTAssertGreaterThanOrEqual(panelFrame.minX, visibleFrame.minX)
        XCTAssertLessThanOrEqual(panelFrame.maxX, visibleFrame.maxX)
        XCTAssertGreaterThanOrEqual(panelFrame.minY, visibleFrame.minY)
        XCTAssertLessThanOrEqual(panelFrame.maxY, visibleFrame.maxY)
    }

    private func buttons(in view: NSView) -> [NSButton] {
        var result = (view as? NSButton).map { [$0] } ?? []
        for subview in view.subviews {
            result.append(contentsOf: buttons(in: subview))
        }
        return result
    }

    private func textFields(in view: NSView) -> [NSTextField] {
        var result = (view as? NSTextField).map { [$0] } ?? []
        for subview in view.subviews {
            result.append(contentsOf: textFields(in: subview))
        }
        return result
    }
}

@MainActor
private final class ControlledPickerTimeout {
    private var requestedNanoseconds: UInt64?
    private var requestContinuation: CheckedContinuation<UInt64, Never>?
    private var timeoutContinuation: CheckedContinuation<Void, Never>?

    func wait(nanoseconds: UInt64) async throws {
        requestedNanoseconds = nanoseconds
        requestContinuation?.resume(returning: nanoseconds)
        requestContinuation = nil
        await withCheckedContinuation { continuation in
            timeoutContinuation = continuation
        }
    }

    func waitUntilScheduled() async -> UInt64 {
        if let requestedNanoseconds {
            return requestedNanoseconds
        }
        return await withCheckedContinuation { continuation in
            requestContinuation = continuation
        }
    }

    func fire() {
        guard let timeoutContinuation else { return }
        self.timeoutContinuation = nil
        timeoutContinuation.resume()
    }
}
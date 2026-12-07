import AppKit
import CoreGraphics
import XCTest

@MainActor
final class FinderCutPasteShortcutControllerTests: XCTestCase {
    func testEventTapCallbackRewritesFinderCutAndMoveWithPlatformEvents() async throws {
        _ = NSApplication.shared
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let fileURLs = [
            directory.appendingPathComponent("first.txt"),
            directory.appendingPathComponent("second.txt")
        ]
        for fileURL in fileURLs {
            try Data().write(to: fileURL)
        }

        let xKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "x")))
        let cKeyCode = try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "c"))
        let vKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "v")))
        let pasteboard = NSPasteboard(name: .init("FinderCutPasteController.\(UUID().uuidString)"))
        defer {
            pasteboard.clearContents()
            pasteboard.releaseGlobally()
        }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("baseline", forType: .string))
        let baselineChangeCount = pasteboard.changeCount

        let finderApplication = try XCTUnwrap(
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        )
        let cutStarted = expectation(description: "Finder cut begins through the event tap callback")
        let pasteboardReady = expectation(description: "Native Finder copy matches its selected items")
        var reportedBaseline: Int?
        var readyChangeCount: Int?
        var accessibilityUnavailable = false
        let controller = FinderCutPasteShortcutController(
            onCutStarted: { changeCount in
                reportedBaseline = changeCount
                cutStarted.fulfill()
            },
            onCutPasteboardReady: { changeCount in
                readyChangeCount = changeCount
                pasteboardReady.fulfill()
            },
            onCutCancelled: { _ in },
            onAccessibilityUnavailable: {
                accessibilityUnavailable = true
            },
            onAutomationUnavailable: {},
            pasteboard: pasteboard,
            frontmostApplication: { finderApplication },
            isAccessibilityTrusted: { true },
            focusDispositionReader: { _, _ in .other },
            finderSelectionReader: { _, _ in .selected(Set(fileURLs)) },
            finderAutomationAuthorizationReader: { .allowed }
        )
        defer { controller.stop() }

        let cutDown = try sendKeyEvent(keyCode: xKeyCode, type: .keyDown, to: controller)
        XCTAssertEqual(cutDown.getIntegerValueField(.keyboardEventKeycode), cKeyCode)
        XCTAssertTrue(cutDown.flags.contains(.maskCommand))
        await fulfillment(of: [cutStarted], timeout: 1)
        XCTAssertEqual(reportedBaseline, baselineChangeCount)
        XCTAssertNil(try sendKeyEventResult(
            keyCode: xKeyCode,
            type: .keyDown,
            isRepeat: true,
            to: controller
        ))

        let cutUp = try sendKeyEvent(keyCode: xKeyCode, type: .keyUp, to: controller)
        XCTAssertEqual(cutUp.getIntegerValueField(.keyboardEventKeycode), cKeyCode)

        pasteboard.clearContents()
        let copiedItems = fileURLs.map { fileURL in
            let item = NSPasteboardItem()
            XCTAssertTrue(item.setString(fileURL.absoluteString, forType: .fileURL))
            return item
        }
        XCTAssertTrue(pasteboard.writeObjects(copiedItems))
        await fulfillment(of: [pasteboardReady], timeout: 5)
        XCTAssertEqual(readyChangeCount, pasteboard.changeCount)

        let pasteDown = try sendKeyEvent(keyCode: vKeyCode, type: .keyDown, to: controller)
        XCTAssertEqual(pasteDown.getIntegerValueField(.keyboardEventKeycode), Int64(vKeyCode))
        XCTAssertTrue(pasteDown.flags.contains(.maskCommand))
        XCTAssertTrue(pasteDown.flags.contains(.maskAlternate))
        XCTAssertNil(try sendKeyEventResult(
            keyCode: vKeyCode,
            type: .keyDown,
            isRepeat: true,
            to: controller
        ))

        let pasteUp = try sendKeyEvent(keyCode: vKeyCode, type: .keyUp, to: controller)
        XCTAssertEqual(pasteUp.getIntegerValueField(.keyboardEventKeycode), Int64(vKeyCode))
        XCTAssertTrue(pasteUp.flags.contains(.maskCommand))
        XCTAssertTrue(pasteUp.flags.contains(.maskAlternate))
        XCTAssertFalse(accessibilityUnavailable)
    }

    func testDeniedAccessibilityLeavesFinderCutUnmodified() throws {
        _ = NSApplication.shared
        let pasteboard = NSPasteboard(name: .init("FinderCutPasteDeniedAX.\(UUID().uuidString)"))
        defer {
            pasteboard.clearContents()
            pasteboard.releaseGlobally()
        }
        let finderApplication = try XCTUnwrap(
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        )
        var cutStarted = false
        var accessibilityUnavailable = false
        let controller = FinderCutPasteShortcutController(
            onCutStarted: { _ in cutStarted = true },
            onCutPasteboardReady: { _ in },
            onCutCancelled: { _ in },
            onAccessibilityUnavailable: { accessibilityUnavailable = true },
            onAutomationUnavailable: {},
            pasteboard: pasteboard,
            frontmostApplication: { finderApplication },
            isAccessibilityTrusted: { false }
        )
        defer { controller.stop() }

        let xKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "x")))
        let event = try sendKeyEvent(keyCode: xKeyCode, type: .keyDown, to: controller)
        XCTAssertEqual(event.getIntegerValueField(.keyboardEventKeycode), Int64(xKeyCode))
        XCTAssertFalse(cutStarted)
        XCTAssertTrue(accessibilityUnavailable)
    }

    func testTextEntryFocusKeepsFinderCutAsNativeTextCut() throws {
        _ = NSApplication.shared
        let pasteboard = NSPasteboard(name: .init("FinderCutPasteTextFocus.\(UUID().uuidString)"))
        defer {
            pasteboard.clearContents()
            pasteboard.releaseGlobally()
        }
        let finderApplication = try XCTUnwrap(
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        )
        var cutStarted = false
        let controller = FinderCutPasteShortcutController(
            onCutStarted: { _ in cutStarted = true },
            onCutPasteboardReady: { _ in },
            onCutCancelled: { _ in },
            onAccessibilityUnavailable: {},
            onAutomationUnavailable: {},
            pasteboard: pasteboard,
            frontmostApplication: { finderApplication },
            isAccessibilityTrusted: { true },
            focusDispositionReader: { _, _ in .textEntry }
        )
        defer { controller.stop() }

        let xKeyCode = UInt16(try XCTUnwrap(FinderKeyboardShortcutTranslation.keyCode(for: "x")))
        let event = try sendKeyEvent(keyCode: xKeyCode, type: .keyDown, to: controller)
        XCTAssertEqual(event.getIntegerValueField(.keyboardEventKeycode), Int64(xKeyCode))
        XCTAssertFalse(cutStarted)
    }



    func sendKeyEvent(
        keyCode: UInt16,
        type: CGEventType,
        to controller: FinderCutPasteShortcutController
    ) throws -> CGEvent {
        try XCTUnwrap(sendKeyEventResult(keyCode: keyCode, type: type, to: controller))
    }

    func sendKeyEventResult(
        keyCode: UInt16,
        type: CGEventType,
        isRepeat: Bool = false,
        to controller: FinderCutPasteShortcutController
    ) throws -> CGEvent? {
        let event = try XCTUnwrap(
            CGEvent(
                keyboardEventSource: nil,
                virtualKey: keyCode,
                keyDown: type == .keyDown
            )
        )
        event.flags = .maskCommand
        event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
        let proxy = try XCTUnwrap(OpaquePointer(bitPattern: 1))
        let userInfo = Unmanaged.passUnretained(controller).toOpaque()
        let rewrittenEvent = FinderCutPasteShortcutController.eventTapCallback(
            proxy,
            type,
            event,
            userInfo
        )
        return rewrittenEvent?.takeUnretainedValue()
    }

    func sendMouseDownEvent(to controller: FinderCutPasteShortcutController) throws -> CGEvent {
        let event = try XCTUnwrap(
            CGEvent(
                mouseEventSource: nil,
                mouseType: .leftMouseDown,
                mouseCursorPosition: .zero,
                mouseButton: .left
            )
        )
        let proxy = try XCTUnwrap(OpaquePointer(bitPattern: 1))
        let userInfo = Unmanaged.passUnretained(controller).toOpaque()
        let rewrittenEvent = FinderCutPasteShortcutController.eventTapCallback(
            proxy,
            .leftMouseDown,
            event,
            userInfo
        )
        return try XCTUnwrap(rewrittenEvent?.takeUnretainedValue())
    }

    private func makeTemporaryDirectory() throws -> URL {
        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let directory = repositoryRoot
            .appendingPathComponent("build/test-tmp", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
@MainActor
final class FinderCutPasteSelectionBox {
    var currentSelection: Set<URL>

    init(currentSelection: Set<URL>) {
        self.currentSelection = currentSelection
    }
}
@MainActor
final class FinderCutPasteDestinationBox {
    var currentContext: FinderCutPasteDestinationContext
    private(set) var readCount = 0

    init(currentContext: FinderCutPasteDestinationContext) {
        self.currentContext = currentContext
    }

    func readContext() -> FinderCutPasteDestinationContext {
        readCount += 1
        return currentContext
    }
}
@MainActor
final class FinderCutPasteFocusDispositionBox {
    var currentDisposition: FinderCutPasteShortcutPolicy.FocusDisposition

    init(currentDisposition: FinderCutPasteShortcutPolicy.FocusDisposition) {
        self.currentDisposition = currentDisposition
    }
}

@MainActor
final class FinderCutPasteAccessibilityTrustBox {
    var isTrusted: Bool

    init(isTrusted: Bool) {
        self.isTrusted = isTrusted
    }
}

@MainActor
final class FinderCutPastePostedEventRecorder {
    struct PostedEvent {
        let type: CGEventType
        let flags: CGEventFlags
        let processIdentifier: pid_t
        let isReplay: Bool
    }

    private(set) var events: [PostedEvent] = []

    func record(_ event: CGEvent, processIdentifier: pid_t) {
        events.append(
            PostedEvent(
                type: event.type,
                flags: event.flags,
                processIdentifier: processIdentifier,
                isReplay: FinderCutPastePendingPasteEventQueue.isReplayEvent(event)
            )
        )
    }
}

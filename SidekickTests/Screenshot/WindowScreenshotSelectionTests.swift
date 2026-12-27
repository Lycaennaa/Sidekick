import AppKit
import XCTest

@MainActor
final class WindowScreenshotSelectionTests: XCTestCase {
    private struct PickerHarness {
        let selection: WindowScreenshotSelection.Session
        let panel: NSPanel
        let window: ScreenshotWindow
    }

    func testWindowPickerCSelectsHoveredWindowForCopyOnly() async throws {
        let picker = try makePicker(defaultMode: .saveAndCopy)
        defer { picker.selection.close() }
        let choiceExpectation = expectation(description: "C selects the hovered window")
        let choiceTask = Task { @MainActor in
            let choice = await picker.selection.waitForSelection()
            choiceExpectation.fulfill()
            return choice
        }

        try sendMouseEvent(.mouseMoved, at: picker.window.selectionCenter, in: picker.panel)
        picker.panel.sendEvent(try makeKeyEvent(keyCode: 8, characters: "c", in: picker.panel))

        await fulfillment(of: [choiceExpectation], timeout: 2)
        picker.selection.close()
        let choice = await choiceTask.value
        XCTAssertEqual(choice?.windowID, picker.window.id)
        XCTAssertEqual(choice?.mode, .copy)
    }

    func testWindowPickerReturnAndKeypadEnterSelectSaveAndCopy() async throws {
        for keyCode in [UInt16(36), UInt16(76)] {
            let picker = try makePicker(defaultMode: .copy)
            defer { picker.selection.close() }
            let choiceExpectation = expectation(description: "Enter key selects save and copy")
            let choiceTask = Task { @MainActor in
                let choice = await picker.selection.waitForSelection()
                choiceExpectation.fulfill()
                return choice
            }

            try sendMouseEvent(.mouseMoved, at: picker.window.selectionCenter, in: picker.panel)
            picker.panel.sendEvent(try makeKeyEvent(keyCode: keyCode, characters: "\r", in: picker.panel))

            await fulfillment(of: [choiceExpectation], timeout: 2)
            picker.selection.close()
            let choice = await choiceTask.value
            XCTAssertEqual(choice?.windowID, picker.window.id)
            XCTAssertEqual(choice?.mode, .saveAndCopy)
        }
    }

    func testWindowPickerClickKeepsShortcutDeliveryMode() async throws {
        let picker = try makePicker(defaultMode: .saveAndCopy)
        defer { picker.selection.close() }
        let choiceExpectation = expectation(description: "Click uses the shortcut delivery mode")
        let choiceTask = Task { @MainActor in
            let choice = await picker.selection.waitForSelection()
            choiceExpectation.fulfill()
            return choice
        }

        try sendMouseEvent(.leftMouseDown, at: picker.window.selectionCenter, in: picker.panel)

        await fulfillment(of: [choiceExpectation], timeout: 2)
        picker.selection.close()
        let choice = await choiceTask.value
        XCTAssertEqual(choice?.windowID, picker.window.id)
        XCTAssertEqual(choice?.mode, .saveAndCopy)
    }

    func testWindowPickerEscapeCancelsSelection() async throws {
        let picker = try makePicker(defaultMode: .saveAndCopy)
        defer { picker.selection.close() }
        let choiceExpectation = expectation(description: "Escape cancels selection")
        let choiceTask = Task { @MainActor in
            let choice = await picker.selection.waitForSelection()
            choiceExpectation.fulfill()
            return choice
        }

        picker.panel.sendEvent(try makeKeyEvent(keyCode: 53, characters: "", in: picker.panel))

        await fulfillment(of: [choiceExpectation], timeout: 2)
        let choice = await choiceTask.value
        XCTAssertNil(choice)
        XCTAssertTrue(picker.selection.isCancelled)
    }

    func testWindowPickerReassertsHoverWhenPointerReturnsToSameSurfaceWindow() throws {
        guard let screen = NSScreen.screens.first else {
            throw XCTSkip("No active display is available")
        }
        let screenFrame = screen.frame
        let windowA = ScreenshotWindow(
            id: 123_456,
            title: "Window A",
            applicationName: "Test app",
            frame: CGRect(x: 80, y: 80, width: 160, height: 120),
            screenFrame: screenFrame
        )
        let windowB = ScreenshotWindow(
            id: 123_457,
            title: "Window B",
            applicationName: "Test app",
            frame: CGRect(x: 300, y: 240, width: 160, height: 120),
            screenFrame: screenFrame
        )
        let viewA = WindowScreenshotSelectionView(
            frame: NSRect(origin: .zero, size: screenFrame.size),
            windows: [windowA]
        )
        let viewB = WindowScreenshotSelectionView(
            frame: NSRect(origin: .zero, size: screenFrame.size),
            windows: [windowB]
        )
        let panelA = WindowScreenshotSelectionPanel(
            contentRect: screenFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        let panelB = WindowScreenshotSelectionPanel(
            contentRect: screenFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        defer {
            panelA.orderOut(nil)
            panelB.orderOut(nil)
        }
        panelA.contentView = viewA
        panelB.contentView = viewB
        // This test exists to prove hover is re-delivered when the
        // pointer returns to a surface window; with the panels
        // ordered invisibly the mouseMoved events never reach the
        // views, so the panels stay visible here. The Session-based
        // tests above still exercise the invisible ordering.
        panelA.orderFrontRegardless()
        panelB.orderFrontRegardless()

        var hoveredWindowID: CGWindowID?
        viewA.onHover = { hoveredWindowID = $0 }
        viewB.onHover = { hoveredWindowID = $0 }

        try sendMouseEvent(.mouseMoved, at: windowB.selectionCenter, in: panelB)
        try sendMouseEvent(.mouseMoved, at: windowA.selectionCenter, in: panelA)
        try sendMouseEvent(.mouseMoved, at: windowB.selectionCenter, in: panelB)

        XCTAssertEqual(hoveredWindowID, windowB.id)
    }

    func testWindowPickerRefreshesHoverAfterWindowInventoryUpdate() async throws {
        let picker = try makePicker(defaultMode: .copy)
        defer { picker.selection.close() }
        let updatedWindow = ScreenshotWindow(
            id: 123_457,
            title: "Updated target",
            applicationName: "Test app",
            frame: CGRect(x: 300, y: 240, width: 160, height: 120),
            screenFrame: picker.window.screenFrame
        )
        let pointerLocationOnScreen = picker.panel.convertPoint(toScreen: updatedWindow.selectionCenter)
        picker.selection.update(
            windows: [picker.window, updatedWindow],
            pointerLocationOnScreen: pointerLocationOnScreen
        )

        let choiceExpectation = expectation(description: "C selects the window under the pointer after update")
        let choiceTask = Task { @MainActor in
            let choice = await picker.selection.waitForSelection()
            choiceExpectation.fulfill()
            return choice
        }
        picker.panel.sendEvent(try makeKeyEvent(keyCode: 8, characters: "c", in: picker.panel))

        await fulfillment(of: [choiceExpectation], timeout: 2)
        let choice = await choiceTask.value
        XCTAssertEqual(choice?.windowID, updatedWindow.id)
        XCTAssertEqual(choice?.mode, .copy)
    }

    private func makePicker(defaultMode: ScreenshotCaptureMode) throws -> PickerHarness {
        guard let screen = NSScreen.screens.first else {
            throw XCTSkip("No active display is available")
        }
        let existingWindowNumbers = Set(NSApp.windows.map(\.windowNumber))
        let window = ScreenshotWindow(
            id: 123_456,
            title: "Picker target",
            applicationName: "Test app",
            frame: CGRect(x: 80, y: 80, width: 160, height: 120),
            screenFrame: screen.frame
        )
        let selection = WindowScreenshotSelection.Session(defaultMode: defaultMode)
        selection.update(windows: [window])
        guard let panel = NSApp.windows.first(where: {
            !existingWindowNumbers.contains($0.windowNumber)
                && $0.level == .screenSaver
                && $0.frame == screen.frame
        }) as? NSPanel else {
            selection.close()
            throw XCTSkip("The window picker panel could not be created")
        }
        panel.orderFrontInvisibleInTests(makeKey: true)
        if let contentView = panel.contentView {
            _ = panel.makeFirstResponder(contentView)
        }
        return PickerHarness(selection: selection, panel: panel, window: window)
    }

    private func sendMouseEvent(
        _ type: NSEvent.EventType,
        at point: CGPoint,
        in window: NSWindow
    ) throws {
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: type,
            location: point,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))
        window.sendEvent(event)
    }

    private func makeKeyEvent(
        keyCode: UInt16,
        characters: String,
        in window: NSWindow
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ))
    }
}

private extension ScreenshotWindow {
    var selectionCenter: CGPoint {
        CGPoint(x: selectionFrame.midX, y: selectionFrame.midY)
    }
}

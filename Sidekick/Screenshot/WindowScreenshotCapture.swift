import AppKit
import CoreGraphics
import ScreenCaptureKit

@MainActor
private final class WindowScreenshotCaptureSession {
    private var captureWindowsByID: [CGWindowID: SCWindow]

    init() {
        captureWindowsByID = [:]
    }

    init(captureWindowsByID: sending [CGWindowID: SCWindow]) {
        self.captureWindowsByID = captureWindowsByID
    }

    func retainWindows(withIDs windowIDs: Set<CGWindowID>) {
        captureWindowsByID = captureWindowsByID.filter { windowIDs.contains($0.key) }
    }

    func capture(windowID: CGWindowID, showsCursor: Bool) async throws -> CGImage {
        guard let window = captureWindowsByID[windowID] else {
            throw WindowCaptureError.windowUnavailable
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        configuration.captureResolution = .best
        configuration.showsCursor = showsCursor
        configuration.ignoreShadowsSingleWindow = true
        let scale = captureScale(for: window.frame)
        let outputWidth = (window.frame.width * scale).rounded()
        let outputHeight = (window.frame.height * scale).rounded()
        guard outputWidth.isFinite, outputHeight.isFinite,
              outputWidth >= 1, outputHeight >= 1,
              outputWidth < CGFloat(Int.max), outputHeight < CGFloat(Int.max) else {
            throw WindowCaptureError.captureFailed
        }
        configuration.width = Int(outputWidth)
        configuration.height = Int(outputHeight)
        return try await withCheckedThrowingContinuation { continuation in
            SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: configuration,
                completionHandler: { image, error in
                    if let image {
                        continuation.resume(returning: image)
                    } else if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(throwing: WindowCaptureError.captureFailed)
                    }
                }
            )
        }
    }

    private func captureScale(for windowFrame: CGRect) -> CGFloat {
        NSScreen.screens.compactMap { screen -> CGFloat? in
            guard let displayID = screen.screenshotDisplayID else { return nil }
            let displayBounds = CGDisplayBounds(displayID)
            return displayBounds.intersects(windowFrame) ? screen.backingScaleFactor : nil
        }.max() ?? 1
    }
}

@MainActor
struct WindowScreenshotInventory {
    let windows: [ScreenshotWindow]
    fileprivate let captureSession: WindowScreenshotCaptureSession

    init() {
        windows = []
        captureSession = WindowScreenshotCaptureSession()
    }

    fileprivate init(windows: [ScreenshotWindow], captureSession: WindowScreenshotCaptureSession) {
        self.windows = windows
        self.captureSession = captureSession
    }
}

nonisolated enum WindowScreenshotCapture {
    private static let ignoredSystemBundleIDs = ScreenshotWindowCandidate.ignoredSystemBundleIDs

    private struct DisplayGeometry {
        let quartzBounds: CGRect
        let screenFrame: CGRect
    }

    @MainActor
    static func windows() async throws -> WindowScreenshotInventory {
        let snapshot = try await captureSnapshot()
        // Display geometries are read on the main thread only for the
        // NSScreen walk; everything else (candidate filtering, CGWindowList
        // occlusion, visibility subtraction) is pure and runs off-main.
        let displays = displayGeometries()
        let filtered = await Task.detached(priority: .userInitiated) {
            Self.filterWindows(snapshot.windows, displays: displays)
        }.value
        snapshot.captureSession.retainWindows(withIDs: filtered.visibleCandidateIDs)
        return WindowScreenshotInventory(
            windows: filtered.visibleWindows,
            captureSession: snapshot.captureSession
        )
    }

    nonisolated private struct FilteredWindows {
        let visibleWindows: [ScreenshotWindow]
        let visibleCandidateIDs: Set<CGWindowID>
    }

    private nonisolated static func filterWindows(
        _ descriptors: [ScreenshotWindowDescriptor],
        displays: [DisplayGeometry]
    ) -> FilteredWindows {
        let selectableWindows = selectableScreenCaptureWindows(in: descriptors)
        let selectableIDs = Set(selectableWindows.map(\.id))
        // When CGWindowList fails, occlusion is unknown rather than
        // "everything occluded": degrade to the full display frame
        // (see ScreenshotWindow.onDisplay's nil fallback) instead of
        // presenting an empty picker.
        let occlusionWindows = occlusionWindowsFromCoreGraphics(descriptors)
        let visibleRegionsByWindowID: [CGWindowID: [CGRect]]? = occlusionWindows.map {
            ScreenshotWindowVisibility.visibleRegionsByWindowID(
                frontToBack: $0,
                selectableIDs: selectableIDs,
                displayBounds: displays.map(\.quartzBounds)
            )
        }
        let visibleWindowOrder: [CGWindowID]? = occlusionWindows.map { windows in
            windows.filter { visibleRegionsByWindowID?[$0.id] != nil }.map(\.id)
        }
        let candidates = selectableWindows.flatMap { window in
            let visibleRegions = visibleRegionsByWindowID.map { $0[window.id] ?? [] }
            return makeScreenshotWindows(
                from: window,
                visibleQuartzRegions: visibleRegions,
                displays: displays
            )
        }
        let candidateOrder = ScreenshotWindowVisibility.orderedCandidateIDs(
            candidateIDs: selectableWindows.map(\.id),
            frontToBackWindowIDs: visibleWindowOrder
        )
        let visibleCandidateIDs = Set(candidateOrder)
        let rankByWindowID = Dictionary(
            uniqueKeysWithValues: candidateOrder.enumerated().map { ($0.element, $0.offset) }
        )
        let visibleWindows = candidates
            .filter { visibleCandidateIDs.contains($0.id) }
            .sorted {
                rankByWindowID[$0.id, default: .max] < rankByWindowID[$1.id, default: .max]
            }
        return FilteredWindows(
            visibleWindows: visibleWindows,
            visibleCandidateIDs: visibleCandidateIDs
        )
    }

    private nonisolated static func captureSnapshot() async throws -> (
        windows: [ScreenshotWindowDescriptor],
        captureSession: WindowScreenshotCaptureSession
    ) {
        let content = try await SCShareableContent.excludingDesktopWindows(
            true,
            onScreenWindowsOnly: true
        )
        let shareableWindows = content.windows
        let descriptors = shareableWindows.map { window in
            let owningApplication = window.owningApplication
            return ScreenshotWindowDescriptor(
                id: window.windowID,
                title: window.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                applicationName: owningApplication?.applicationName ?? "",
                frame: window.frame,
                bundleIdentifier: owningApplication?.bundleIdentifier,
                isOnScreen: window.isOnScreen,
                hasOwningApplication: owningApplication != nil,
                windowLayer: window.windowLayer
            )
        }
        let captureWindowsByID = Dictionary(
            uniqueKeysWithValues: shareableWindows.map { ($0.windowID, $0) }
        )
        let captureSession = await WindowScreenshotCaptureSession(
            captureWindowsByID: captureWindowsByID
        )
        return (descriptors, captureSession)
    }

    private nonisolated static func selectableScreenCaptureWindows(
        in windows: [ScreenshotWindowDescriptor]
    ) -> [ScreenshotWindowDescriptor] {
        windows.filter { window in
            let bundleID = window.bundleIdentifier
            return ScreenshotWindowCandidate(
                frame: window.frame,
                isOnScreen: window.isOnScreen,
                title: window.title,
                appName: window.applicationName,
                bundleID: bundleID,
                hasOwningApplication: window.hasOwningApplication,
                windowLayer: window.windowLayer,
                isOwnAppWindow: bundleID == Bundle.main.bundleIdentifier
            ).isSelectable
        }
    }

    @MainActor
    private static func displayGeometries() -> [DisplayGeometry] {
        NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[
                NSDeviceDescriptionKey("NSScreenNumber")
            ] as? NSNumber else {
                return nil
            }
            return DisplayGeometry(
                quartzBounds: CGDisplayBounds(CGDirectDisplayID(number.uint32Value)),
                screenFrame: screen.frame
            )
        }
    }

    private nonisolated static func makeScreenshotWindows(
        from window: ScreenshotWindowDescriptor,
        visibleQuartzRegions: [CGRect]?,
        displays: [DisplayGeometry]
    ) -> [ScreenshotWindow] {
        displays.compactMap { display in
            ScreenshotWindow.onDisplay(
                window,
                displayBounds: display.quartzBounds,
                screenFrame: display.screenFrame,
                visibleQuartzRegions: visibleQuartzRegions
            )
        }
    }

    private nonisolated static func occlusionWindowsFromCoreGraphics(
        _ shareableWindows: [ScreenshotWindowDescriptor]
    ) -> [ScreenshotWindowOcclusion]? {
        var bundleIDs: [CGWindowID: String] = [:]
        var expectedIDs = Set<CGWindowID>()
        bundleIDs.reserveCapacity(shareableWindows.count)
        expectedIDs.reserveCapacity(shareableWindows.count)
        for window in shareableWindows {
            let bundleID = window.bundleIdentifier
            if let bundleID, ignoredSystemBundleIDs.contains(bundleID) { continue }
            expectedIDs.insert(window.id)
            if let bundleID { bundleIDs[window.id] = bundleID }
        }
        let windowInfo = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]]
        guard let windowInfo else { return nil }
        let occlusionWindows = windowInfo.compactMap { info -> ScreenshotWindowOcclusion? in
            guard let number = info[kCGWindowNumber as String] as? NSNumber else { return nil }
            let id = CGWindowID(number.uint32Value)
            guard expectedIDs.contains(id) else { return nil }
            return occlusionWindow(from: info, bundleIdentifier: bundleIDs[id])
        }
        return occlusionWindows
    }

    nonisolated static func occlusionWindow(
        from info: [String: Any],
        bundleIdentifier: String?
    ) -> ScreenshotWindowOcclusion? {
        // Transparent picker panels still have a Core Graphics window alpha of 1.
        // They intercept input, but must never hide the application windows beneath them.
        let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
        let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue
        if ownerPID == ProcessInfo.processInfo.processIdentifier,
           layer == Int(CGWindowLevelForKey(.screenSaverWindow)) {
            return nil
        }
        guard let number = info[kCGWindowNumber as String] as? NSNumber,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
              let alpha = info[kCGWindowAlpha as String] as? NSNumber else {
            return nil
        }
        return ScreenshotWindowOcclusion(
            id: CGWindowID(number.uint32Value),
            frame: frame,
            alpha: CGFloat(alpha.doubleValue),
            bundleIdentifier: bundleIdentifier,
            windowLayer: layer ?? Int(CGWindowLevelForKey(.normalWindow))
        )
    }

    @MainActor
    static func capture(
        windowID: CGWindowID,
        from inventory: WindowScreenshotInventory,
        showsCursor: Bool
    ) async throws -> CGImage {
        try await inventory.captureSession.capture(
            windowID: windowID,
            showsCursor: showsCursor
        )
    }
}

enum WindowCaptureError: Error {
    case windowUnavailable
    case captureFailed
}

@MainActor
enum WindowScreenshotSelection {
    struct Choice {
        let windowID: CGWindowID
        let mode: ScreenshotCaptureMode
    }

    private struct Surface {
        let screenFrame: CGRect
        let panel: WindowScreenshotSelectionPanel
        let view: WindowScreenshotSelectionView
    }

    private enum Outcome {
        case waiting
        case selected
        case cancelled
    }

    @MainActor
    final class Session {
        private let choices: AsyncStream<Choice?>
        private let continuation: AsyncStream<Choice?>.Continuation
        private var surfaces: [Surface] = []
        private var hoveredWindowID: CGWindowID?
        private var outcome: Outcome = .waiting
        private var isClosed = false
        var isCancelled: Bool {
            if case .cancelled = outcome { return true }
            return false
        }

        init(defaultMode: ScreenshotCaptureMode = .saveAndCopy) {
            let (choices, continuation) = AsyncStream<Choice?>.makeStream(
                bufferingPolicy: .bufferingNewest(1)
            )
            self.choices = choices
            self.continuation = continuation
            let surfaces = NSScreen.screens.map { screen -> Surface in
                let screenFrame = screen.frame
                let panel = WindowScreenshotSelectionPanel(
                    contentRect: screenFrame,
                    styleMask: [.borderless, .nonactivatingPanel],
                    backing: .buffered,
                    defer: false
                )
                panel.level = .screenSaver
                panel.backgroundColor = .clear
                panel.isOpaque = false
                panel.hasShadow = false
                panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                panel.acceptsMouseMovedEvents = true
                let view = WindowScreenshotSelectionView(
                    frame: NSRect(origin: .zero, size: screenFrame.size),
                    windows: []
                )
                view.onSelect = { [weak self] windowID in
                    self?.select(windowID: windowID, mode: defaultMode)
                }
                view.onHover = { [weak self] in self?.hoveredWindowID = $0 }
                view.onCopyHoveredWindow = { [weak self] in self?.selectHoveredWindow(mode: .copy) }
                view.onSaveHoveredWindow = { [weak self] in self?.selectHoveredWindow(mode: .saveAndCopy) }
                view.onCancel = { [weak self] in self?.cancel() }
                panel.contentView = view
                panel.orderFrontInvisibleInTests()
                return Surface(screenFrame: screenFrame, panel: panel, view: view)
            }
            self.surfaces = surfaces

            // Activation is unconditional: the test host is not the
            // active app, so `makeKeyAndOrderFront` alone cannot make
            // the first panel key, and tests drive the picker with
            // sendEvent. The host itself does no feature work under
            // SIDEKICK_TEST_MODE; the helper below only stops the
            // panel painting in test mode.
            NSApp.activate(ignoringOtherApps: true)
            if let firstPanel = surfaces.first?.panel {
                firstPanel.orderFrontInvisibleInTests(makeKey: true)
            }
        }

        func update(
            windows: [ScreenshotWindow],
            pointerLocationOnScreen: CGPoint = NSEvent.mouseLocation
        ) {
            let windowsByScreen = Dictionary(grouping: windows, by: \.screenFrame)
            var hoveredWindowIDAtPointer: CGWindowID?
            for surface in surfaces {
                let screenWindows = windowsByScreen[surface.screenFrame] ?? []
                let panelLocation = surface.panel.convertPoint(fromScreen: pointerLocationOnScreen)
                let viewLocation = surface.view.convert(panelLocation, from: nil)
                if let windowID = surface.view.updateWindows(
                    screenWindows,
                    searching: false,
                    pointerLocation: viewLocation
                ) {
                    hoveredWindowIDAtPointer = windowID
                }
            }
            hoveredWindowID = hoveredWindowIDAtPointer
        }

        func waitForSelection() async -> Choice? {
            await withTaskCancellationHandler {
                for await choice in choices { return choice }
                return nil
            } onCancel: {
                continuation.yield(nil)
            }
        }

        func close() {
            guard !isClosed else { return }
            isClosed = true
            continuation.finish()
            surfaces.forEach { surface in
                surface.view.onSelect = nil
                surface.view.onHover = nil
                surface.view.onCopyHoveredWindow = nil
                surface.view.onSaveHoveredWindow = nil
                surface.view.onCancel = nil
                surface.panel.orderOut(nil)
            }
        }

        private func selectHoveredWindow(mode: ScreenshotCaptureMode) {
            guard let hoveredWindowID else { return }
            select(windowID: hoveredWindowID, mode: mode)
        }

        private func select(windowID: CGWindowID, mode: ScreenshotCaptureMode) {
            guard !isClosed, case .waiting = outcome else { return }
            outcome = .selected
            continuation.yield(Choice(windowID: windowID, mode: mode))
        }

        private func cancel() {
            guard !isClosed, case .waiting = outcome else { return }
            outcome = .cancelled
            continuation.yield(nil)
            close()
        }
    }
}

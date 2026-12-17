import AppKit

@MainActor
final class TextSelectionEventMonitor {
    struct Handlers {
        let onSelectionGesture: @MainActor (TextSelectionGesture) -> Void
        let onDismissalInput: @MainActor (_ isKeyDown: Bool, _ isEscape: Bool, _ pointerLocation: CGPoint?) -> Void
        let onScrollDismissal: @MainActor (_ deltaX: CGFloat, _ deltaY: CGFloat) -> Void
        let onWorkspaceChange: @MainActor () -> Void
    }

    private static let globalMouseMask: NSEvent.EventTypeMask = [
        .leftMouseDown,
        .leftMouseDragged,
        .leftMouseUp
    ]
    private static let globalDismissalMask: NSEvent.EventTypeMask = [
        .rightMouseDown,
        .otherMouseDown,
        .keyDown,
        .scrollWheel
    ]
    private static let localDismissalMask: NSEvent.EventTypeMask = [
        .leftMouseDown,
        .rightMouseDown,
        .otherMouseDown,
        .keyDown
    ]

    private let handlers: Handlers
    private var gestureTracker = TextSelectionGestureTracker()
    private var globalMouseMonitor: Any?
    private var globalDismissalMonitor: Any?
    private var localDismissalMonitor: Any?
    private var workspaceObservers: [NSObjectProtocol] = []

    init(handlers: Handlers) {
        self.handlers = handlers
    }

    func startIfNeeded() {
        guard globalMouseMonitor == nil else { return }

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: Self.globalMouseMask
        ) { [weak self] event in
            let type = event.type
            let location = event.window == nil ? event.locationInWindow : NSEvent.mouseLocation
            let clickCount = event.clickCount
            let modifiers = event.modifierFlags
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleGlobalMouseEvent(
                        type: type,
                        location: location,
                        clickCount: clickCount,
                        modifiers: modifiers
                    )
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleGlobalMouseEvent(
                        type: type,
                        location: location,
                        clickCount: clickCount,
                        modifiers: modifiers
                    )
                }
            }
        }
        globalDismissalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: Self.globalDismissalMask
        ) { [weak self] event in
            self?.forwardGlobalDismissalEvent(event)
        }
        localDismissalMonitor = NSEvent.addLocalMonitorForEvents(
            matching: Self.localDismissalMask
        ) { [weak self] event in
            let isKeyDown = event.type == .keyDown
            let isEscape = isKeyDown && event.keyCode == 53
            self?.dispatchOnMainActor { monitor in
                monitor.handlers.onDismissalInput(isKeyDown, isEscape, nil)
            }
            return event
        }
        installWorkspaceObservers()
    }

    func stop() {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let globalDismissalMonitor {
            NSEvent.removeMonitor(globalDismissalMonitor)
            self.globalDismissalMonitor = nil
        }
        if let localDismissalMonitor {
            NSEvent.removeMonitor(localDismissalMonitor)
            self.localDismissalMonitor = nil
        }
        let notificationCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            notificationCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()
        gestureTracker.reset()
    }

    private func installWorkspaceObservers() {
        guard workspaceObservers.isEmpty else { return }
        let notificationCenter = NSWorkspace.shared.notificationCenter
        let names: [NSNotification.Name] = [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didDeactivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification
        ]
        workspaceObservers = names.map { name in
            notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handlers.onWorkspaceChange()
                }
            }
        }
    }

    private func forwardGlobalDismissalEvent(_ event: NSEvent) {
        if event.type == .scrollWheel {
            let deltaX = event.scrollingDeltaX
            let deltaY = event.scrollingDeltaY
            dispatchOnMainActor { monitor in
                monitor.handlers.onScrollDismissal(deltaX, deltaY)
            }
            return
        }
        let isKeyDown = event.type == .keyDown
        let isEscape = isKeyDown && event.keyCode == 53
        dispatchOnMainActor { monitor in
            monitor.handlers.onDismissalInput(isKeyDown, isEscape, nil)
        }
    }

    private nonisolated func dispatchOnMainActor(_ action: @escaping @MainActor (TextSelectionEventMonitor) -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                action(self)
            }
        } else {
            Task { @MainActor [weak self] in
                guard let self else { return }
                action(self)
            }
        }
    }

    private func handleGlobalMouseEvent(
        type: NSEvent.EventType,
        location: CGPoint,
        clickCount: Int,
        modifiers: NSEvent.ModifierFlags
    ) {
        switch type {
        case .leftMouseDown:
            gestureTracker.mouseDown(at: location, clickCount: clickCount, modifiers: modifiers)
            handlers.onDismissalInput(false, false, location)
        case .leftMouseDragged:
            gestureTracker.mouseDragged(to: location)
        case .leftMouseUp:
            guard let gesture = gestureTracker.mouseUp(
                at: location,
                clickCount: clickCount,
                modifiers: modifiers
            ) else {
                return
            }
            handlers.onSelectionGesture(gesture)
        default:
            break
        }
    }
}

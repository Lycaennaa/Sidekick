import AppKit
import ApplicationServices
import Carbon.HIToolbox
@preconcurrency import CoreGraphics
import Foundation

@MainActor
private final class FinderCutPasteSessionState {
    var isActive = true
}

/// Owns the event tap and translates Finder shortcuts into transaction decisions.
@MainActor
final class FinderCutPasteShortcutController {
    private struct KeyUpRewrite {
        let sourceKeyCode: Int64
        let destinationKeyCode: Int64?
        let flagsToAdd: CGEventFlags
    }

    private static let finderBundleIdentifier = "com.apple.finder"
    static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        // The event tap source runs on the main run loop, so the borrowed CGEvent is
        // consumed synchronously on MainActor and never crosses to another executor.
        let controller = Unmanaged<FinderCutPasteShortcutController>
            .fromOpaque(userInfo)
            .takeUnretainedValue()
        return MainActor.assumeIsolated {
            controller.handleEvent(type: type, event: event)
        }
    }

    private let onAccessibilityUnavailable: () -> Void
    private let frontmostApplication: @MainActor () -> NSRunningApplication?
    private let isAccessibilityTrusted: @MainActor () -> Bool
    private let focusDispositionReader: @MainActor (pid_t?, inout FinderAccessibilityMessageBudget) -> FinderCutPasteShortcutPolicy.FocusDisposition
    private let transaction: FinderCutPasteTransactionCoordinator
    private let sessionState: FinderCutPasteSessionState
    private let workspaceNotificationCenter = NSWorkspace.shared.notificationCenter

    private var workspaceObservers: [NSObjectProtocol] = []
    private var eventTap: CFMachPort?
    private var eventTapSource: CFRunLoopSource?
    private var eventTapEnabled = false
    private var accessibilityPromptRequested = false
    private var accessibilityMessagePresented = false
    private var accessibilityTrustTimer: Timer?
    private var lastAccessibilityTrustState: Bool?
    private var keyUpRewrite: KeyUpRewrite?

    init(
        onCutStarted: @escaping (Int) -> Void,
        onCutPasteboardReady: @escaping (Int) -> Void,
        onCutCancelled: @escaping (Int) -> Void,
        onAccessibilityUnavailable: @escaping () -> Void,
        onAutomationUnavailable: @escaping () -> Void,
        onCutSelectionLimitExceeded: @escaping () -> Void = {},
        pasteboard: NSPasteboard = .general,
        frontmostApplication: @escaping @MainActor () -> NSRunningApplication? = {
            NSWorkspace.shared.frontmostApplication
        },
        isAccessibilityTrusted: @escaping @MainActor () -> Bool = {
            AXIsProcessTrusted()
        },
        focusDispositionReader: (@MainActor (pid_t?, inout FinderAccessibilityMessageBudget) -> FinderCutPasteShortcutPolicy.FocusDisposition)? = nil,
        finderSelectionReader: (@MainActor (pid_t?, inout FinderAccessibilityMessageBudget) -> FinderCutPasteSelectionReader.Result)? = nil,
        destinationContextReader: (@MainActor (pid_t?, inout FinderAccessibilityMessageBudget) -> FinderCutPasteDestinationContext?)? = nil,
        finderAutomationAuthorizationReader: (@Sendable () async -> FinderCutPasteSelectionReader.AuthorizationStatus)? = nil,
        pendingPasteEventPoster: FinderCutPastePendingPasteEventQueue.EventPoster? = nil
    ) {
        let sessionState = FinderCutPasteSessionState()
        let finderApplicationReader = frontmostApplication
        let finderBundleIdentifier = Self.finderBundleIdentifier
        self.onAccessibilityUnavailable = onAccessibilityUnavailable
        self.frontmostApplication = frontmostApplication
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.focusDispositionReader = focusDispositionReader ?? { processIdentifier, budget in
            FinderFocusDispositionReader.read(for: processIdentifier, budget: &budget)
        }
        self.sessionState = sessionState
        self.transaction = FinderCutPasteTransactionCoordinator(
            onCutStarted: onCutStarted,
            onCutPasteboardReady: onCutPasteboardReady,
            onCutCancelled: onCutCancelled,
            onCutSelectionLimitExceeded: onCutSelectionLimitExceeded,
            onAutomationUnavailable: onAutomationUnavailable,
            pasteboard: pasteboard,
            frontmostProcessIdentifier: {
                finderApplicationReader()?.processIdentifier
            },
            isFinderFrontmost: {
                sessionState.isActive
                    && finderApplicationReader()?.bundleIdentifier == finderBundleIdentifier
            },
            isAccessibilityTrusted: isAccessibilityTrusted,
            finderSelectionReader: finderSelectionReader ?? { processIdentifier, budget in
                FinderCutPasteSelectionReader.readSelectionSynchronously(
                    processIdentifier: processIdentifier,
                    budget: &budget
                )
            },
            destinationContextReader: destinationContextReader ?? { processIdentifier, budget in
                FinderCutPasteDestinationContextReader.read(for: processIdentifier, budget: &budget)
            },
            focusDispositionReader: self.focusDispositionReader,
            finderAutomationAuthorizationReader: finderAutomationAuthorizationReader
                ?? { await FinderCutPasteSelectionReader.requestAuthorization() },
            pendingPasteEventPoster: pendingPasteEventPoster
        )
    }

    func start() {
        guard workspaceObservers.isEmpty else { return }
        workspaceObservers = [
            workspaceNotificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshApplicationState()
                }
            },
            workspaceNotificationCenter.addObserver(
                forName: NSWorkspace.sessionDidResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.sessionState.isActive = false
                    self?.deactivateEventTap()
                }
            },
            workspaceNotificationCenter.addObserver(
                forName: NSWorkspace.sessionDidBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.sessionState.isActive = true
                    self?.refreshApplicationState()
                }
            }
        ]
        lastAccessibilityTrustState = isAccessibilityTrusted()
        startAccessibilityTrustPolling()
        refreshApplicationState()
    }

    func stop() {
        stopAccessibilityTrustPolling()
        lastAccessibilityTrustState = nil
        workspaceObservers.forEach(workspaceNotificationCenter.removeObserver)
        workspaceObservers.removeAll()
        transaction.clearCutIntent()
        keyUpRewrite = nil
        stopEventTap()
    }

    private var isFinderFrontmost: Bool {
        sessionState.isActive
            && frontmostApplication()?.bundleIdentifier == Self.finderBundleIdentifier
    }

    private func startAccessibilityTrustPolling() {
        guard accessibilityTrustTimer == nil else { return }
        makeAccessibilityTrustTimer()
    }

    // Trust is almost never revoked mid-session, so once trusted, poll
    // slowly; while untrusted, keep the 1s cadence so granting permission
    // takes effect promptly. Restarted on state flips in pollAccessibilityTrust.
    private func makeAccessibilityTrustTimer() {
        let interval: TimeInterval = lastAccessibilityTrustState == true ? 10 : 1
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollAccessibilityTrust()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        accessibilityTrustTimer = timer
    }

    private func stopAccessibilityTrustPolling() {
        accessibilityTrustTimer?.invalidate()
        accessibilityTrustTimer = nil
    }
    private func pollAccessibilityTrust() {
        guard accessibilityTrustTimer != nil else { return }
        let isTrusted = isAccessibilityTrusted()
        guard isTrusted != lastAccessibilityTrustState else { return }
        lastAccessibilityTrustState = isTrusted
        stopAccessibilityTrustPolling()
        startAccessibilityTrustPolling()
        refreshApplicationState()
    }

    private func refreshApplicationState() {
        guard isFinderFrontmost else {
            if transaction.isWaitingForFinderCopy {
                transaction.clearCutIntent()
            } else {
                refreshCutIntent(isFinderActive: false)
            }
            transaction.cancelPendingPasteEvents()
            transaction.discardResolvedPasteEvents()
            setEventTapEnabled(false)
            keyUpRewrite = nil
            return
        }

        refreshCutIntent(isFinderActive: true)
        guard isAccessibilityTrusted() else {
            clearCutIntentPreservingNativePastes()
            requestAccessibilityIfNeeded()
            if keyUpRewrite == nil {
                setEventTapEnabled(false)
            }
            return
        }

        accessibilityMessagePresented = false
        if eventTap == nil {
            installEventTap()
        } else {
            setEventTapEnabled(true)
        }
    }

    private func requestAccessibilityIfNeeded() {
        if !accessibilityPromptRequested {
            accessibilityPromptRequested = true
            let promptKey = "AXTrustedCheckOptionPrompt"
            _ = AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
        }
        presentAccessibilityMessageIfNeeded()
    }

    private func presentAccessibilityMessageIfNeeded() {
        guard !accessibilityMessagePresented else { return }
        accessibilityMessagePresented = true
        onAccessibilityUnavailable()
    }

    private func installEventTap() {
        // The tap source runs on the main run loop, so its callback may enter MainActor.assumeIsolated.
        let eventMask = (CGEventMask(1) << CGEventType.keyDown.rawValue)
            | (CGEventMask(1) << CGEventType.keyUp.rawValue)
            | (CGEventMask(1) << CGEventType.leftMouseDown.rawValue)
            | (CGEventMask(1) << CGEventType.rightMouseDown.rawValue)
            | (CGEventMask(1) << CGEventType.otherMouseDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: Self.eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            presentAccessibilityMessageIfNeeded()
            return
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            presentAccessibilityMessageIfNeeded()
            return
        }

        eventTap = tap
        eventTapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        setEventTapEnabled(true)
    }

    private func stopEventTap() {
        setEventTapEnabled(false)
        if let eventTapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), eventTapSource, .commonModes)
            self.eventTapSource = nil
        }
        if let eventTap {
            CFMachPortInvalidate(eventTap)
            self.eventTap = nil
        }
    }

    func deactivateEventTap() {
        transaction.cancelPendingPasteEvents()
        if transaction.isWaitingForFinderCopy {
            transaction.clearCutIntent()
        } else {
            refreshCutIntent(isFinderActive: false)
        }
        transaction.discardResolvedPasteEvents()
        setEventTapEnabled(false)
        keyUpRewrite = nil
    }

    private func setEventTapEnabled(_ enabled: Bool) {
        guard let eventTap, eventTapEnabled != enabled else { return }
        CGEvent.tapEnable(tap: eventTap, enable: enabled)
        eventTapEnabled = enabled
    }

    private func refreshCutIntent(isFinderActive: Bool) {
        var accessibilityBudget = FinderAccessibilityMessageBudget()
        transaction.refreshCutIntent(
            isFinderActive: isFinderActive,
            accessibilityBudget: &accessibilityBudget
        )
    }

    private func clearCutIntentPreservingNativePastes() {
        var accessibilityBudget = FinderAccessibilityMessageBudget()
        let processIdentifier = isFinderFrontmost
            ? frontmostApplication()?.processIdentifier
            : nil
        transaction.clearCutIntentPreservingNativePastes(
            processIdentifier: processIdentifier,
            accessibilityBudget: &accessibilityBudget
        )
    }

}
private extension FinderCutPasteShortcutController {
    private func applyKeyUpRewrite(to event: CGEvent, keyCode: Int64) {
        guard let keyUpRewrite, keyCode == keyUpRewrite.sourceKeyCode else { return }
        if let destinationKeyCode = keyUpRewrite.destinationKeyCode {
            event.setIntegerValueField(.keyboardEventKeycode, value: destinationKeyCode)
        }
        event.flags = event.flags.union(keyUpRewrite.flagsToAdd)
        self.keyUpRewrite = nil
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if FinderCutPastePendingPasteEventQueue.isReplayEvent(event) {
            return Unmanaged.passUnretained(event)
        }

        let isMouseDown = type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown
        updatePendingPasteDestinationContext(type: type, event: event)
        if isMouseDown {
            return handleMouseDown(event)
        }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            return handleTapDisabledEvent(event)
        }
        if type == .keyUp {
            return handleKeyUp(event)
        }

        guard type == .keyDown, isFinderFrontmost else {
            return Unmanaged.passUnretained(event)
        }
        return handleFinderKeyDown(event)
    }

    private func updatePendingPasteDestinationContext(type: CGEventType, event: CGEvent) {
        guard transaction.hasPendingPastes, type == .keyDown else { return }
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let isQueuedPasteRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            && transaction.suppressesRepeat(for: keyCode)
        if !isQueuedPasteRepeat {
            transaction.noteDestinationContextMayHaveChanged()
        }
        if !isAccessibilityTrusted(), !isFinderFrontmost {
            clearCutIntentPreservingNativePastes()
        }
    }

    private func handleMouseDown(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        if transaction.hasPendingPastes {
            transaction.noteDestinationContextMayHaveChanged()
        }
        if !isAccessibilityTrusted() {
            clearCutIntentPreservingNativePastes()
            if keyUpRewrite == nil {
                setEventTapEnabled(false)
            }
            presentAccessibilityMessageIfNeeded()
        }
        return Unmanaged.passUnretained(event)
    }

    private func handleTapDisabledEvent(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        // The system disabled the tap (timeout, or user input). Re-enable
        // directly here: `setEventTapEnabled` is a no-op while the flag still
        // claims the tap is enabled, which is exactly the stuck state a
        // timeout-disable leaves behind. If we cannot re-enable now, mark
        // the flag honestly so the next `refreshApplicationState` actually
        // calls `CGEvent.tapEnable` instead of believing the tap is on.
        if isFinderFrontmost, isAccessibilityTrusted(), let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: true)
            eventTapEnabled = true
        } else {
            eventTapEnabled = false
        }
        return Unmanaged.passUnretained(event)
    }

    private func handleKeyUp(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        if !isAccessibilityTrusted() {
            if transaction.hasPendingPastes {
                clearCutIntentPreservingNativePastes()
            }
            applyKeyUpRewrite(to: event, keyCode: keyCode)
            if keyUpRewrite == nil {
                setEventTapEnabled(false)
            }
            presentAccessibilityMessageIfNeeded()
            return Unmanaged.passUnretained(event)
        }

        var accessibilityBudget = FinderAccessibilityMessageBudget()
        let processIdentifier = transaction.hasPendingPasteKeyUp(for: keyCode)
            ? frontmostApplication()?.processIdentifier
            : nil
        let focusDisposition = processIdentifier.map {
            focusDispositionReader($0, &accessibilityBudget)
        } ?? .unknown
        if transaction.captureKeyUp(
            event: event,
            keyCode: keyCode,
            processIdentifier: processIdentifier,
            isFinderItemFocus: focusDisposition == .other,
            accessibilityBudget: &accessibilityBudget
        ) {
            return nil
        }
        applyKeyUpRewrite(to: event, keyCode: keyCode)
        return Unmanaged.passUnretained(event)
    }

    private func handleFinderKeyDown(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard isAccessibilityTrusted() else {
            return handleUntrustedFinderKeyDown(event)
        }
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            return handleRepeatedFinderKeyDown(keyCode: keyCode, event: event)
        }
        return handleInitialFinderKeyDown(event, keyCode: keyCode)
    }

    private func handleUntrustedFinderKeyDown(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let shouldSuppressRepeat = isRepeat
            && (
                transaction.suppressesRepeat(for: keyCode)
                    || keyUpRewrite?.sourceKeyCode == keyCode
            )
        clearCutIntentPreservingNativePastes()
        if keyUpRewrite == nil {
            setEventTapEnabled(false)
        }
        presentAccessibilityMessageIfNeeded()
        return shouldSuppressRepeat ? nil : Unmanaged.passUnretained(event)
    }

    private func handleRepeatedFinderKeyDown(keyCode: Int64, event: CGEvent) -> Unmanaged<CGEvent>? {
        if transaction.suppressesRepeat(for: keyCode) {
            return nil
        }
        return keyUpRewrite?.sourceKeyCode == keyCode
            ? nil
            : Unmanaged.passUnretained(event)
    }
    private func handleInitialFinderKeyDown(
        _ event: CGEvent,
        keyCode: Int64
    ) -> Unmanaged<CGEvent>? {
        var accessibilityBudget = FinderAccessibilityMessageBudget()
        let commandOnly = event.flags.contains(.maskCommand)
            && event.flags.intersection([.maskAlternate, .maskShift, .maskControl]).isEmpty
        let shortcutKey = FinderKeyboardShortcutTranslation.shortcutKey(for: event)
        // Fast path: a keyDown that cannot be a Finder cut/paste shortcut must
        // not pay Accessibility work inside the event tap. focusDisposition
        // returns `.other` for `.other` keys anyway, and handleShortcut
        // pass-throughs non-command keys without any side effect, so skipping
        // the AX focus read here only changes nothing observable for those
        // keys while keeping the tap callback cheap (and avoiding a tap
        // timeout that would freeze clicks system-wide).
        guard commandOnly, shortcutKey != .other else {
            return Unmanaged.passUnretained(event)
        }
        transaction.refreshCutIntent(isFinderActive: true, accessibilityBudget: &accessibilityBudget)
        let processIdentifier = frontmostApplication()?.processIdentifier
        let focus = focusDisposition(
            for: shortcutKey,
            processIdentifier: processIdentifier,
            accessibilityBudget: &accessibilityBudget
        )
        let copyKeyCode = shortcutKey == .cut && commandOnly && focus == .other
            ? FinderKeyboardShortcutTranslation.keyCode(for: "c")
            : nil
        if shouldPassThroughCutShortcut(
            shortcutKey: shortcutKey,
            commandOnly: commandOnly,
            focus: focus,
            copyKeyCode: copyKeyCode
        ) {
            return Unmanaged.passUnretained(event)
        }

        if isPendingPasteShortcut(shortcutKey: shortcutKey, commandOnly: commandOnly, focus: focus) {
            guard let processIdentifier,
                  transaction.capturePendingPaste(
                    event: event,
                    processIdentifier: processIdentifier,
                    accessibilityBudget: &accessibilityBudget
                  ) else {
                // The current ⌘V was not consumed; leave older queued pastes to resolve safely.
                return Unmanaged.passUnretained(event)
            }
            return nil
        }

        let rewrite = transaction.handleShortcut(
            key: shortcutKey,
            commandOnly: commandOnly,
            focus: focus,
            processIdentifier: processIdentifier,
            accessibilityBudget: &accessibilityBudget
        )
        return applyShortcutRewrite(
            rewrite,
            to: event,
            keyCode: keyCode,
            copyKeyCode: copyKeyCode
        )
    }

    private func focusDisposition(
        for shortcutKey: FinderCutPasteShortcutPolicy.ShortcutKey,
        processIdentifier: pid_t?,
        accessibilityBudget: inout FinderAccessibilityMessageBudget
    ) -> FinderCutPasteShortcutPolicy.FocusDisposition {
        if shortcutKey == .cut || shortcutKey == .paste {
            return focusDispositionReader(processIdentifier, &accessibilityBudget)
        }
        return .other
    }

    private func shouldPassThroughCutShortcut(
        shortcutKey: FinderCutPasteShortcutPolicy.ShortcutKey,
        commandOnly: Bool,
        focus: FinderCutPasteShortcutPolicy.FocusDisposition,
        copyKeyCode: Int64?
    ) -> Bool {
        shortcutKey == .cut && commandOnly && focus == .other && copyKeyCode == nil
    }

    private func isPendingPasteShortcut(
        shortcutKey: FinderCutPasteShortcutPolicy.ShortcutKey,
        commandOnly: Bool,
        focus: FinderCutPasteShortcutPolicy.FocusDisposition
    ) -> Bool {
        shortcutKey == .paste
            && commandOnly
            && focus == .other
            && transaction.isWaitingForFinderCopy
    }

    private func applyShortcutRewrite(
        _ rewrite: FinderCutPasteShortcutPolicy.Rewrite,
        to event: CGEvent,
        keyCode: Int64,
        copyKeyCode: Int64?
    ) -> Unmanaged<CGEvent>? {
        switch rewrite {
        case .passThrough:
            return Unmanaged.passUnretained(event)
        case .copy:
            let destinationKeyCode = copyKeyCode ?? keyCode
            event.setIntegerValueField(.keyboardEventKeycode, value: destinationKeyCode)
            keyUpRewrite = KeyUpRewrite(
                sourceKeyCode: keyCode,
                destinationKeyCode: destinationKeyCode,
                flagsToAdd: []
            )
            return Unmanaged.passUnretained(event)
        case .move:
            event.flags = event.flags.union(.maskAlternate)
            keyUpRewrite = KeyUpRewrite(
                sourceKeyCode: keyCode,
                destinationKeyCode: nil,
                flagsToAdd: .maskAlternate
            )
            return Unmanaged.passUnretained(event)
        }
    }
}

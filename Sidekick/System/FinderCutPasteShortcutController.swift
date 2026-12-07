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
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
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
        if transaction.hasPendingPastes, type == .keyDown {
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
        if isMouseDown {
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
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if isFinderFrontmost, isAccessibilityTrusted(), let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
                eventTapEnabled = true
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .keyUp {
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

        guard type == .keyDown, isFinderFrontmost else {
            return Unmanaged.passUnretained(event)
        }
        guard isAccessibilityTrusted() else {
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

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            if transaction.suppressesRepeat(for: keyCode) { return nil }
            return keyUpRewrite?.sourceKeyCode == keyCode ? nil : Unmanaged.passUnretained(event)
        }

        var accessibilityBudget = FinderAccessibilityMessageBudget()
        transaction.refreshCutIntent(isFinderActive: true, accessibilityBudget: &accessibilityBudget)
        let commandOnly = event.flags.contains(.maskCommand)
            && event.flags.intersection([.maskAlternate, .maskShift, .maskControl]).isEmpty
        let shortcutKey = FinderKeyboardShortcutTranslation.shortcutKey(for: event)
        let processIdentifier = frontmostApplication()?.processIdentifier
        let focus: FinderCutPasteShortcutPolicy.FocusDisposition
        if shortcutKey == .cut || shortcutKey == .paste {
            focus = focusDispositionReader(processIdentifier, &accessibilityBudget)
        } else {
            focus = .other
        }
        let copyKeyCode = shortcutKey == .cut && commandOnly && focus == .other
            ? FinderKeyboardShortcutTranslation.keyCode(for: "c")
            : nil
        if shortcutKey == .cut, commandOnly, focus == .other, copyKeyCode == nil {
            return Unmanaged.passUnretained(event)
        }

        if shortcutKey == .paste,
           commandOnly,
           focus == .other,
           transaction.isWaitingForFinderCopy {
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

import AppKit
import Foundation

@MainActor
final class FinderCutPasteTransactionCoordinator {
    private let onCutStarted: (Int) -> Void
    private let onCutPasteboardReady: (Int) -> Void
    private let onCutCancelled: (Int) -> Void
    private let onCutSelectionLimitExceeded: () -> Void
    private let onAutomationUnavailable: () -> Void
    private let pasteboard: NSPasteboard
    private let frontmostProcessIdentifier: @MainActor () -> pid_t?
    private let isFinderFrontmost: @MainActor () -> Bool
    private let isAccessibilityTrusted: @MainActor () -> Bool
    private let finderSelectionReader: @MainActor (pid_t?, inout FinderAccessibilityMessageBudget) -> FinderCutPasteSelectionReader.Result
    private let destinationContextReader: @MainActor (pid_t?, inout FinderAccessibilityMessageBudget) -> FinderCutPasteDestinationContext?
    private let focusDispositionReader: @MainActor (pid_t?, inout FinderAccessibilityMessageBudget) -> FinderCutPasteShortcutPolicy.FocusDisposition
    private let finderAutomationAuthorizationReader: @Sendable () async -> FinderCutPasteSelectionReader.AuthorizationStatus
    private let pendingPasteEvents: FinderCutPastePendingPasteEventQueue

    private var shortcutPolicy = FinderCutPasteShortcutPolicy()
    private var copyConfirmationTimer: Timer?
    private var pasteboardValidationTask: Task<Void, Never>?
    private var pasteboardValidationTaskToken: UInt64?
    private var pasteboardValidationChangeCount: Int?
    private var cutSelectionCapture: FinderCutPasteSelectionReader.CutCapture?
    private var pasteboardValidationGeneration: UInt64 = 0

    init(
        onCutStarted: @escaping (Int) -> Void,
        onCutPasteboardReady: @escaping (Int) -> Void,
        onCutCancelled: @escaping (Int) -> Void,
        onCutSelectionLimitExceeded: @escaping () -> Void,
        onAutomationUnavailable: @escaping () -> Void,
        pasteboard: NSPasteboard,
        frontmostProcessIdentifier: @escaping @MainActor () -> pid_t?,
        isFinderFrontmost: @escaping @MainActor () -> Bool,
        isAccessibilityTrusted: @escaping @MainActor () -> Bool,
        finderSelectionReader: @escaping @MainActor (pid_t?, inout FinderAccessibilityMessageBudget) -> FinderCutPasteSelectionReader.Result,
        destinationContextReader: @escaping @MainActor (pid_t?, inout FinderAccessibilityMessageBudget) -> FinderCutPasteDestinationContext?,
        focusDispositionReader: @escaping @MainActor (pid_t?, inout FinderAccessibilityMessageBudget) -> FinderCutPasteShortcutPolicy.FocusDisposition,
        finderAutomationAuthorizationReader: @escaping @Sendable () async -> FinderCutPasteSelectionReader.AuthorizationStatus,
        pendingPasteEventPoster: FinderCutPastePendingPasteEventQueue.EventPoster?
    ) {
        self.onCutStarted = onCutStarted
        self.onCutPasteboardReady = onCutPasteboardReady
        self.onCutCancelled = onCutCancelled
        self.onCutSelectionLimitExceeded = onCutSelectionLimitExceeded
        self.onAutomationUnavailable = onAutomationUnavailable
        self.pasteboard = pasteboard
        self.frontmostProcessIdentifier = frontmostProcessIdentifier
        self.isFinderFrontmost = isFinderFrontmost
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.finderSelectionReader = finderSelectionReader
        self.destinationContextReader = destinationContextReader
        self.focusDispositionReader = focusDispositionReader
        self.finderAutomationAuthorizationReader = finderAutomationAuthorizationReader
        self.pendingPasteEvents = FinderCutPastePendingPasteEventQueue(eventPoster: pendingPasteEventPoster)
    }

    var hasPendingCut: Bool {
        shortcutPolicy.hasPendingCut
    }

    var isWaitingForFinderCopy: Bool {
        shortcutPolicy.isWaitingForFinderCopy
    }

    var hasPendingPastes: Bool {
        pendingPasteEvents.hasPendingPastes
    }

    func hasPendingPasteKeyUp(for keyCode: Int64) -> Bool {
        pendingPasteEvents.hasUncapturedKeyUp(for: keyCode)
    }

    func noteDestinationContextMayHaveChanged() {
        pendingPasteEvents.noteDestinationContextMayHaveChanged()
    }

    func capturePendingPaste(
        event: CGEvent,
        processIdentifier: pid_t,
        accessibilityBudget: inout FinderAccessibilityMessageBudget
    ) -> Bool {
        guard shortcutPolicy.isWaitingForFinderCopy,
              let destinationContext = destinationContextReader(processIdentifier, &accessibilityBudget) else {
            return false
        }
        guard pendingPasteEvents.captureKeyDown(
            event: event,
            processIdentifier: processIdentifier,
            destinationContext: destinationContext
        ) else {
            pendingPasteEvents.resolveAll(
                as: .copy,
                currentDestinationContext: destinationContext,
                processIdentifier: processIdentifier
            )
            clearCutIntent()
            return false
        }
        return true
    }

    func captureKeyUp(
        event: CGEvent,
        keyCode: Int64,
        processIdentifier: pid_t?,
        isFinderItemFocus: Bool,
        accessibilityBudget: inout FinderAccessibilityMessageBudget
    ) -> Bool {
        guard pendingPasteEvents.hasUncapturedKeyUp(for: keyCode) else { return false }
        let destinationContext = destinationContextReader(processIdentifier, &accessibilityBudget)
        let result = pendingPasteEvents.captureKeyUp(
            event: event,
            keyCode: keyCode,
            currentProcessIdentifier: processIdentifier,
            currentDestinationContext: destinationContext,
            isFinderItemFocus: isFinderItemFocus
        )
        switch result {
        case .dispatched(.move):
            _ = shortcutPolicy.consumeDeferredMoveReservation()
        case .cancelled(.move):
            shortcutPolicy.releaseDeferredMoveReservation()
        default:
            break
        }
        return result != .notCaptured
    }

    func suppressesRepeat(for keyCode: Int64) -> Bool {
        pendingPasteEvents.suppressesRepeat(for: keyCode)
    }

    func cancelPendingPasteEvents() {
        pendingPasteEvents.cancelAll()
        shortcutPolicy.releaseDeferredMoveReservation()
    }

    func discardResolvedPasteEvents() {
        pendingPasteEvents.discardResolvedEvents()
    }

    func refreshCutIntent(
        isFinderActive: Bool,
        accessibilityBudget: inout FinderAccessibilityMessageBudget
    ) {
        guard shortcutPolicy.hasPendingCut else { return }
        let changeCount = pasteboard.changeCount
        let isWaitingForCopy = shortcutPolicy.isWaitingForFinderCopy
        let containsOnlyFileURLs = !isWaitingForCopy
            && shortcutPolicy.needsFileURLValidation(for: changeCount)
            ? pasteboardContainsOnlyFileURLs()
            : nil
        let observation = shortcutPolicy.observePasteboard(
            changeCount: changeCount,
            finderIsActive: isFinderActive,
            containsOnlyFileURLs: containsOnlyFileURLs,
            matchesFinderSelection: nil,
            now: ProcessInfo.processInfo.systemUptime
        )
        let processIdentifier: pid_t?
        let destinationContext: FinderCutPasteDestinationContext?
        if pendingPasteEvents.hasPendingPastes, case .cancelledWaiting = observation {
            processIdentifier = frontmostProcessIdentifier()
            destinationContext = destinationContextReader(processIdentifier, &accessibilityBudget)
        } else {
            processIdentifier = nil
            destinationContext = nil
        }
        handlePasteboardObservation(
            observation,
            currentDestinationContext: destinationContext,
            processIdentifier: processIdentifier
        )
        if shortcutPolicy.isWaitingForFinderCopy,
           shortcutPolicy.needsFileURLValidation(for: changeCount) {
            startPasteboardValidation(changeCount: changeCount)
        }
    }

    func handleShortcut(
        key: FinderCutPasteShortcutPolicy.ShortcutKey,
        commandOnly: Bool,
        focus: FinderCutPasteShortcutPolicy.FocusDisposition,
        processIdentifier: pid_t?,
        accessibilityBudget: inout FinderAccessibilityMessageBudget
    ) -> FinderCutPasteShortcutPolicy.Rewrite {
        let rewrite = shortcutPolicy.handleShortcut(
            key: key,
            commandOnly: commandOnly,
            focus: focus,
            pasteboardChangeCount: pasteboard.changeCount,
            pasteboardContainsOnlyFileURLs: key == .paste
                && focus == .other
                && pasteboardContainsOnlyFileURLs(),
            now: ProcessInfo.processInfo.systemUptime
        )
        switch rewrite {
        case let .passThrough(cancelledBaselineChangeCount):
            if cancelledBaselineChangeCount != nil || key == .copy {
                resolvePendingPasteEvents(
                    as: .copy,
                    processIdentifier: processIdentifier,
                    accessibilityBudget: &accessibilityBudget
                )
            }
            if let cancelledBaselineChangeCount {
                onCutCancelled(cancelledBaselineChangeCount)
                stopCopyConfirmationTimer()
                clearCutSelectionCapture()
            }
        case let .copy(cancelledBaselineChangeCount, baselineChangeCount):
            resolvePendingPasteEvents(
                as: .copy,
                processIdentifier: processIdentifier,
                accessibilityBudget: &accessibilityBudget
            )
            if let cancelledBaselineChangeCount {
                onCutCancelled(cancelledBaselineChangeCount)
            }
            invalidatePasteboardValidation()
            clearCutSelectionCapture()
            cutSelectionCapture = FinderCutPasteSelectionReader.captureCut(
                processIdentifier: processIdentifier,
                accessibilityBudget: &accessibilityBudget,
                selectionReader: finderSelectionReader,
                authorizationReader: finderAutomationAuthorizationReader
            )
            onCutStarted(baselineChangeCount)
            startCopyConfirmationTimer()
        case .move:
            clearCutSelectionCapture()
            stopCopyConfirmationTimer()
        }
        return rewrite
    }

    func clearCutIntent() {
        pendingPasteEvents.cancelAll()
        if let baselineChangeCount = shortcutPolicy.clear() {
            onCutCancelled(baselineChangeCount)
        }
        invalidatePasteboardValidation()
        clearCutSelectionCapture()
        stopCopyConfirmationTimer()
    }

    func clearCutIntentPreservingNativePastes(
        processIdentifier: pid_t?,
        accessibilityBudget: inout FinderAccessibilityMessageBudget
    ) {
        if pendingPasteEvents.hasPendingPastes,
           isFinderFrontmost(),
           let processIdentifier {
            if isAccessibilityTrusted() {
                let isFinderItemFocus = focusDispositionReader(processIdentifier, &accessibilityBudget) == .other
                let currentDestinationContext = destinationContextReader(processIdentifier, &accessibilityBudget)
                pendingPasteEvents.resolveAllAsNativeCopies(
                    currentDestinationContext: currentDestinationContext,
                    processIdentifier: processIdentifier,
                    isFinderItemFocus: isFinderItemFocus
                )
            } else {
                pendingPasteEvents.resolveAllAsNativeCopiesAtCapturedDestinationIfUnchanged(
                    processIdentifier: processIdentifier
                )
            }
        } else {
            pendingPasteEvents.resolveAllAsNativeCopies(
                currentDestinationContext: nil,
                processIdentifier: nil,
                isFinderItemFocus: false
            )
        }
        clearCutIntent()
    }

    private func startCopyConfirmationTimer() {
        guard copyConfirmationTimer == nil else { return }
        let timer = Timer(timeInterval: 0.025, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // Probe the frontmost app every tick: a frontmost
                // switch with no pasteboard change would otherwise
                // keep a stale activation for the whole confirmation
                // window. The probe is cheap and the timer only runs
                // while a cut is being confirmed.
                let finderActive = self.isFinderFrontmost()
                var accessibilityBudget = FinderAccessibilityMessageBudget()
                self.refreshCutIntent(
                    isFinderActive: finderActive,
                    accessibilityBudget: &accessibilityBudget
                )
                if !self.shortcutPolicy.isWaitingForFinderCopy {
                    self.stopCopyConfirmationTimer()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        copyConfirmationTimer = timer
    }

    private func stopCopyConfirmationTimer() {
        copyConfirmationTimer?.invalidate()
        copyConfirmationTimer = nil
    }

    private func startPasteboardValidation(changeCount: Int) {
        if pasteboardValidationTask != nil {
            if pasteboardValidationChangeCount != changeCount {
                invalidatePasteboardValidation()
            }
            return
        }

        pasteboardValidationGeneration &+= 1
        let token = pasteboardValidationGeneration
        pasteboardValidationTaskToken = token
        pasteboardValidationChangeCount = changeCount
        let pasteboard = self.pasteboard
        let cutCapture = cutSelectionCapture
        pasteboardValidationTask = Task { @MainActor [weak self] in
            let validation = await FinderCutPasteSelectionReader.validate(
                pasteboard: pasteboard,
                expectedChangeCount: changeCount,
                capture: cutCapture
            )
            guard let self else { return }
            guard self.pasteboardValidationTaskToken == token else { return }

            let generationMatches = self.pasteboardValidationGeneration == token
            let isTaskCancelled = Task.isCancelled
            let isTrusted = self.isAccessibilityTrusted()
            let isWaitingForCopy = self.shortcutPolicy.isWaitingForFinderCopy
            let pasteboardMatches = self.pasteboard.changeCount == changeCount
            let finderIsActive = self.isFinderFrontmost()
            guard generationMatches,
                  !isTaskCancelled,
                  isTrusted,
                  isWaitingForCopy,
                  pasteboardMatches,
                  finderIsActive else {
                self.pasteboardValidationTask = nil
                self.pasteboardValidationTaskToken = nil
                self.pasteboardValidationChangeCount = nil
                if generationMatches, !isTrusted {
                    var accessibilityBudget = FinderAccessibilityMessageBudget()
                    self.clearCutIntentPreservingNativePastes(
                        processIdentifier: self.frontmostProcessIdentifier(),
                        accessibilityBudget: &accessibilityBudget
                    )
                } else if generationMatches {
                    var accessibilityBudget = FinderAccessibilityMessageBudget()
                    self.refreshCutIntent(
                        isFinderActive: finderIsActive,
                        accessibilityBudget: &accessibilityBudget
                    )
                }
                return
            }

            self.pasteboardValidationTask = nil
            self.pasteboardValidationTaskToken = nil
            self.pasteboardValidationChangeCount = nil
            if validation == .automationUnavailable {
                self.onAutomationUnavailable()
            } else if validation == .selectionLimitExceeded {
                self.onCutSelectionLimitExceeded()
            }
            let observation = self.shortcutPolicy.observePasteboard(
                changeCount: changeCount,
                finderIsActive: true,
                containsOnlyFileURLs: nil,
                matchesFinderSelection: validation == .matchesSelection,
                now: ProcessInfo.processInfo.systemUptime
            )
            let processIdentifier: pid_t?
            let destinationContext: FinderCutPasteDestinationContext?
            if self.pendingPasteEvents.hasPendingPastes {
                var accessibilityBudget = FinderAccessibilityMessageBudget()
                processIdentifier = self.frontmostProcessIdentifier()
                destinationContext = self.destinationContextReader(processIdentifier, &accessibilityBudget)
            } else {
                processIdentifier = nil
                destinationContext = nil
            }
            self.handlePasteboardObservation(
                observation,
                currentDestinationContext: destinationContext,
                processIdentifier: processIdentifier
            )
        }
    }

    private func handlePasteboardObservation(
        _ observation: FinderCutPasteShortcutPolicy.PasteboardObservation,
        currentDestinationContext: FinderCutPasteDestinationContext? = nil,
        processIdentifier: pid_t? = nil
    ) {
        switch observation {
        case .noPendingCut, .waitingForCopy, .stillReady:
            return
        case let .becameReady(changeCount):
            if pendingPasteEvents.hasPendingPastes {
                let hasMatchingPaste = processIdentifier.flatMap { processIdentifier in
                    currentDestinationContext.map { destinationContext in
                        pendingPasteEvents.hasPendingPaste(
                            for: processIdentifier,
                            at: destinationContext
                        )
                    }
                } == true
                let reservedMove = hasMatchingPaste
                    && shortcutPolicy.reserveReadyCutForDeferredMove(changeCount: changeCount)
                let resolution = pendingPasteEvents.resolveAfterValidation(
                    currentDestinationContext: currentDestinationContext,
                    processIdentifier: processIdentifier,
                    moveFirstMatchingPaste: reservedMove
                )
                switch resolution {
                case .noMove:
                    if reservedMove {
                        shortcutPolicy.releaseDeferredMoveReservation()
                    }
                case .awaitingKeyUp:
                    break
                case .dispatchedMove:
                    _ = shortcutPolicy.consumeDeferredMoveReservation()
                }
            }
            stopCopyConfirmationTimer()
            onCutPasteboardReady(changeCount)
        case let .cancelledWaiting(baselineChangeCount):
            if pendingPasteEvents.hasPendingPastes {
                pendingPasteEvents.resolveAll(
                    as: .copy,
                    currentDestinationContext: currentDestinationContext,
                    processIdentifier: processIdentifier
                )
            }
            invalidatePasteboardValidation()
            stopCopyConfirmationTimer()
            onCutCancelled(baselineChangeCount)
            clearCutSelectionCapture()
        case .invalidatedReady:
            pendingPasteEvents.cancelAll()
            stopCopyConfirmationTimer()
            clearCutSelectionCapture()
        }
    }

    private func resolvePendingPasteEvents(
        as decision: FinderCutPastePendingPasteEventQueue.Decision,
        processIdentifier: pid_t?,
        accessibilityBudget: inout FinderAccessibilityMessageBudget
    ) {
        guard pendingPasteEvents.hasPendingPastes else { return }
        let destinationContext = destinationContextReader(processIdentifier, &accessibilityBudget)
        pendingPasteEvents.resolveAll(
            as: decision,
            currentDestinationContext: destinationContext,
            processIdentifier: processIdentifier
        )
    }

    private func invalidatePasteboardValidation() {
        pasteboardValidationGeneration &+= 1
        pasteboardValidationTask?.cancel()
    }

    private func clearCutSelectionCapture() {
        cutSelectionCapture?.cancelAuthorization()
        cutSelectionCapture = nil
    }

    private func pasteboardContainsOnlyFileURLs() -> Bool {
        guard let items = pasteboard.pasteboardItems, !items.isEmpty else { return false }
        return items.allSatisfy { $0.types.contains(.fileURL) }
    }
}

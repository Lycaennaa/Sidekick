import CoreGraphics
import Foundation

struct FinderCutPasteDestinationContext: Equatable, Sendable {
    let windowURL: URL
    let focusedItemURL: URL?
}

@MainActor
final class FinderCutPastePendingPasteEventQueue {
    enum Decision: Equatable {
        case copy
        case move
        case cancel
    }
    enum KeyUpCaptureResult: Equatable {
        case notCaptured
        case captured
        case dispatched(Decision)
        case cancelled(Decision?)
    }

    enum ValidationResolution: Equatable {
        case noMove
        case awaitingKeyUp
        case dispatchedMove
    }

    typealias EventPoster = @MainActor (CGEvent, pid_t) -> Void

    private struct PendingPaste {
        let processIdentifier: pid_t
        let destinationContext: FinderCutPasteDestinationContext
        let keyCode: Int64
        let keyDown: CGEvent
        var keyUp: CGEvent?
        var keyUpWasCaptured = false
        var destinationContextIsUnchanged = true
        var decision: Decision?
    }

    static let maximumPendingPasteCount = 16
    private static let replayEventMarker: Int64 = 0x534B435554

    private let eventPoster: EventPoster
    private var pendingPastes: [PendingPaste] = []

    init(eventPoster: EventPoster? = nil) {
        self.eventPoster = eventPoster ?? Self.postToApplication
    }

    var hasPendingPastes: Bool {
        !pendingPastes.isEmpty
    }

    func hasPendingPaste(
        for processIdentifier: pid_t,
        at destinationContext: FinderCutPasteDestinationContext
    ) -> Bool {
        pendingPastes.contains {
            $0.decision == nil
                && $0.processIdentifier == processIdentifier
                && $0.destinationContext == destinationContext
        }
    }

    func captureKeyDown(
        event: CGEvent,
        processIdentifier: pid_t,
        destinationContext: FinderCutPasteDestinationContext
    ) -> Bool {
        guard pendingPastes.count < Self.maximumPendingPasteCount,
              let keyDown = event.copy() else {
            return false
        }
        pendingPastes.append(
            PendingPaste(
                processIdentifier: processIdentifier,
                destinationContext: destinationContext,
                keyCode: event.getIntegerValueField(.keyboardEventKeycode),
                keyDown: keyDown
            )
        )
        return true
    }

    func noteDestinationContextMayHaveChanged() {
        for index in pendingPastes.indices {
            pendingPastes[index].destinationContextIsUnchanged = false
        }
    }

    func captureKeyUp(
        event: CGEvent,
        keyCode: Int64,
        currentProcessIdentifier: pid_t?,
        currentDestinationContext: FinderCutPasteDestinationContext?,
        isFinderItemFocus: Bool
    ) -> KeyUpCaptureResult {
        guard let index = pendingPastes.lastIndex(where: {
            $0.keyCode == keyCode && !$0.keyUpWasCaptured
        }), let keyUp = event.copy() else {
            return .notCaptured
        }

        let paste = pendingPastes[index]
        pendingPastes[index].keyUpWasCaptured = true
        pendingPastes[index].keyUp = keyUp
        if !isFinderItemFocus
            || paste.processIdentifier != currentProcessIdentifier
            || paste.destinationContext != currentDestinationContext {
            pendingPastes[index].decision = .cancel
            pendingPastes.remove(at: index)
            return .cancelled(paste.decision)
        }
        if let decision = paste.decision {
            if decision != .cancel {
                dispatch(paste.keyDown, to: paste.processIdentifier, as: decision)
                dispatch(keyUp, to: paste.processIdentifier, as: decision)
            }
            pendingPastes.remove(at: index)
            return decision == .cancel ? .cancelled(decision) : .dispatched(decision)
        }
        return .captured
    }

    func hasUncapturedKeyUp(for keyCode: Int64) -> Bool {
        pendingPastes.contains { $0.keyCode == keyCode && !$0.keyUpWasCaptured }
    }

    func suppressesRepeat(for keyCode: Int64) -> Bool {
        pendingPastes.contains { $0.keyCode == keyCode && ($0.decision == nil || !$0.keyUpWasCaptured) }
    }

    func resolveAll(
        as decision: Decision,
        currentDestinationContext: FinderCutPasteDestinationContext?,
        processIdentifier: pid_t?
    ) {
        for index in pendingPastes.indices where pendingPastes[index].decision == nil {
            let paste = pendingPastes[index]
            guard let currentDestinationContext,
                  let processIdentifier,
                  paste.processIdentifier == processIdentifier,
                  paste.destinationContext == currentDestinationContext else {
                pendingPastes[index].decision = .cancel
                continue
            }

            pendingPastes[index].decision = decision
            if decision != .cancel, let keyUp = paste.keyUp {
                dispatch(paste.keyDown, to: paste.processIdentifier, as: decision)
                dispatch(keyUp, to: paste.processIdentifier, as: decision)
            }
        }
        removeResolvedPastesWithCapturedKeyUp()
    }

    func resolveAfterValidation(
        currentDestinationContext: FinderCutPasteDestinationContext?,
        processIdentifier: pid_t?,
        moveFirstMatchingPaste: Bool
    ) -> ValidationResolution {
        var hasReservedMove = false
        var didDispatchMove = false
        for index in pendingPastes.indices where pendingPastes[index].decision == nil {
            let paste = pendingPastes[index]
            guard let currentDestinationContext,
                  let processIdentifier,
                  paste.processIdentifier == processIdentifier,
                  paste.destinationContext == currentDestinationContext else {
                pendingPastes[index].decision = .cancel
                continue
            }

            let decision: Decision = moveFirstMatchingPaste && !hasReservedMove ? .move : .copy
            pendingPastes[index].decision = decision
            if decision == .move { hasReservedMove = true }
            if let keyUp = paste.keyUp {
                dispatch(paste.keyDown, to: paste.processIdentifier, as: decision)
                dispatch(keyUp, to: paste.processIdentifier, as: decision)
                if decision == .move { didDispatchMove = true }
            }
        }
        removeResolvedPastesWithCapturedKeyUp()
        if didDispatchMove { return .dispatchedMove }
        return hasReservedMove ? .awaitingKeyUp : .noMove
    }

    func resolveAllAsNativeCopies(
        currentDestinationContext: FinderCutPasteDestinationContext?,
        processIdentifier: pid_t?,
        isFinderItemFocus: Bool
    ) {
        resolveAllAsNativeCopies { paste in
            isFinderItemFocus
                && paste.processIdentifier == processIdentifier
                && paste.destinationContext == currentDestinationContext
        }
    }

    func resolveAllAsNativeCopiesAtCapturedDestinationIfUnchanged(
        processIdentifier: pid_t?
    ) {
        resolveAllAsNativeCopies { paste in
            guard let processIdentifier else { return false }
            return paste.processIdentifier == processIdentifier
                && paste.destinationContextIsUnchanged
        }
    }

    private func resolveAllAsNativeCopies(where shouldReplay: (PendingPaste) -> Bool) {
        let pastesToReplay = pendingPastes
        pendingPastes.removeAll()
        for paste in pastesToReplay where paste.decision != .cancel && shouldReplay(paste) {
            dispatch(paste.keyDown, to: paste.processIdentifier, as: .copy)
            if let keyUp = paste.keyUp {
                dispatch(keyUp, to: paste.processIdentifier, as: .copy)
            }
        }
    }

    func cancelAll() {
        for index in pendingPastes.indices {
            pendingPastes[index].decision = .cancel
        }
        removeResolvedPastesWithCapturedKeyUp()
    }

    func discardResolvedEvents() {
        pendingPastes.removeAll { $0.decision != nil }
    }

    static func isReplayEvent(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == replayEventMarker
    }

    private func removeResolvedPastesWithCapturedKeyUp() {
        pendingPastes.removeAll { $0.decision != nil && $0.keyUpWasCaptured }
    }

    private func dispatch(_ event: CGEvent, to processIdentifier: pid_t, as decision: Decision) {
        guard decision != .cancel, let replay = event.copy() else { return }
        var flags = replay.flags
        switch decision {
        case .copy:
            flags.remove(.maskAlternate)
        case .move:
            flags.insert(.maskAlternate)
        case .cancel:
            return
        }
        replay.flags = flags
        replay.setIntegerValueField(.eventSourceUserData, value: Self.replayEventMarker)
        eventPoster(replay, processIdentifier)
    }


    private static func postToApplication(_ event: CGEvent, processIdentifier: pid_t) {
        event.postToPid(processIdentifier)
    }
}
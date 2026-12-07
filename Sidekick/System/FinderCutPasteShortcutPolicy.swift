import Foundation

struct FinderCutPasteShortcutPolicy {
    enum FocusDisposition: Equatable {
        case textEntry
        case other
        case unknown
    }

    enum ShortcutKey: Equatable {
        case copy
        case cut
        case paste
        case other
    }

    enum Rewrite: Equatable {
        case passThrough(cancelledBaselineChangeCount: Int?)
        case copy(cancelledBaselineChangeCount: Int?, baselineChangeCount: Int)
        case move
    }

    enum PasteboardObservation: Equatable {
        case noPendingCut
        case waitingForCopy
        case becameReady(changeCount: Int)
        case stillReady
        case cancelledWaiting(baselineChangeCount: Int)
        case invalidatedReady
    }

    private enum CutIntent {
        case waitingForFinderCopy(baselineChangeCount: Int, expiresAt: TimeInterval)
        case readyForFinderMove(pasteboardChangeCount: Int)
    }

    private static let copyConfirmationWindow: TimeInterval = 2
    private var cutIntent: CutIntent?
    private var deferredMoveReservationChangeCount: Int?

    var hasPendingCut: Bool {
        cutIntent != nil
    }

    var isWaitingForFinderCopy: Bool {
        if case .waitingForFinderCopy = cutIntent { return true }
        return false
    }

    mutating func handleShortcut(
        key: ShortcutKey,
        commandOnly: Bool,
        focus: FocusDisposition,
        pasteboardChangeCount: Int,
        pasteboardContainsOnlyFileURLs: Bool,
        now: TimeInterval
    ) -> Rewrite {
        guard commandOnly else {
            return .passThrough(cancelledBaselineChangeCount: nil)
        }

        switch key {
        case .copy:
            return .passThrough(cancelledBaselineChangeCount: clear())
        case .cut:
            guard focus == .other else {
                return .passThrough(cancelledBaselineChangeCount: nil)
            }
            let cancelledBaselineChangeCount = clear()
            cutIntent = .waitingForFinderCopy(
                baselineChangeCount: pasteboardChangeCount,
                expiresAt: now + Self.copyConfirmationWindow
            )
            return .copy(
                cancelledBaselineChangeCount: cancelledBaselineChangeCount,
                baselineChangeCount: pasteboardChangeCount
            )
        case .paste:
            guard focus == .other,
                  case let .readyForFinderMove(expectedChangeCount) = cutIntent,
                  pasteboardChangeCount == expectedChangeCount,
                  deferredMoveReservationChangeCount != expectedChangeCount,
                  pasteboardContainsOnlyFileURLs else {
                return .passThrough(cancelledBaselineChangeCount: nil)
            }
            cutIntent = nil
            deferredMoveReservationChangeCount = nil
            return .move
        case .other:
            return .passThrough(cancelledBaselineChangeCount: nil)
        }
    }
    mutating func reserveReadyCutForDeferredMove(changeCount: Int) -> Bool {
        guard case let .readyForFinderMove(expectedChangeCount) = cutIntent,
              changeCount == expectedChangeCount,
              deferredMoveReservationChangeCount == nil else {
            return false
        }
        deferredMoveReservationChangeCount = changeCount
        return true
    }

    mutating func consumeDeferredMoveReservation() -> Bool {
        guard let reservedChangeCount = deferredMoveReservationChangeCount,
              case let .readyForFinderMove(expectedChangeCount) = cutIntent,
              reservedChangeCount == expectedChangeCount else {
            return false
        }
        cutIntent = nil
        deferredMoveReservationChangeCount = nil
        return true
    }

    mutating func releaseDeferredMoveReservation() {
        deferredMoveReservationChangeCount = nil
    }


    func needsFileURLValidation(for changeCount: Int) -> Bool {
        switch cutIntent {
        case let .waitingForFinderCopy(baselineChangeCount, _):
            return changeCount != baselineChangeCount
        case let .readyForFinderMove(expectedChangeCount):
            return changeCount == expectedChangeCount
        case nil:
            return false
        }
    }

    mutating func observePasteboard(
        changeCount: Int,
        finderIsActive: Bool,
        containsOnlyFileURLs: Bool?,
        matchesFinderSelection: Bool?,
        now: TimeInterval
    ) -> PasteboardObservation {
        switch cutIntent {
        case nil:
            return .noPendingCut
        case let .waitingForFinderCopy(baselineChangeCount, expiresAt):
            guard changeCount != baselineChangeCount else {
                guard now < expiresAt else {
                    cutIntent = nil
                    return .cancelledWaiting(baselineChangeCount: baselineChangeCount)
                }
                return .waitingForCopy
            }
            guard finderIsActive else {
                cutIntent = nil
                return .cancelledWaiting(baselineChangeCount: baselineChangeCount)
            }
            guard let matchesFinderSelection else {
                return .waitingForCopy
            }
            guard matchesFinderSelection else {
                cutIntent = nil
                return .cancelledWaiting(baselineChangeCount: baselineChangeCount)
            }
            cutIntent = .readyForFinderMove(pasteboardChangeCount: changeCount)
            return .becameReady(changeCount: changeCount)
        case let .readyForFinderMove(expectedChangeCount):
            guard changeCount == expectedChangeCount,
                  containsOnlyFileURLs == true else {
                cutIntent = nil
                deferredMoveReservationChangeCount = nil
                return .invalidatedReady
            }
            return .stillReady
        }
    }

    mutating func clear() -> Int? {
        let cancelledBaselineChangeCount: Int?
        if case let .waitingForFinderCopy(baselineChangeCount, _) = cutIntent {
            cancelledBaselineChangeCount = baselineChangeCount
        } else {
            cancelledBaselineChangeCount = nil
        }
        cutIntent = nil
        deferredMoveReservationChangeCount = nil
        return cancelledBaselineChangeCount
    }
}

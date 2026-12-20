import Foundation
import Synchronization

nonisolated final class ClipboardHistoryCaptureAuthorization: Sendable {
    nonisolated private struct State: Sendable {
        var generation: UInt64 = 0
        var isEnabled = false
    }

    private let state = Mutex(State())

    func enable() -> UInt64 {
        state.withLock {
            $0.generation &+= 1
            $0.isEnabled = true
            return $0.generation
        }
    }

    func invalidate() {
        state.withLock {
            $0.generation &+= 1
            $0.isEnabled = false
        }
    }

    func isCurrent(_ generation: UInt64) -> Bool {
        state.withLock { $0.isEnabled && $0.generation == generation }
    }

    func performIfCurrent<Result>(
        _ generation: UInt64,
        _ operation: () throws -> Result
    ) rethrows -> Result? {
        try state.withLock {
            guard $0.isEnabled, $0.generation == generation else { return nil }
            return try operation()
        }
    }
}

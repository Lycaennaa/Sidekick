import Foundation

actor PendingQueryGate {
    private var waiters: [CheckedContinuation<Set<String>, Never>] = []

    var hasWaiter: Bool {
        !waiters.isEmpty
    }

    func wait() async -> Set<String> {
        await withCheckedContinuation { waiters.append($0) }
    }

    func resume(with identifiers: Set<String>) {
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume(returning: identifiers) }
    }
}

final class TokenStorage: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: String?
    private var storedReadCount = 0

    init(value: String?) {
        storedValue = value
    }

    var value: String? {
        get {
            lock.withLock {
                storedReadCount += 1
                return storedValue
            }
        }
        set { lock.withLock { storedValue = newValue } }
    }

    var readCount: Int { lock.withLock { storedReadCount } }
}

actor AsyncGate {
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var waiterReadyContinuations: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    var hasWaiter: Bool {
        !continuations.isEmpty
    }

    func waitUntilWaiterAttached() async {
        guard continuations.isEmpty, !isOpen else { return }
        await withCheckedContinuation { waiterReadyContinuations.append($0) }
    }

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuation in
            continuations.append(continuation)
            let ready = waiterReadyContinuations
            waiterReadyContinuations.removeAll()
            for readyContinuation in ready { readyContinuation.resume() }
        }
    }

    func open() {
        if continuations.isEmpty {
            isOpen = true
            let ready = waiterReadyContinuations
            waiterReadyContinuations.removeAll()
            for readyContinuation in ready { readyContinuation.resume() }
        } else {
            let pending = continuations
            continuations.removeAll()
            for continuation in pending { continuation.resume() }
        }
    }
}

actor CancellationRecordingSleeper {
    private(set) var wasCancelled = false

    func sleep(_ interval: TimeInterval) async throws {
        do {
            try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        } catch {
            wasCancelled = true
            throw error
        }
    }
}

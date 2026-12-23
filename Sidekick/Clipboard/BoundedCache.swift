import Foundation

/// Thread-safe memo with a hard entry cap. On overflow the oldest
/// inserted entries are evicted in FIFO order; values are never
/// refreshed on hit (a cache hit does not protect an entry from
/// eviction), which keeps eviction O(1) and predictable. Cache the
/// computed value through `value(forKey:compute:)` so a miss is
/// computed once, under the lock.
///
/// `@unchecked Sendable` is intentional: this is a locked wrapper
/// around `entries`/`insertionOrder`. All mutable state is private
/// and every access goes through `lock`; no other code can touch
/// the dictionaries. The invariant is that `insertionOrder` always
/// holds exactly the keys of `entries` in insertion order.
nonisolated final class BoundedCache<Key: Hashable, Value>: @unchecked Sendable {
    private let capacity: Int
    private let lock = NSLock()
    private var entries: [Key: Value] = [:]
    private var insertionOrder: [Key] = []

    init(capacity: Int = 256) {
        self.capacity = max(1, capacity)
    }

    func value(forKey key: Key, compute: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        if let cached = entries[key] { return cached }
        let computed = compute()
        entries[key] = computed
        insertionOrder.append(key)
        while entries.count > capacity, !insertionOrder.isEmpty {
            let oldest = insertionOrder.removeFirst()
            entries.removeValue(forKey: oldest)
        }
        return computed
    }

}

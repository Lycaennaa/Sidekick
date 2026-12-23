@testable import Sidekick
import XCTest

final class BoundedCacheTests: XCTestCase {
    func testEvictsOldestBeyondCapacity() {
        let cache = BoundedCache<String, Int>(capacity: 3)
        XCTAssertEqual(cache.value(forKey: "a") { 1 }, 1)
        XCTAssertEqual(cache.value(forKey: "b") { 2 }, 2)
        XCTAssertEqual(cache.value(forKey: "c") { 3 }, 3)
        XCTAssertEqual(cache.value(forKey: "d") { 4 }, 4)
        // "a" was evicted; recompute must run again.
        var recomputed = false
        XCTAssertEqual(cache.value(forKey: "a") {
            recomputed = true
            return 10
        }, 10)
        XCTAssertTrue(recomputed)
        // "d" still cached.
        XCTAssertEqual(cache.value(forKey: "d") { 99 }, 4)
    }

    func testConcurrentAccessComputesOncePerKey() async {
        let cache = BoundedCache<Int, Int>(capacity: 64)
        let counter = ComputeCounter()
        await withTaskGroup(of: Void.self) { group in
            for key in 0..<32 {
                group.addTask {
                    for _ in 0..<20 {
                        let value = cache.value(forKey: key) {
                            counter.increment()
                            return key * 2
                        }
                        XCTAssertEqual(value, key * 2)
                    }
                }
            }
        }
        XCTAssertLessThanOrEqual(counter.value, 32, "each key computed at most once")
    }
}

private final class ComputeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var value = 0
    func increment() {
        lock.lock()
        value += 1
        lock.unlock()
    }
}

import Foundation

/// One 0.25s pasteboard poll for every clipboard consumer, replacing the
/// four independent timers (toast, auto-image conversion, ClearURLs,
/// history capture) that each woke the main RunLoop 4 times a second.
/// Consumers register a `poll` closure; the hub fans each tick out to all
/// live consumers. Each consumer's poll is already a no-op when the
/// changeCount is unchanged, so sharing the tick changes nothing else.
///
/// The hub is owned by AppDelegate and lives for the app's lifetime.
/// Consumers register on start and deregister on stop/terminate, so the
/// hub never polls for a dead consumer.
@MainActor
final class PasteboardPollHub {
    static let pollInterval: TimeInterval = 0.25

    private struct Consumer {
        let id: UUID
        weak var owner: AnyObject?
        let poll: @MainActor @Sendable () -> Void
    }

    private var timer: Timer?
    private var consumers: [Consumer] = []

    @discardableResult
    func register(owner: AnyObject, poll: @escaping @MainActor @Sendable () -> Void) -> UUID {
        let id = UUID()
        consumers.append(Consumer(id: id, owner: owner, poll: poll))
        startIfNeeded()
        return id
    }

    func unregister(_ id: UUID) {
        consumers.removeAll { $0.id == id }
        stopIfIdle()
    }


    private func startIfNeeded() {
        guard timer == nil, !consumers.isEmpty else { return }
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollAll()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopIfIdle() {
        guard consumers.isEmpty, timer != nil else { return }
        timer?.invalidate()
        timer = nil
    }

    func pollAll() {
        consumers.removeAll { $0.owner == nil }
        guard !consumers.isEmpty else {
            stopIfIdle()
            return
        }
        for consumer in consumers {
            consumer.poll()
        }
    }
}

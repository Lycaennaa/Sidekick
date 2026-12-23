import Foundation

@MainActor
final class AppLauncherCatalogRefreshLoop<Value: Sendable> {
    private var interval: Duration
    private var discover: @Sendable () async -> Value
    var onResult: (@MainActor (Value) -> Void)?
    private var task: Task<Void, Never>?
    private var generation: UInt64 = 0

    init(
        interval: Duration,
        discover: @escaping @Sendable () async -> Value
    ) {
        self.interval = interval
        self.discover = discover
    }

    /// Re-tunes the sleep between refreshes. When the interval
    /// decreases (palette shown), restart so the faster cadence takes
    /// effect immediately. When it increases (palette hidden), just
    /// record the new interval — the in-flight sleep already captured
    /// the old value, and restarting would trigger an immediate full
    /// rescan, the opposite of the intent. The next sleep reads the
    /// updated interval.
    func setInterval(_ interval: Duration) {
        guard interval != self.interval else { return }
        let wasFaster = interval < self.interval
        self.interval = interval
        guard wasFaster, task != nil else { return }
        stop()
        start()
    }

    func start() {
        guard task == nil else { return }

        generation &+= 1
        let requestGeneration = generation
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                guard !Task.isCancelled,
                      self.generation == requestGeneration,
                      self.task != nil else {
                    return
                }

                do {
                    try await Task.sleep(for: self.interval)
                } catch {
                    return
                }
            }
        }
    }

    func updateDiscovery(_ discover: @escaping @Sendable () async -> Value) {
        let shouldRestart = task != nil
        generation &+= 1
        task?.cancel()
        task = nil
        self.discover = discover
        if shouldRestart { start() }
    }

    func refresh() async {
        let requestGeneration = generation
        let discover = self.discover
        let result = await discover()
        guard !Task.isCancelled, generation == requestGeneration else { return }
        onResult?(result)
    }

    func stop() {
        generation &+= 1
        task?.cancel()
        task = nil
    }
}

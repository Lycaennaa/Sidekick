import Foundation

@MainActor
final class AppLauncherCatalogRefreshLoop<Value: Sendable> {
    private let interval: Duration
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

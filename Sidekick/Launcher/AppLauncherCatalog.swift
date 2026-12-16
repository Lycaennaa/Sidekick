import Foundation

@MainActor
final class AppLauncherCatalog {
    var onApplicationsChanged: (([AppLauncherApplication]) -> Void)?
    var onUnavailable: (() -> Void)?

    private static let refreshIntervalNanoseconds: UInt64 = 2_000_000_000

    private let discovery = LaunchServicesApplicationDiscovery.shared
    private var refreshTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var wasUnavailable = false
    private(set) var applications: [AppLauncherApplication] = []

    func start() {
        guard refreshTask == nil else { return }

        generation &+= 1
        let currentGeneration = generation
        let discovery = self.discovery
        refreshTask = Task { [weak self, discovery] in
            while !Task.isCancelled {
                let updatedApplications = await discovery.applications()

                guard !Task.isCancelled,
                      let self,
                      self.generation == currentGeneration,
                      self.refreshTask != nil else {
                    return
                }
                self.receive(updatedApplications)

                do {
                    try await Task.sleep(nanoseconds: Self.refreshIntervalNanoseconds)
                } catch {
                    return
                }
            }
        }
    }

    func stop() {
        generation &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        wasUnavailable = false
        applications = []
        onApplicationsChanged?([])
    }

    private func receive(_ updatedApplications: [AppLauncherApplication]?) {
        guard let updatedApplications else {
            guard !wasUnavailable else { return }
            wasUnavailable = true
            onUnavailable?()
            return
        }

        wasUnavailable = false
        guard updatedApplications != applications else { return }
        applications = updatedApplications
        onApplicationsChanged?(updatedApplications)
    }
}

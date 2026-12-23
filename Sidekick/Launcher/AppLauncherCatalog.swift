import Foundation

@MainActor
final class AppLauncherCatalog {
    var onApplicationsChanged: (([AppLauncherApplication]) -> Void)?
    var onUnavailable: (() -> Void)?

    private let refreshLoop: AppLauncherCatalogRefreshLoop<[AppLauncherApplication]?>
    private var wasUnavailable = false
    private(set) var applications: [AppLauncherApplication] = []

    init() {
        let discovery = LaunchServicesApplicationDiscovery.shared
        let refreshLoop = AppLauncherCatalogRefreshLoop<[AppLauncherApplication]?>(
            interval: .seconds(2),
            discover: { await discovery.applications() }
        )
        self.refreshLoop = refreshLoop
        refreshLoop.onResult = { [weak self] applications in self?.receive(applications) }
    }

    func start() {
        refreshLoop.start()
    }

    /// The catalog rescan walks every app bundle on disk; polling every
    /// 2s while the palette is closed was pure idle I/O. Slow to 30s when
    /// hidden, back to 2s while the palette is open.
    func setPanelVisible(_ visible: Bool) {
        refreshLoop.setInterval(visible ? .seconds(2) : .seconds(30))
    }

    func stop() {
        refreshLoop.stop()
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

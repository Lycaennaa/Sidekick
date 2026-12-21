import Foundation

@MainActor
final class AppLauncherAndroidEmulatorCatalog {
    var onEmulatorsChanged: (([AppLauncherAndroidEmulator]) -> Void)?
    var onUnavailable: (() -> Void)?

    private let discover: @Sendable (String?) async -> [AppLauncherAndroidEmulator]?
    private var sdkPath: String?
    private let refreshLoop: AppLauncherCatalogRefreshLoop<[AppLauncherAndroidEmulator]?>
    private var wasUnavailable = false
    private(set) var emulators: [AppLauncherAndroidEmulator] = []

    init(
        sdkPath: String?,
        discover: @escaping @Sendable (String?) async -> [AppLauncherAndroidEmulator]?
    ) {
        self.sdkPath = sdkPath
        self.discover = discover
        let refreshLoop = AppLauncherCatalogRefreshLoop<[AppLauncherAndroidEmulator]?>(
            interval: .seconds(5),
            discover: { await discover(sdkPath) }
        )
        self.refreshLoop = refreshLoop
        refreshLoop.onResult = { [weak self] emulators in self?.receive(emulators) }
    }

    func start() {
        refreshLoop.start()
    }

    func refresh() async {
        await refreshLoop.refresh()
    }

    func updateSDKPath(_ path: String?) {
        let trimmedPath = path?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedPath = trimmedPath?.isEmpty == false ? trimmedPath : nil
        guard normalizedPath != sdkPath else { return }

        sdkPath = normalizedPath
        let discover = self.discover
        refreshLoop.updateDiscovery { await discover(normalizedPath) }
    }

    func stop() {
        refreshLoop.stop()
        wasUnavailable = false
        emulators = []
        onEmulatorsChanged?([])
    }

    private func receive(_ updatedEmulators: [AppLauncherAndroidEmulator]?) {
        guard let updatedEmulators else {
            guard !wasUnavailable else { return }
            wasUnavailable = true
            onUnavailable?()
            return
        }

        wasUnavailable = false
        guard updatedEmulators != emulators else { return }
        emulators = updatedEmulators
        onEmulatorsChanged?(updatedEmulators)
    }
}

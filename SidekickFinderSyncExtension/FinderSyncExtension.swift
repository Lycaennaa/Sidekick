import AppKit
import FinderSync
import Foundation

final class FinderSyncExtension: FIFinderSync {
    private let observedDirectoriesLock = NSLock()
    private var observedDirectories = Set<URL>()
    private let preferenceURL: URL?
    private let integrationEnabledLock = NSLock()
    // Startup enables integration only after resolving a valid setting.
    private var integrationEnabled = false
    private var hasReceivedSettingsChange = false

    override init() {
        let hostBundleIdentifier = FinderIntegrationSettings.hostBundleIdentifier(
            from: Bundle.main.bundleIdentifier
        )
        preferenceURL = hostBundleIdentifier.map {
            FinderIntegrationSettings.preferencesURL(
                appBundleIdentifier: $0,
                homeDirectoryURL: FileManager.default.homeDirectoryForCurrentUser
            )
        }
        super.init()
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(finderIntegrationSettingsDidChange(_:)),
            name: FinderIntegrationSettings.didChangeNotification,
            object: nil
        )
        refreshIntegrationEnabled()

        FIFinderSyncController.default().directoryURLs = [
            URL(fileURLWithPath: "/", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser,
            URL(fileURLWithPath: "/Volumes", isDirectory: true),
            URL(fileURLWithPath: "/Network", isDirectory: true)
        ]
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(
            self,
            name: FinderIntegrationSettings.didChangeNotification,
            object: nil
        )
    }

    override func beginObservingDirectory(at url: URL) {
        observedDirectoriesLock.lock()
        observedDirectories.insert(url.standardizedFileURL)
        observedDirectoriesLock.unlock()
    }

    override func endObservingDirectory(at url: URL) {
        observedDirectoriesLock.lock()
        observedDirectories.remove(url.standardizedFileURL)
        observedDirectoriesLock.unlock()
    }

    @objc func finderIntegrationSettingsDidChange(_ notification: Notification) {
        guard let enabled = FinderIntegrationSettings.enabledValue(from: notification) else { return }
        integrationEnabledLock.lock()
        hasReceivedSettingsChange = true
        integrationEnabled = enabled
        integrationEnabledLock.unlock()
    }

    private func refreshIntegrationEnabled() {
        guard let preferenceURL,
              let enabled = FinderIntegrationSettings.isEnabled(preferencesURL: preferenceURL) else { return }
        integrationEnabledLock.lock()
        if !hasReceivedSettingsChange {
            integrationEnabled = enabled
        }
        integrationEnabledLock.unlock()
    }

    private func isIntegrationEnabled() -> Bool {
        integrationEnabledLock.lock()
        defer { integrationEnabledLock.unlock() }
        return integrationEnabled
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        menu(
            for: menuKind,
            targetedURL: FIFinderSyncController.default().targetedURL()
        )
    }

    func menu(for menuKind: FIMenuKind, targetedURL: URL?) -> NSMenu? {
        guard isIntegrationEnabled() else { return nil }
        switch menuKind {
        case .contextualMenuForItems, .contextualMenuForContainer:
            break
        default:
            return nil
        }

        guard destinationDirectory(for: menuKind, targetedURL: targetedURL) != nil else {
            return nil
        }

        let item = NSMenuItem(title: "New File", action: #selector(createNewFile(_:)), keyEquivalent: "")
        let menu = NSMenu()
        menu.addItem(item)
        return menu
    }

    func destinationDirectory(for menuKind: FIMenuKind, targetedURL: URL?) -> URL? {
        switch menuKind {
        case .contextualMenuForItems:
            guard let targetedURL, Self.isDirectoryURL(targetedURL, rejectingPackages: true) else {
                return nil
            }
            return targetedURL
        case .contextualMenuForContainer:
            if let targetedURL, Self.isDirectoryURL(targetedURL, rejectingPackages: false) {
                return targetedURL
            }
            return singleObservedDirectory()
        default:
            return nil
        }
    }

    private func singleObservedDirectory() -> URL? {
        observedDirectoriesLock.lock()
        let count = observedDirectories.count
        let directory = observedDirectories.first
        observedDirectoriesLock.unlock()

        guard count == 1 else {
            return nil
        }
        return directory
    }

    private static func isDirectoryURL(_ url: URL, rejectingPackages: Bool) -> Bool {
        guard url.isFileURL else { return false }
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        guard !rejectingPackages || values?.isPackage != true else { return false }
        return values?.isDirectory ?? url.hasDirectoryPath
    }

    @objc func createNewFile(_ sender: NSMenuItem) {
        guard isIntegrationEnabled() else { return }
        let targetedURL = FIFinderSyncController.default().targetedURL()
        guard let directoryURL = destinationDirectory(
            for: .contextualMenuForContainer,
            targetedURL: targetedURL
        ) else {
            return
        }

        guard let requestURL = FinderNewFileRequestURL.make(for: directoryURL) else {
            return
        }
        Task { @MainActor in
            _ = NSWorkspace.shared.open(requestURL)
        }
    }
}

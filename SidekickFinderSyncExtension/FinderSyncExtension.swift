import AppKit
import FinderSync
import Foundation
import OSLog

final class FinderSyncExtension: FIFinderSync {
    private static let backgroundRemovalLogger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.lycaennaa.sidekick",
        category: "FinderBackgroundRemovalFinderSync"
    )
    private let observedDirectoriesLock = NSLock()
    private var observedDirectories = Set<URL>()
    private let preferenceURL: URL?
    private let integrationEnabledLock = NSLock()
    // Startup enables integration only after resolving a valid setting.
    private var integrationEnabled = false
    private var hasReceivedSettingsChange = false
    // Test-only seam: the real extension only flips integration on when it is
    // the authoritative installation (see init), which the unit-test host
    // never satisfies. Tests set this to exercise menu/observation logic.
    #if DEBUG
    var integrationEnabledForTesting: Bool? {
        get {
            integrationEnabledLock.lock()
            defer { integrationEnabledLock.unlock() }
            return integrationEnabledForTestingValue
        }
        set {
            integrationEnabledLock.lock()
            integrationEnabledForTestingValue = newValue
            integrationEnabled = newValue ?? integrationEnabled
            integrationEnabledLock.unlock()
        }
    }
    #endif
    #if DEBUG
    private var integrationEnabledForTestingValue: Bool?
    #endif
    private var imageBackgroundRemovalAction: FinderImageBackgroundRemovalFinderAction?
    private var voiceIsolationAction: FinderVoiceIsolationFinderAction?

    private static let installedExtensionURL = URL(
        fileURLWithPath: "/Applications/Sidekick.app/Contents/PlugIns/sidekickFinderSyncExtension.appex",
        isDirectory: true
    )

    static func isAuthoritativeInstallation(extensionBundleURL: URL) -> Bool {
        FinderRunningApplicationLookup.normalizedPath(extensionBundleURL)
            == FinderRunningApplicationLookup.normalizedPath(installedExtensionURL)
    }

    static func isAuthoritativeInstallation() -> Bool {
        isAuthoritativeInstallation(
            extensionBundleURL: Bundle.main.bundleURL
        )
    }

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
        imageBackgroundRemovalAction = FinderImageBackgroundRemovalFinderAction(
            isIntegrationEnabled: { [weak self] in self?.isIntegrationEnabled() ?? false }
        )
        voiceIsolationAction = FinderVoiceIsolationFinderAction(
            isIntegrationEnabled: { [weak self] in self?.isIntegrationEnabled() ?? false }
        )
        let isAuthoritative = Self.isAuthoritativeInstallation()
        Self.backgroundRemovalLogger.info(
            "Finder Sync extension started at \(Bundle.main.bundleURL.path, privacy: .private); authoritative=\(isAuthoritative, privacy: .public)"
        )
        guard isAuthoritative else { return }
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
        #if DEBUG
        guard Self.isAuthoritativeInstallation() || integrationEnabledForTesting != nil else { return }
        #else
        guard Self.isAuthoritativeInstallation() else { return }
        #endif
        observedDirectoriesLock.lock()
        observedDirectories.insert(url.standardizedFileURL)
        observedDirectoriesLock.unlock()
    }

    override func endObservingDirectory(at url: URL) {
        #if DEBUG
        guard Self.isAuthoritativeInstallation() || integrationEnabledForTesting != nil else { return }
        #else
        guard Self.isAuthoritativeInstallation() else { return }
        #endif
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
        let processID = ProcessInfo.processInfo.processIdentifier
        let menuKindDescription = String(describing: menuKind)
        Self.backgroundRemovalLogger.debug(
            "Finder menu callback pid=\(processID, privacy: .public)"
        )
        Self.backgroundRemovalLogger.debug(
            "Finder menu kind=\(menuKindDescription, privacy: .public)"
        )
        let isAuthoritative = Self.isAuthoritativeInstallation()
        let isContextMenu = menuKind == .contextualMenuForItems
        guard isAuthoritative else { return nil }
        let controller = FIFinderSyncController.default()
        let targetedURL = controller.targetedURL()
        let selectedItemURLs = controller.selectedItemURLs()
        if isContextMenu {
            let applicationURL = Self.selectedApplicationURL(
                targetedURL: targetedURL,
                selectedItemURLs: selectedItemURLs
            )
            let isRunning = applicationURL.map {
                !FinderRunningApplicationLookup.applications(at: $0).isEmpty
            } ?? false
            if let applicationURL, isRunning {
                cacheSelectionInHostApplication(for: applicationURL)
            }
        }
        return menu(
            for: menuKind,
            targetedURL: targetedURL,
            selectedItemURLs: selectedItemURLs
        )
    }

    func menu(
        for menuKind: FIMenuKind,
        targetedURL: URL?,
        selectedItemURLs: [URL]? = nil
    ) -> NSMenu? {
        guard isIntegrationEnabled() else { return nil }
        switch menuKind {
        case .contextualMenuForItems:
            if let applicationURL = Self.selectedApplicationURL(
                targetedURL: targetedURL,
                selectedItemURLs: selectedItemURLs
            ), let applicationMenu = closeAndTrashMenu(for: applicationURL) {
                return applicationMenu
            }
            if let backgroundRemovalMenu = imageBackgroundRemovalAction?.menu(
                for: menuKind,
                targetedURL: targetedURL,
                selectedItemURLs: selectedItemURLs
            ) {
                return backgroundRemovalMenu
            }
            if let mediaMenu = voiceIsolationAction?.menu(for: selectedItemURLs) {
                return mediaMenu
            }
        case .contextualMenuForContainer:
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

    static func selectedApplicationURL(
        targetedURL: URL?,
        selectedItemURLs: [URL]?
    ) -> URL? {
        if let targetedURL, hasApplicationBundleExtension(targetedURL) {
            return targetedURL
        }
        guard let selectedItemURLs,
              selectedItemURLs.count == 1,
              let selectedItemURL = selectedItemURLs.first,
              hasApplicationBundleExtension(selectedItemURL) else {
            return nil
        }
        return selectedItemURL
    }

    private func closeAndTrashMenu(for applicationURL: URL) -> NSMenu? {
        let applications = FinderRunningApplicationLookup.applications(at: applicationURL)
        guard !applications.isEmpty else { return nil }

        let menu = NSMenu()
        for (title, forceQuit) in [
            ("Close and Move to Trash", false),
            ("Force Quit and Move to Trash", true)
        ] {
            let item = NSMenuItem(
                title: title,
                action: #selector(closeAndTrash(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.tag = forceQuit ? 1 : 0
            menu.addItem(item)
        }
        return menu
    }

    private func cacheSelectionInHostApplication(for applicationURL: URL) {
        guard let hostApplicationURL = Self.hostApplicationURL(from: Bundle.main.bundleURL) else {
            return
        }
        guard let requestURL = FinderSelectionCacheRequestURL.make(for: applicationURL) else {
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.open(
            [requestURL],
            withApplicationAt: hostApplicationURL,
            configuration: configuration,
            completionHandler: nil
        )
    }

    @objc func closeAndTrash(_ sender: NSMenuItem) {
        let controller = FIFinderSyncController.default()
        guard Self.isAuthoritativeInstallation(),
              let applicationURL = Self.selectedApplicationURL(
                targetedURL: controller.targetedURL(),
                selectedItemURLs: controller.selectedItemURLs()
              ),
              let requestURL = FinderCloseAndTrashRequestURL.make(
                for: applicationURL,
                forceQuit: sender.tag == 1
              ),
              let hostApplicationURL = Self.hostApplicationURL(
                from: Bundle.main.bundleURL
              ) else {
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open(
            [requestURL],
            withApplicationAt: hostApplicationURL,
            configuration: configuration,
            completionHandler: nil
        )
    }

    static func hostApplicationURL(from extensionBundleURL: URL) -> URL? {
        let hostApplicationURL = extensionBundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .standardizedFileURL
        guard hostApplicationURL.isFileURL,
              hostApplicationURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame else {
            return nil
        }
        return hostApplicationURL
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

    private static func hasApplicationBundleExtension(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension.caseInsensitiveCompare("app") == .orderedSame
    }
    private static func isDirectoryURL(_ url: URL, rejectingPackages: Bool) -> Bool {
        guard url.isFileURL else { return false }
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        guard !rejectingPackages || values?.isPackage != true else { return false }
        return values?.isDirectory ?? url.hasDirectoryPath
    }

    @objc func createNewFile(_ sender: NSMenuItem) {
        guard isIntegrationEnabled(), Self.isAuthoritativeInstallation() else { return }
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

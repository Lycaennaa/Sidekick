import AppKit
import FinderSync
import Foundation
import OSLog
import UniformTypeIdentifiers

final class FinderSyncExtension: FIFinderSync {
    private static let voiceIsolationLogger = Logger(subsystem: "Sidekick", category: "FinderVoiceIsolation")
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

    private static let installedExtensionURL = URL(
        fileURLWithPath: "/Applications/Sidekick.app/Contents/PlugIns/sidekickFinderSyncExtension.appex",
        isDirectory: true
    )

    static func isAuthoritativeInstallation(extensionBundleURL: URL) -> Bool {
        FinderRunningApplicationLookup.normalizedPath(extensionBundleURL)
            == FinderRunningApplicationLookup.normalizedPath(installedExtensionURL)
    }

    private static func isAuthoritativeInstallation() -> Bool {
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
        guard Self.isAuthoritativeInstallation() else { return }
        observedDirectoriesLock.lock()
        observedDirectories.insert(url.standardizedFileURL)
        observedDirectoriesLock.unlock()
    }

    override func endObservingDirectory(at url: URL) {
        guard Self.isAuthoritativeInstallation() else { return }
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
            if let imageURLs = Self.selectedImageURLs(
                targetedURL: targetedURL,
                selectedItemURLs: selectedItemURLs
            ) {
                return removeBackgroundMenu(for: imageURLs, menuKind: menuKind)
            }
        case .contextualMenuForContainer:
            break
        default:
            return nil
        }

        if menuKind == .contextualMenuForItems,
           let mediaMenu = voiceIsolationMenu(for: selectedItemURLs) {
            return mediaMenu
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

    static func selectedImageURLs(
        targetedURL: URL?,
        selectedItemURLs: [URL]?
    ) -> [URL]? {
        let imageURLs: [URL]
        if let selectedItemURLs, !selectedItemURLs.isEmpty {
            imageURLs = selectedItemURLs
        } else if let targetedURL {
            imageURLs = [targetedURL]
        } else {
            return nil
        }

        guard imageURLs.allSatisfy({ imageURL in
            FinderImageBackgroundRemovalRequestURL.isImageURL(imageURL)
                && (try? imageURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }) else {
            return nil
        }
        return imageURLs.map(\.standardizedFileURL)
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


    private func removeBackgroundMenu(for imageURLs: [URL], menuKind: FIMenuKind) -> NSMenu {
        let menu = NSMenu()
        let processID = ProcessInfo.processInfo.processIdentifier
        let menuKindDescription = String(describing: menuKind)
        Self.backgroundRemovalLogger.info(
            "Offering one Remove Background item for \(imageURLs.count, privacy: .public) selected image(s)"
        )
        Self.backgroundRemovalLogger.debug(
            "Finder menu item pid=\(processID, privacy: .public), kind=\(menuKindDescription, privacy: .public)"
        )
        let item = NSMenuItem(
            title: "Remove Background",
            action: #selector(removeBackground(_:)),
            keyEquivalent: ""
        )
        item.target = self
        item.representedObject = imageURLs
        menu.addItem(item)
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

    @objc func removeBackground(_ sender: NSMenuItem) {
        Self.backgroundRemovalLogger.info("Finder Remove Background action invoked")
        guard isIntegrationEnabled() else {
            Self.backgroundRemovalLogger.error("Ignoring removal action because Finder integration is disabled")
            return
        }
        guard Self.isAuthoritativeInstallation() else {
            Self.backgroundRemovalLogger.error("Ignoring removal action from a non-authoritative Finder extension")
            return
        }

        let finderController = FIFinderSyncController.default()
        let currentSelection = Self.selectedImageURLs(
            targetedURL: finderController.targetedURL(),
            selectedItemURLs: finderController.selectedItemURLs()
        )
        let senderSelection = (sender.representedObject as? [URL]).flatMap {
            Self.selectedImageURLs(targetedURL: nil, selectedItemURLs: $0)
        }
        guard let imageURLs = currentSelection ?? senderSelection else {
            Self.backgroundRemovalLogger.error("Could not recover selected image URLs from Finder or the menu item")
            return
        }
        let selectionSource = currentSelection == nil ? "menu item fallback" : "current Finder selection"
        Self.backgroundRemovalLogger.info(
            "Recovered \(imageURLs.count, privacy: .public) image(s) from \(selectionSource, privacy: .public)"
        )

        guard let requestURL = FinderImageBackgroundRemovalRequestURL.make(for: imageURLs) else {
            Self.backgroundRemovalLogger.error("Could not create a background-removal request URL")
            return
        }
        guard let hostApplicationURL = Self.hostApplicationURL(from: Bundle.main.bundleURL) else {
            Self.backgroundRemovalLogger.error("Could not locate the Sidekick host application")
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open(
            [requestURL],
            withApplicationAt: hostApplicationURL,
            configuration: configuration,
            completionHandler: { application, error in
                if let error {
                    Self.backgroundRemovalLogger.error(
                        "Failed to open Sidekick for background removal: \(error.localizedDescription, privacy: .private)"
                    )
                } else if let application {
                    Self.backgroundRemovalLogger.info(
                        "Sidekick accepted the Finder request; process id=\(application.processIdentifier, privacy: .public)"
                    )
                } else {
                    Self.backgroundRemovalLogger.error("Sidekick open completed without an application handle")
                }
            }
        )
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
    private func voiceIsolationMenu(for selectedItemURLs: [URL]?) -> NSMenu? {
        guard let selectedItemURLs,
              selectedItemURLs.count == 1,
              let sourceURL = selectedItemURLs.first,
              let mediaKind = FinderVoiceIsolationRequestURL.mediaKind(for: sourceURL) else {
            return nil
        }
        guard FinderVoiceIsolationCapability.isAvailable else { return nil }

        let actions: [(String, FinderVoiceIsolationRequestURL.Action)]
        switch mediaKind {
        case .audio:
            actions = [("Clean Audio", .cleanAudio)]
        case .video:
            actions = [
                ("Extract and Clean Audio", .extractAndCleanAudio),
                ("Clean Audio in Video", .cleanAudioInVideo)
            ]
        }

        let submenu = NSMenu()
        for (title, action) in actions {
            let item = NSMenuItem(
                title: title,
                action: #selector(processVoiceIsolationFile(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.tag = action.finderMenuTag
            submenu.addItem(item)
        }
        guard !submenu.items.isEmpty else { return nil }

        let menu = NSMenu()
        let item = NSMenuItem(title: "Voice Isolation", action: nil, keyEquivalent: "")
        item.submenu = submenu
        menu.addItem(item)
        return menu
    }

    @objc private func processVoiceIsolationFile(_ sender: NSMenuItem) {
        Self.voiceIsolationLogger.info("Finder voice isolation action clicked.")
        guard isIntegrationEnabled() else {
            Self.voiceIsolationLogger.error("Finder action stopped because integration is disabled.")
            return
        }
        guard Self.isAuthoritativeInstallation() else {
            Self.voiceIsolationLogger.error("Finder action stopped because this is not the authoritative extension.")
            return
        }
        let selectedItemURLs = FIFinderSyncController.default().selectedItemURLs()
        guard let requestURL = FinderVoiceIsolationRequestURL.make(
            finderMenuTag: sender.tag,
            forSelectedItemURLs: selectedItemURLs
        ) else {
            Self.voiceIsolationLogger.error("Finder action could not resolve one supported selected file.")
            return
        }
        Self.voiceIsolationLogger.info("Finder action reconstructed its request URL from the current selection.")
        Task { @MainActor in
            let didOpen = NSWorkspace.shared.open(requestURL)
            if didOpen {
                Self.voiceIsolationLogger.info("Launch Services accepted the voice isolation URL.")
            } else {
                Self.voiceIsolationLogger.error("Launch Services rejected the voice isolation URL.")
            }
        }
    }

}

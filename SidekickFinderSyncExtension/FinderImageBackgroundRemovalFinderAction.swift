import AppKit
import FinderSync
import Foundation
import OSLog

final class FinderImageBackgroundRemovalFinderAction: NSObject {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.lycaennaa.sidekick",
        category: "FinderBackgroundRemovalFinderAction"
    )

    private let isIntegrationEnabled: () -> Bool

    init(isIntegrationEnabled: @escaping () -> Bool) {
        self.isIntegrationEnabled = isIntegrationEnabled
    }

    func menu(
        for menuKind: FIMenuKind,
        targetedURL: URL?,
        selectedItemURLs: [URL]?
    ) -> NSMenu? {
        guard isModelEnabled() else { return nil }
        guard menuKind == .contextualMenuForItems,
              let imageURLs = Self.selectedImageURLs(
                targetedURL: targetedURL,
                selectedItemURLs: selectedItemURLs
              ) else {
            return nil
        }

        let processID = ProcessInfo.processInfo.processIdentifier
        let menuKindDescription = String(describing: menuKind)
        Self.logger.info(
            "Offering one Remove Background item for \(imageURLs.count, privacy: .public) selected image(s)"
        )
        Self.logger.debug(
            "Finder menu item pid=\(processID, privacy: .public), kind=\(menuKindDescription, privacy: .public)"
        )

        let item = NSMenuItem(
            title: "Remove Background",
            action: #selector(removeBackground(_:)),
            keyEquivalent: ""
        )
        item.target = self
        item.representedObject = imageURLs
        let menu = NSMenu()
        menu.addItem(item)
        return menu
    }

    private func isModelEnabled() -> Bool {
        guard let hostBundleIdentifier = FinderIntegrationSettings.hostBundleIdentifier(
            from: Bundle.main.bundleIdentifier
        ) else { return true }
        let preferencesURL = FinderIntegrationSettings.preferencesURL(
            appBundleIdentifier: hostBundleIdentifier,
            homeDirectoryURL: FileManager.default.homeDirectoryForCurrentUser
        )
        return FinderIntegrationSettings.isEnabled(
            forKey: FinderIntegrationSettings.backgroundRemovalEnabledKey,
            preferencesURL: preferencesURL
        ) ?? true
    }

    private static func selectedImageURLs(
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
        }), FinderImageBackgroundRemovalRequestURL.canMakeRequest(for: imageURLs) else {
            return nil
        }
        return imageURLs.map(\.standardizedFileURL)
    }

    @objc private func removeBackground(_ sender: NSMenuItem) {
        Self.logger.info("Finder Remove Background action invoked")
        guard isIntegrationEnabled() else {
            Self.logger.error("Ignoring removal action because Finder integration is disabled")
            return
        }
        guard FinderSyncExtension.isAuthoritativeInstallation() else {
            Self.logger.error("Ignoring removal action from a non-authoritative Finder extension")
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
            Self.logger.error("Could not recover selected image URLs from Finder or the menu item")
            return
        }
        let selectionSource = currentSelection == nil ? "menu item fallback" : "current Finder selection"
        Self.logger.info(
            "Recovered \(imageURLs.count, privacy: .public) image(s) from \(selectionSource, privacy: .public)"
        )

        guard let hostApplicationURL = FinderSyncExtension.hostApplicationURL(from: Bundle.main.bundleURL) else {
            Self.logger.error("Could not locate the Sidekick host application")
            return
        }

        guard let requestURL = FinderImageBackgroundRemovalRequestURL.make(for: imageURLs) else {
            Self.logger.error("Could not create a background-removal request URL")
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
                    Self.logger.error(
                        "Failed to open Sidekick: \(error.localizedDescription, privacy: .private)"
                    )
                    FinderImageBackgroundRemovalRequestURL.discard(requestURL)
                } else if let application {
                    Self.logger.info(
                        "Sidekick accepted request; process id=\(application.processIdentifier, privacy: .public)"
                    )
                } else {
                    Self.logger.error("Sidekick open completed without an application handle")
                    FinderImageBackgroundRemovalRequestURL.discard(requestURL)
                }
            }
        )
    }
}

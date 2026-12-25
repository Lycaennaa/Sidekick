import AppKit
import FinderSync
import Foundation
import OSLog

final class FinderVoiceIsolationFinderAction: NSObject {
    private static let logger = Logger(subsystem: "Sidekick", category: "FinderVoiceIsolation")
    private let isIntegrationEnabled: () -> Bool

    init(isIntegrationEnabled: @escaping () -> Bool) {
        self.isIntegrationEnabled = isIntegrationEnabled
    }

    func menu(for selectedItemURLs: [URL]?) -> NSMenu? {
        guard isModelEnabled() else { return nil }
        guard let selectedItemURLs,
              selectedItemURLs.count == 1,
              let sourceURL = selectedItemURLs.first,
              let mediaKind = FinderVoiceIsolationRequestURL.mediaKind(for: sourceURL),
              FinderVoiceIsolationCapability.isAvailable else {
            return nil
        }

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

        let menu = NSMenu()
        let item = NSMenuItem(title: "Voice Isolation", action: nil, keyEquivalent: "")
        item.submenu = submenu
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
            forKey: FinderIntegrationSettings.voiceIsolationEnabledKey,
            preferencesURL: preferencesURL
        ) ?? true
    }

    @objc private func processVoiceIsolationFile(_ sender: NSMenuItem) {
        Self.logger.info("Finder voice isolation action clicked.")
        guard isIntegrationEnabled() else {
            Self.logger.error("Finder action stopped because integration is disabled.")
            return
        }
        guard FinderSyncExtension.isAuthoritativeInstallation() else {
            Self.logger.error("Finder action stopped because this is not the authoritative extension.")
            return
        }

        let selectedItemURLs = FIFinderSyncController.default().selectedItemURLs()
        guard let hostApplicationURL = FinderSyncExtension.hostApplicationURL(
            from: Bundle.main.bundleURL
        ) else {
            Self.logger.error("Finder action could not locate the Sidekick host application.")
            return
        }
        guard let requestURL = FinderVoiceIsolationRequestURL.make(
            finderMenuTag: sender.tag,
            forSelectedItemURLs: selectedItemURLs
        ) else {
            Self.logger.error("Finder action could not resolve one supported selected file.")
            return
        }
        Self.logger.info("Finder action created a one-shot voice isolation request.")
        Task { @MainActor in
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
                        FinderVoiceIsolationRequestURL.discard(requestURL)
                    } else if let application {
                        Self.logger.info(
                            "Sidekick accepted request; process id=\(application.processIdentifier, privacy: .public)"
                        )
                    } else {
                        Self.logger.error("Sidekick open completed without an application handle.")
                        FinderVoiceIsolationRequestURL.discard(requestURL)
                    }
                }
            )
        }
    }
}

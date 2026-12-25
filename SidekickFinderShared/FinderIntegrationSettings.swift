import Foundation

enum FinderIntegrationSettings {
    nonisolated     static let enabledKey = "finderIntegrationEnabled"
    nonisolated     static let backgroundRemovalEnabledKey = "finderBackgroundRemovalEnabled"
    nonisolated     static let voiceIsolationEnabledKey = "finderVoiceIsolationEnabled"
    nonisolated     static let didChangeNotification = Notification.Name(
        "com.lycaennaa.Sidekick.finderIntegrationSettingsDidChange"
    )

    nonisolated     static let enabledNotificationKey = "enabled"

    nonisolated     static let enabledForKeyNotificationKey = "enabledForKey"

    /// Posts a settings-changed notification for one feature key.
    /// Consumers must key off `enabledForKeyNotificationKey`: the
    /// integration cache may only be updated by the integration key,
    /// not by per-model toggles.
    nonisolated     static func postSettingsChangedNotification(forKey key: String, isEnabled: Bool) {
        DistributedNotificationCenter.default().postNotificationName(
            didChangeNotification,
            object: nil,
            userInfo: [
                enabledNotificationKey: isEnabled,
                enabledForKeyNotificationKey: key
            ],
            deliverImmediately: true
        )
    }

    /// Backward-compatible call for the master integration toggle.
    nonisolated     static func postSettingsChangedNotification(isEnabled: Bool) {
        postSettingsChangedNotification(forKey: enabledKey, isEnabled: isEnabled)
    }

    /// The enabled value for the named feature key, if the
    /// notification carries one. Unkeyed notifications (none in
    /// production) return nil so caches cannot be clobbered.
    nonisolated     static func enabledValue(forKey key: String, from notification: Notification) -> Bool? {
        guard notification.userInfo?[enabledForKeyNotificationKey] as? String == key else {
            return nil
        }
        return notification.userInfo?[enabledNotificationKey] as? Bool
    }

    nonisolated     static func enabledValue(from notification: Notification) -> Bool? {
        enabledValue(forKey: enabledKey, from: notification)
    }

    private nonisolated static let extensionBundleSuffix = ".FinderSync"

    nonisolated     static func hostBundleIdentifier(from extensionBundleIdentifier: String?) -> String? {
        guard let extensionBundleIdentifier else { return nil }
        // Debug builds use `<host>.FinderSync.Debug`; Release uses
        // `<host>.FinderSync`. Strip either suffix.
        for suffix in ["\(extensionBundleSuffix).Debug", extensionBundleSuffix] {
            if extensionBundleIdentifier.hasSuffix(suffix) {
                let hostBundleIdentifier = String(
                    extensionBundleIdentifier.dropLast(suffix.count)
                )
                return hostBundleIdentifier.isEmpty ? nil : hostBundleIdentifier
            }
        }
        return nil
    }

    nonisolated     static func preferencesURL(
        appBundleIdentifier: String,
        homeDirectoryURL: URL
    ) -> URL {
        homeDirectoryURL
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Preferences", isDirectory: true)
            .appendingPathComponent("\(appBundleIdentifier).plist")
    }

    nonisolated     static func isEnabled(preferencesURL: URL) -> Bool? {
        isEnabled(forKey: enabledKey, preferencesURL: preferencesURL)
    }

    nonisolated     static func isEnabled(forKey key: String, preferencesURL: URL) -> Bool? {
        guard FileManager.default.fileExists(atPath: preferencesURL.path) else { return true }
        guard let data = try? Data(contentsOf: preferencesURL),
              let propertyList = try? PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: nil
              ),
              let preferences = propertyList as? [String: Any] else {
            return nil
        }
        guard let value = preferences[key] else { return true }
        return value as? Bool
    }
}

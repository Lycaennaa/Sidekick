import Foundation

enum FinderIntegrationSettings {
    static let enabledKey = "finderIntegrationEnabled"
    static let didChangeNotification = Notification.Name(
        "com.lycaennaa.Sidekick.finderIntegrationSettingsDidChange"
    )

    static let enabledNotificationKey = "enabled"

    static func postSettingsChangedNotification(isEnabled: Bool) {
        DistributedNotificationCenter.default().postNotificationName(
            didChangeNotification,
            object: nil,
            userInfo: [enabledNotificationKey: isEnabled],
            deliverImmediately: true
        )
    }

    static func enabledValue(from notification: Notification) -> Bool? {
        notification.userInfo?[enabledNotificationKey] as? Bool
    }

    private static let extensionBundleSuffix = ".FinderSync"

    static func hostBundleIdentifier(from extensionBundleIdentifier: String?) -> String? {
        guard let extensionBundleIdentifier,
              extensionBundleIdentifier.hasSuffix(extensionBundleSuffix) else {
            return nil
        }
        let hostBundleIdentifier = String(
            extensionBundleIdentifier.dropLast(extensionBundleSuffix.count)
        )
        return hostBundleIdentifier.isEmpty ? nil : hostBundleIdentifier
    }

    static func preferencesURL(
        appBundleIdentifier: String,
        homeDirectoryURL: URL
    ) -> URL {
        homeDirectoryURL
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Preferences", isDirectory: true)
            .appendingPathComponent("\(appBundleIdentifier).plist")
    }

    static func isEnabled(preferencesURL: URL) -> Bool? {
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
        guard let value = preferences[enabledKey] else { return true }
        return value as? Bool
    }
}

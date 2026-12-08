import Foundation
extension AppSettings {
    private enum LinkRoutingKey {
        static let enabled = "linkRoutingEnabled"
        static let previousHTTPApplicationPath = "linkRoutingPreviousHTTPApplicationPath"
        static let previousHTTPSApplicationPath = "linkRoutingPreviousHTTPSApplicationPath"
        static let hiddenBrowserBundleIdentifiers = "linkRoutingHiddenBrowserBundleIdentifiers"
    }

    var linkRoutingEnabled: Bool {
        defaults.bool(forKey: LinkRoutingKey.enabled)
    }

    var linkRoutingPreviousHTTPApplicationPath: String? {
        defaults.string(forKey: LinkRoutingKey.previousHTTPApplicationPath)
    }

    var linkRoutingPreviousHTTPSApplicationPath: String? {
        defaults.string(forKey: LinkRoutingKey.previousHTTPSApplicationPath)
    }
    var linkRoutingHiddenBrowserBundleIdentifiers: Set<String> {
        Set((defaults.stringArray(forKey: LinkRoutingKey.hiddenBrowserBundleIdentifiers) ?? [])
            .map { $0.lowercased() })
    }

    func isLinkRoutingBrowserVisible(bundleIdentifier: String) -> Bool {
        !linkRoutingHiddenBrowserBundleIdentifiers.contains(bundleIdentifier.lowercased())
    }

    func setLinkRoutingBrowserVisible(_ visible: Bool, bundleIdentifier: String) {
        let identifier = bundleIdentifier.lowercased()
        guard !identifier.isEmpty else { return }
        var hidden = linkRoutingHiddenBrowserBundleIdentifiers
        let changed: Bool
        if visible {
            changed = hidden.remove(identifier) != nil
        } else {
            changed = hidden.insert(identifier).inserted
        }
        guard changed else { return }
        defaults.set(hidden.sorted(), forKey: LinkRoutingKey.hiddenBrowserBundleIdentifiers)
        onChange?()
    }

    func setLinkRouting(
        enabled: Bool,
        previousHTTPPath: String?,
        previousHTTPSPath: String?
    ) {
        let changed = linkRoutingEnabled != enabled
            || linkRoutingPreviousHTTPApplicationPath != previousHTTPPath
            || linkRoutingPreviousHTTPSApplicationPath != previousHTTPSPath
        guard changed else { return }

        defaults.set(enabled, forKey: LinkRoutingKey.enabled)
        Self.setOptional(previousHTTPPath, forKey: LinkRoutingKey.previousHTTPApplicationPath, in: defaults)
        Self.setOptional(previousHTTPSPath, forKey: LinkRoutingKey.previousHTTPSApplicationPath, in: defaults)
        onChange?()
    }

    private static func setOptional(_ value: String?, forKey key: String, in defaults: UserDefaults) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

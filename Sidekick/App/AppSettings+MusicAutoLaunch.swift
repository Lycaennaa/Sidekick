import Foundation

@MainActor
extension AppSettings {
    static let musicAutoLaunchBundleIdentifiers: Set<String> = [
        "com.apple.Music",
        "com.apple.iTunes"
    ]

    var musicAutoLaunchBlockingEnabled: Bool {
        get { defaults.bool(forKey: Key.musicAutoLaunchBlockingEnabled) }
        set {
            guard newValue != musicAutoLaunchBlockingEnabled else { return }
            defaults.set(newValue, forKey: Key.musicAutoLaunchBlockingEnabled)
            onChange?()
        }
    }

    var musicAutoLaunchReplacementURL: URL? {
        get {
            guard let value = defaults.string(forKey: Key.musicAutoLaunchReplacementURL),
                  let url = URL(string: value) else {
                return nil
            }
            return Self.validMusicAutoLaunchReplacementURL(url)
        }
        set {
            let replacement = newValue.flatMap(Self.validMusicAutoLaunchReplacementURL)
            guard newValue == nil || replacement != nil else { return }
            let value = replacement?.absoluteString
            guard value != defaults.string(forKey: Key.musicAutoLaunchReplacementURL) else { return }
            if let value {
                defaults.set(value, forKey: Key.musicAutoLaunchReplacementURL)
            } else {
                defaults.removeObject(forKey: Key.musicAutoLaunchReplacementURL)
            }
            onChange?()
        }
    }

    static func validMusicAutoLaunchReplacementURL(_ rawValue: String) -> URL? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else { return nil }
        return validMusicAutoLaunchReplacementURL(url)
    }

    static func validMusicAutoLaunchReplacementURL(_ url: URL) -> URL? {
        if url.isFileURL {
            let applicationURL = url.standardizedFileURL
            guard applicationURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame,
                  let bundleIdentifier = Bundle(url: applicationURL)?.bundleIdentifier,
                  !musicAutoLaunchBundleIdentifiers.contains(bundleIdentifier) else {
                return nil
            }
            return applicationURL
        }

        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty,
              url.user == nil,
              url.password == nil else {
            return nil
        }
        return url
    }
}

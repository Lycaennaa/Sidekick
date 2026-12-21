import Foundation

extension AppSettings {
    var appLauncherShortcut: GlobalHotKey.Shortcut {
        get {
            storedShortcut(forKey: Key.appLauncherShortcut, fallback: .appLauncher)
        }
        set {
            storeShortcut(
                newValue,
                forKey: Key.appLauncherShortcut,
                current: appLauncherShortcut
            )
        }
    }

    var appLauncherHiddenApplicationPaths: Set<String> {
        get {
            Set(defaults.stringArray(forKey: Key.appLauncherHiddenApplicationPaths) ?? [])
        }
        set {
            let normalized = Set(newValue.filter { !$0.isEmpty })
            guard normalized != appLauncherHiddenApplicationPaths else { return }
            defaults.set(normalized.sorted(), forKey: Key.appLauncherHiddenApplicationPaths)
            onChange?()
        }
    }
    var appLauncherAndroidSDKPath: URL? {
        get {
            guard let path = defaults.string(forKey: Key.appLauncherAndroidSDKPath),
                  !path.isEmpty else {
                return nil
            }
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }
        set {
            let normalizedURL: URL?
            if let newValue {
                guard newValue.isFileURL else { return }
                normalizedURL = newValue.standardizedFileURL
            } else {
                normalizedURL = nil
            }
            guard normalizedURL?.path != appLauncherAndroidSDKPath?.path else { return }
            if let normalizedURL {
                defaults.set(normalizedURL.path, forKey: Key.appLauncherAndroidSDKPath)
            } else {
                defaults.removeObject(forKey: Key.appLauncherAndroidSDKPath)
            }
            onChange?()
        }
    }

}

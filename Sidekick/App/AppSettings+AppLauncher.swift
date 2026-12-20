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
}

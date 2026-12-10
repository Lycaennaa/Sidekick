import Foundation

extension AppSettings {
    var appLauncherShortcut: GlobalHotKey.Shortcut {
        get {
            guard let stored = defaults.dictionary(forKey: Key.appLauncherShortcut),
                  let keyCodeValue = stored["keyCode"] as? Int,
                  let modifiersValue = stored["modifiers"] as? Int,
                  let keyCode = UInt32(exactly: keyCodeValue),
                  let modifiers = UInt32(exactly: modifiersValue),
                  let keyName = stored["keyName"] as? String,
                  let shortcut = GlobalHotKey.Shortcut.recorded(
                    keyCode: keyCode,
                    modifiers: modifiers,
                    keyName: keyName
                  ) else {
                return .appLauncher
            }
            return shortcut
        }
        set {
            guard newValue != appLauncherShortcut else { return }
            defaults.set([
                "keyCode": Int(newValue.keyCode),
                "modifiers": Int(newValue.modifiers),
                "keyName": newValue.keyName
            ], forKey: Key.appLauncherShortcut)
            onChange?()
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

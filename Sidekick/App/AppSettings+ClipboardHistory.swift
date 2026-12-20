import Foundation

private enum ClipboardHistorySettingsKey {
    static let enabled = "clipboardHistoryEnabled"
    static let directPasteEnabled = "clipboardHistoryDirectPasteEnabled"
    static let shortcut = "clipboardHistoryShortcut"
}

extension AppSettings {
    var clipboardHistoryEnabled: Bool {
        get { defaults.object(forKey: ClipboardHistorySettingsKey.enabled) as? Bool ?? true }
        set {
            guard newValue != clipboardHistoryEnabled else { return }
            defaults.set(newValue, forKey: ClipboardHistorySettingsKey.enabled)
            onChange?()
        }
    }

    var clipboardHistoryDirectPasteEnabled: Bool {
        get { defaults.bool(forKey: ClipboardHistorySettingsKey.directPasteEnabled) }
        set {
            guard newValue != clipboardHistoryDirectPasteEnabled else { return }
            defaults.set(newValue, forKey: ClipboardHistorySettingsKey.directPasteEnabled)
            onChange?()
        }
    }

    var clipboardHistoryShortcut: GlobalHotKey.Shortcut {
        get {
            storedShortcut(forKey: ClipboardHistorySettingsKey.shortcut, fallback: .clipboardHistory)
        }
        set {
            storeShortcut(
                newValue,
                forKey: ClipboardHistorySettingsKey.shortcut,
                current: clipboardHistoryShortcut
            )
        }
    }
}

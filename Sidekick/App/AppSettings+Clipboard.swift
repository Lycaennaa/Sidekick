import Foundation

extension AppSettings {
    var clipboardTokenCountsEnabled: Bool {
        get { defaults.bool(forKey: Key.clipboardTokenCountsEnabled) }
        set {
            guard newValue != clipboardTokenCountsEnabled else { return }
            defaults.set(newValue, forKey: Key.clipboardTokenCountsEnabled)
            onChange?()
        }
    }
}

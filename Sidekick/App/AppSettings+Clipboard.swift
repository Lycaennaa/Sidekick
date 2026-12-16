import Foundation

extension AppSettings {
    static let clipboardImageConversionAutoDeleteMinuteRange = 1...60
    static let defaultClipboardImageConversionAutoDeleteMinutes = 1

    var clipboardImageConversionAutoDeleteEnabled: Bool {
        get { defaults.bool(forKey: Key.clipboardImageConversionAutoDeleteEnabled) }
        set {
            guard newValue != clipboardImageConversionAutoDeleteEnabled else { return }
            defaults.set(newValue, forKey: Key.clipboardImageConversionAutoDeleteEnabled)
            onChange?()
        }
    }

    var clipboardImageConversionAutoDeleteMinutes: Int {
        get {
            let range = Self.clipboardImageConversionAutoDeleteMinuteRange
            let storedMinutes = defaults.integer(forKey: Key.clipboardImageConversionAutoDeleteMinutes)
            return min(max(storedMinutes, range.lowerBound), range.upperBound)
        }
        set {
            let range = Self.clipboardImageConversionAutoDeleteMinuteRange
            let normalized = min(max(newValue, range.lowerBound), range.upperBound)
            guard normalized != clipboardImageConversionAutoDeleteMinutes else { return }
            defaults.set(normalized, forKey: Key.clipboardImageConversionAutoDeleteMinutes)
            onChange?()
        }
    }

    var clipboardImageConversionAutoDeleteInterval: TimeInterval? {
        guard clipboardImageConversionAutoDeleteEnabled else { return nil }
        return TimeInterval(clipboardImageConversionAutoDeleteMinutes * 60)
    }

    var clipboardTokenCountsEnabled: Bool {
        get { defaults.bool(forKey: Key.clipboardTokenCountsEnabled) }
        set {
            guard newValue != clipboardTokenCountsEnabled else { return }
            defaults.set(newValue, forKey: Key.clipboardTokenCountsEnabled)
            onChange?()
        }
    }
}

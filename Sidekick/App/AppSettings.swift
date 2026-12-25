import Foundation

func shouldSuppressClipboardToast(
    sourceApplicationBundleIdentifier: String?,
    excludedBundleIdentifiers: Set<String>
) -> Bool {
    guard let sourceApplicationBundleIdentifier else { return false }
    return excludedBundleIdentifiers.contains(sourceApplicationBundleIdentifier)
}

@MainActor
final class AppSettings {
    static let toastDurationPresets: [TimeInterval] = [1.5, 2.5, 4, 6]
    static let defaultToastDuration: TimeInterval = 2.5

    var onChange: (() -> Void)?
    var onAppearanceChange: (() -> Void)?
    var onTwitchSettingsChange: (() -> Void)?

    static let defaultScreenshotFilenameTemplate = ScreenshotFilenameTemplate.defaultTemplate
    static var defaultScreenshotSaveDirectoryURL: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Pictures", isDirectory: true)
    }

    enum Key {
        static let clipboardToastEnabled = "clipboardToastEnabled"
        static let clipboardTokenCountsEnabled = "clipboardTokenCountsEnabled"
        static let twitchNotificationsEnabled = "twitchNotificationsEnabled"
        static let twitchNotificationChannelMode = "twitchNotificationChannelMode"
        static let twitchSelectedChannelIDs = "twitchSelectedChannelIDs"
        static let twitchChannelSelections = "twitchChannelSelections"
        static let twitchKeepChannelSelectionsBetweenModes = "twitchKeepChannelSelectionsBetweenModes"
        static let twitchOAuthClientID = "twitchOAuthClientID"
        static let excludedToastApplicationBundleIdentifiers = "excludedToastApplicationBundleIdentifiers"
        static let clipboardImageQuality = "clipboardImageQuality"
        static let screenshotImageQuality = "screenshotImageQuality"
        static let toastDuration = "toastDuration"
        static let imageConversionEnabled = "imageConversionEnabled"
        static let automaticImageConversionEnabled = "automaticImageConversionEnabled"
        static let imageOutputFormat = "imageOutputFormat"
        static let clipboardImageConversionAutoDeleteEnabled = "clipboardImageConversionAutoDeleteEnabled"
        static let clipboardImageConversionAutoDeleteMinutes = "clipboardImageConversionAutoDeleteMinutes"
        static let markdownClipboardCleanerEnabled = "markdownClipboardCleanerEnabled"
        static let clearURLsClipboardEnabled = "clearURLsClipboardEnabled"
        static let microphoneToastEnabled = "microphoneToastEnabled"
        static let clipboardImageOpeningApplicationPath = "clipboardImageOpeningApplicationPath"
        static let finderImageBackgroundRemovalModelPath = "finderImageBackgroundRemovalModelPath"
        static let finderVoiceIsolationModelPath = "finderVoiceIsolationModelPath"
        static let mlModelLibraryEnabled = "mlModelLibraryEnabled"
        static let ben3Quant = "ben3Quant"
        static let voiceIsolationQuant = "voiceIsolationQuant"
        static let screenshotSaveDirectoryPath = "screenshotSaveDirectoryPath"
        static let screenshotFilenameTemplate = "screenshotFilenameTemplate"
        static let screenshotCursorIncludedByDefault = "screenshotCursorIncludedByDefault"
        static let screenshotCopyAsOutputFormat = "screenshotCopyAsOutputFormat"
        static let screenshotSaveAndCopyShortcut = "screenshotSaveAndCopyShortcut"
        static let clipboardImageConversionShortcut = "clipboardImageConversionShortcut"
        static let cleanMarkdownShortcut = "cleanMarkdownShortcut"
        static let appLauncherShortcut = "appLauncherShortcut"
        static let appLauncherHiddenApplicationPaths = "appLauncherHiddenApplicationPaths"
        static let appLauncherAndroidSDKPath = "appLauncherAndroidSDKPath"
        static let musicAutoLaunchBlockingEnabled = "musicAutoLaunchBlockingEnabled"
        static let musicAutoLaunchReplacementURL = "musicAutoLaunchReplacementURL"
        static let appearance = "appearance"
    }

    private static func migrateFormatSettings(in defaults: UserDefaults) {
        for (legacyKey, currentKey) in [
            ("webPClipboardConverterEnabled", Key.imageConversionEnabled),
            ("clipboardImageAutoConvertToWebPEnabled", Key.automaticImageConversionEnabled),
            ("screenshotCopyAsWebP", Key.screenshotCopyAsOutputFormat)
        ] {
            if let value = defaults.object(forKey: legacyKey) {
                defaults.set(value, forKey: currentKey)
            }
            defaults.removeObject(forKey: legacyKey)
        }
    }

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {

        self.defaults = defaults
        Self.migrateFormatSettings(in: defaults)
        defaults.register(defaults: [
            Key.clipboardToastEnabled: true,
            Key.clipboardTokenCountsEnabled: false,
            Key.excludedToastApplicationBundleIdentifiers: [String](),
            Key.toastDuration: Self.defaultToastDuration,
            TwitchToastTiming.key: Self.defaultTwitchToastDuration,
            TwitchPollFrequency.key: TwitchPollFrequency.defaultInterval,
            Key.clipboardImageQuality: ClipboardImageConversionPolicy.quality,
            Key.screenshotImageQuality: ClipboardImageConversionPolicy.screenshotQuality,
            Key.imageConversionEnabled: true,
            Key.imageOutputFormat: ClipboardImageFormat.webP.rawValue,
            Key.clipboardImageConversionAutoDeleteEnabled: true,
            Key.clipboardImageConversionAutoDeleteMinutes: Self.defaultClipboardImageConversionAutoDeleteMinutes,
            Key.markdownClipboardCleanerEnabled: true,
            Key.clearURLsClipboardEnabled: true,
            Key.microphoneToastEnabled: true,
            Key.twitchNotificationsEnabled: false,
            Key.screenshotCursorIncludedByDefault: false,
            Key.screenshotCopyAsOutputFormat: false,
            Key.screenshotSaveDirectoryPath: Self.defaultScreenshotSaveDirectoryURL.path,
            Key.screenshotFilenameTemplate: Self.defaultScreenshotFilenameTemplate,
            Key.appearance: AppAppearance.system.rawValue,
            Key.musicAutoLaunchBlockingEnabled: false
        ])

        let storedDuration = defaults.double(forKey: Key.toastDuration)
        if !storedDuration.isFinite || storedDuration <= 0 {
            defaults.set(Self.defaultToastDuration, forKey: Key.toastDuration)
        }
        let storedPollInterval = defaults.double(forKey: TwitchPollFrequency.key)
        let normalizedPollInterval = TwitchPollFrequency.normalized(storedPollInterval)
        if normalizedPollInterval != storedPollInterval {
            defaults.set(normalizedPollInterval, forKey: TwitchPollFrequency.key)
        }
    }

    var clipboardToastEnabled: Bool {
        get { defaults.bool(forKey: Key.clipboardToastEnabled) }
        set {
            guard newValue != clipboardToastEnabled else { return }
            defaults.set(newValue, forKey: Key.clipboardToastEnabled)
            onChange?()
        }
    }

    var twitchNotificationsEnabled: Bool {
        get { defaults.bool(forKey: Key.twitchNotificationsEnabled) }
        set {
            guard newValue != twitchNotificationsEnabled else { return }
            defaults.set(newValue, forKey: Key.twitchNotificationsEnabled)
            onChange?()
            onTwitchSettingsChange?()
        }
    }

    var twitchNotificationChannelMode: TwitchNotificationChannelMode {
        get {
            defaults.string(forKey: Key.twitchNotificationChannelMode)
                .flatMap(TwitchNotificationChannelMode.init(rawValue:)) ?? .all
        }
        set {
            guard newValue != twitchNotificationChannelMode else { return }
            defaults.set(newValue.rawValue, forKey: Key.twitchNotificationChannelMode)
        }
    }

    var twitchKeepChannelSelectionsBetweenModes: Bool {
        defaults.bool(forKey: Key.twitchKeepChannelSelectionsBetweenModes)
    }

    func twitchSelectedChannelIDs(for mode: TwitchNotificationChannelMode) -> Set<String> {
        guard mode != .all else { return [] }
        return channelSelectionsByMode[mode.rawValue] ?? []
    }

    func setTwitchSelectedChannelIDs(_ channelIDs: Set<String>, for mode: TwitchNotificationChannelMode) {
        guard mode != .all else { return }
        let normalized = Set(channelIDs.lazy.filter { !$0.isEmpty })
        var selections = channelSelectionsByMode
        let modesToUpdate = twitchKeepChannelSelectionsBetweenModes
            ? Self.checkableTwitchChannelModes
            : [mode]
        guard modesToUpdate.contains(where: { selections[$0.rawValue, default: []] != normalized }) else {
            return
        }
        for selectionMode in modesToUpdate {
            selections[selectionMode.rawValue] = normalized
        }
        saveTwitchChannelSelections(selections)
    }

    func setTwitchKeepChannelSelectionsBetweenModes(
        _ enabled: Bool,
        using mode: TwitchNotificationChannelMode
    ) {
        guard mode != .all, enabled != twitchKeepChannelSelectionsBetweenModes else { return }
        if enabled {
            let selectedIDs = twitchSelectedChannelIDs(for: mode)
            var selections = channelSelectionsByMode
            for selectionMode in Self.checkableTwitchChannelModes {
                selections[selectionMode.rawValue] = selectedIDs
            }
            saveTwitchChannelSelections(selections)
        }
        defaults.set(enabled, forKey: Key.twitchKeepChannelSelectionsBetweenModes)
    }

    func pruneTwitchChannelSelections(keeping channelIDs: Set<String>) {
        var selections = channelSelectionsByMode
        var didChange = false
        for mode in Self.checkableTwitchChannelModes {
            let key = mode.rawValue
            let currentIDs = selections[key, default: []]
            let remainingIDs = currentIDs.intersection(channelIDs)
            guard remainingIDs != currentIDs else { continue }
            selections[key] = remainingIDs
            didChange = true
        }
        guard didChange else { return }
        saveTwitchChannelSelections(selections)
    }

    private static let checkableTwitchChannelModes: [TwitchNotificationChannelMode] = [
        .allExceptSelected,
        .onlySelected
    ]

    private var channelSelectionsByMode: [String: Set<String>] {
        if let stored = defaults.dictionary(forKey: Key.twitchChannelSelections) as? [String: [String]] {
            return Dictionary(uniqueKeysWithValues: Self.checkableTwitchChannelModes.map {
                ($0.rawValue, Set(stored[$0.rawValue] ?? []))
            })
        }
        let legacyIDs = Set(defaults.stringArray(forKey: Key.twitchSelectedChannelIDs) ?? [])
        return Dictionary(uniqueKeysWithValues: Self.checkableTwitchChannelModes.map {
            ($0.rawValue, legacyIDs)
        })
    }

    private func saveTwitchChannelSelections(_ selections: [String: Set<String>]) {
        let stored = Dictionary(uniqueKeysWithValues: Self.checkableTwitchChannelModes.map {
            ($0.rawValue, selections[$0.rawValue, default: []].sorted())
        })
        defaults.set(stored, forKey: Key.twitchChannelSelections)
        defaults.removeObject(forKey: Key.twitchSelectedChannelIDs)
    }
    var twitchOAuthClientID: String {
        get { defaults.string(forKey: Key.twitchOAuthClientID) ?? "" }
        set {
            let normalized = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard normalized != twitchOAuthClientID else { return }
            if normalized.isEmpty {
                defaults.removeObject(forKey: Key.twitchOAuthClientID)
            } else {
                defaults.set(normalized, forKey: Key.twitchOAuthClientID)
            }
            onChange?()
            onTwitchSettingsChange?()
        }
    }

    var appearance: AppAppearance {
        get {
            guard let rawValue = defaults.string(forKey: Key.appearance) else { return .system }
            return AppAppearance(rawValue: rawValue) ?? .system
        }
        set {
            guard newValue != appearance else { return }
            defaults.set(newValue.rawValue, forKey: Key.appearance)
            onAppearanceChange?()
        }
    }

    var markdownClipboardCleanerEnabled: Bool {
        get { defaults.bool(forKey: Key.markdownClipboardCleanerEnabled) }
        set {
            guard newValue != markdownClipboardCleanerEnabled else { return }
            defaults.set(newValue, forKey: Key.markdownClipboardCleanerEnabled)
            onChange?()
        }
    }

    var microphoneToastEnabled: Bool {
        get { defaults.bool(forKey: Key.microphoneToastEnabled) }
        set {
            guard newValue != microphoneToastEnabled else { return }
            defaults.set(newValue, forKey: Key.microphoneToastEnabled)
            onChange?()
        }
    }

    var clearURLsClipboardEnabled: Bool {
        get { defaults.bool(forKey: Key.clearURLsClipboardEnabled) }
        set {
            guard newValue != clearURLsClipboardEnabled else { return }
            defaults.set(newValue, forKey: Key.clearURLsClipboardEnabled)
            onChange?()
        }
    }

    var screenshotCursorIncludedByDefault: Bool {
        get { defaults.bool(forKey: Key.screenshotCursorIncludedByDefault) }
        set {
            guard newValue != screenshotCursorIncludedByDefault else { return }
            defaults.set(newValue, forKey: Key.screenshotCursorIncludedByDefault)
            onChange?()
        }
    }

    var screenshotSaveDirectoryURL: URL {
        get {
            URL(fileURLWithPath: defaults.string(forKey: Key.screenshotSaveDirectoryPath)
                ?? Self.defaultScreenshotSaveDirectoryURL.path, isDirectory: true)
        }
        set {
            guard newValue.isFileURL else { return }
            let normalizedURL = newValue.standardizedFileURL
            guard normalizedURL.path != screenshotSaveDirectoryURL.path else { return }
            defaults.set(normalizedURL.path, forKey: Key.screenshotSaveDirectoryPath)
            onChange?()
        }
    }

    var screenshotFilenameTemplate: String {
        get {
            defaults.string(forKey: Key.screenshotFilenameTemplate)
                ?? Self.defaultScreenshotFilenameTemplate
        }
        set {
            let normalized = newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? Self.defaultScreenshotFilenameTemplate
                : newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard normalized != screenshotFilenameTemplate else { return }
            defaults.set(normalized, forKey: Key.screenshotFilenameTemplate)
            onChange?()
        }
    }

    var screenshotSaveAndCopyShortcut: GlobalHotKey.Shortcut {
        get {
            storedShortcut(
                forKey: Key.screenshotSaveAndCopyShortcut,
                fallback: .screenshotSaveAndClipboard
            )
        }
        set {
            storeShortcut(
                newValue,
                forKey: Key.screenshotSaveAndCopyShortcut,
                current: screenshotSaveAndCopyShortcut
            )
        }
    }

    var clipboardImageConversionShortcut: GlobalHotKey.Shortcut {
        get {
            storedShortcut(
                forKey: Key.clipboardImageConversionShortcut,
                fallback: .clipboardImageConversion
            )
        }
        set {
            storeShortcut(
                newValue,
                forKey: Key.clipboardImageConversionShortcut,
                current: clipboardImageConversionShortcut
            )
        }
    }

    var cleanMarkdownShortcut: GlobalHotKey.Shortcut {
        get {
            storedShortcut(
                forKey: Key.cleanMarkdownShortcut,
                fallback: .cleanMarkdown
            )
        }
        set {
            storeShortcut(
                newValue,
                forKey: Key.cleanMarkdownShortcut,
                current: cleanMarkdownShortcut
            )
        }
    }

    var excludedToastApplicationBundleIdentifiers: Set<String> {
        get {
            Set(defaults.stringArray(forKey: Key.excludedToastApplicationBundleIdentifiers) ?? [])
        }
        set {
            let normalized = Set(newValue.lazy.filter { !$0.isEmpty })
            guard normalized != excludedToastApplicationBundleIdentifiers else { return }
            defaults.set(normalized.sorted(), forKey: Key.excludedToastApplicationBundleIdentifiers)
            onChange?()
        }
    }

    private static func validatedApplicationURL(_ url: URL) -> URL? {
        guard url.pathExtension.caseInsensitiveCompare("app") == .orderedSame,
              (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              let bundle = Bundle(url: url),
              (bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String) == "APPL",
              bundle.bundleIdentifier?.isEmpty == false,
              let executableURL = bundle.executableURL,
              (try? executableURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            return nil
        }
        return url.standardizedFileURL
    }

    var clipboardImageOpeningApplicationURL: URL? {
        get {
            guard let path = defaults.string(forKey: Key.clipboardImageOpeningApplicationPath),
                  !path.isEmpty else {
                return nil
            }
            return Self.validatedApplicationURL(URL(fileURLWithPath: path))
        }
        set {
            let normalizedURL: URL?
            if let newValue {
                guard let validatedURL = Self.validatedApplicationURL(newValue) else { return }
                normalizedURL = validatedURL
            } else {
                normalizedURL = nil
            }
            let storedPath = defaults.string(forKey: Key.clipboardImageOpeningApplicationPath)
            guard normalizedURL?.path != storedPath else {
                return
            }
            if let normalizedURL {
                defaults.set(normalizedURL.path, forKey: Key.clipboardImageOpeningApplicationPath)
            } else {
                defaults.removeObject(forKey: Key.clipboardImageOpeningApplicationPath)
            }
            onChange?()
        }
    }
    var finderImageBackgroundRemovalModelURL: URL? {
        get {
            guard let path = defaults.string(forKey: Key.finderImageBackgroundRemovalModelPath),
                  !path.isEmpty else {
                return nil
            }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard url.pathExtension.caseInsensitiveCompare("ben3") == .orderedSame else {
                return nil
            }
            return url
        }
        set {
            let normalizedURL: URL?
            if let newValue {
                guard newValue.isFileURL,
                      newValue.pathExtension.caseInsensitiveCompare("ben3") == .orderedSame else {
                    return
                }
                normalizedURL = newValue.standardizedFileURL
            } else {
                normalizedURL = nil
            }
            let storedPath = defaults.string(forKey: Key.finderImageBackgroundRemovalModelPath)
            guard normalizedURL?.path != storedPath else { return }
            if let normalizedURL {
                defaults.set(normalizedURL.path, forKey: Key.finderImageBackgroundRemovalModelPath)
            } else {
                defaults.removeObject(forKey: Key.finderImageBackgroundRemovalModelPath)
            }
            onChange?()
        }
    }

    var finderVoiceIsolationModelURL: URL? {
        get {
            guard let path = defaults.string(forKey: Key.finderVoiceIsolationModelPath),
                  !path.isEmpty else {
                return nil
            }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard url.pathExtension.caseInsensitiveCompare("wvi") == .orderedSame else {
                return nil
            }
            return url
        }
        set {
            let normalizedURL: URL?
            if let newValue {
                guard newValue.isFileURL,
                      newValue.pathExtension.caseInsensitiveCompare("wvi") == .orderedSame else {
                    return
                }
                normalizedURL = newValue.standardizedFileURL
            } else {
                normalizedURL = nil
            }
            let storedPath = defaults.string(forKey: Key.finderVoiceIsolationModelPath)
            guard normalizedURL?.path != storedPath else { return }
            if let normalizedURL {
                defaults.set(normalizedURL.path, forKey: Key.finderVoiceIsolationModelPath)
            } else {
                defaults.removeObject(forKey: Key.finderVoiceIsolationModelPath)
            }
            onChange?()
        }
    }

    var mlModelLibraryEnabled: Bool {
        get { defaults.object(forKey: Key.mlModelLibraryEnabled) as? Bool ?? false }
        set {
            guard newValue != mlModelLibraryEnabled else { return }
            defaults.set(newValue, forKey: Key.mlModelLibraryEnabled)
            onChange?()
        }
    }
    /// Selected BEN3 download quant. Defaults to fp16, matching the
    /// historical automatic download.
    var ben3Quant: BEN3Quant {
        get { BEN3Quant(rawValue: defaults.string(forKey: Key.ben3Quant) ?? "") ?? .fp16 }
        set {
            guard newValue != ben3Quant else { return }
            defaults.set(newValue.rawValue, forKey: Key.ben3Quant)
            onChange?()
        }
    }

    /// Selected voice-isolation download quant. Defaults to q8, matching
    /// the historical automatic conversion.
    var voiceIsolationQuant: VoiceIsolationQuant {
        get { VoiceIsolationQuant(rawValue: defaults.string(forKey: Key.voiceIsolationQuant) ?? "") ?? .q8 }
        set {
            guard newValue != voiceIsolationQuant else { return }
            defaults.set(newValue.rawValue, forKey: Key.voiceIsolationQuant)
            onChange?()
        }
    }

    static func isReadableVoiceIsolationModel(_ url: URL) -> Bool {
        url.pathExtension.caseInsensitiveCompare("wvi") == .orderedSame
            && FileManager.default.isReadableFile(atPath: url.path)
            && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

}

extension AppSettings {
    var imageConversionEnabled: Bool {
        get { defaults.bool(forKey: Key.imageConversionEnabled) }
        set {
            guard newValue != imageConversionEnabled else { return }
            defaults.set(newValue, forKey: Key.imageConversionEnabled)
            onChange?()
        }
    }
    var screenshotCopyAsOutputFormat: Bool {
        get { defaults.bool(forKey: Key.screenshotCopyAsOutputFormat) }
        set {
            guard newValue != screenshotCopyAsOutputFormat else { return }
            defaults.set(newValue, forKey: Key.screenshotCopyAsOutputFormat)
            onChange?()
        }
    }
    var automaticImageConversionEnabled: Bool {
        get { defaults.bool(forKey: Key.automaticImageConversionEnabled) }
        set {
            guard newValue != automaticImageConversionEnabled else { return }
            defaults.set(newValue, forKey: Key.automaticImageConversionEnabled)
            onChange?()
        }
    }

    var imageOutputFormat: ClipboardImageFormat {
        get {
            let storedFormat = defaults.string(forKey: Key.imageOutputFormat)
                .flatMap(ClipboardImageFormat.init(rawValue:)) ?? .webP
            return storedFormat.isAvailableForEncoding ? storedFormat : .webP
        }
        set {
            let storedFormat = defaults.string(forKey: Key.imageOutputFormat)
                .flatMap(ClipboardImageFormat.init(rawValue:)) ?? .webP
            guard newValue != storedFormat else { return }
            let previousFormat = imageOutputFormat
            defaults.set(newValue.rawValue, forKey: Key.imageOutputFormat)
            guard imageOutputFormat != previousFormat else { return }
            onChange?()
        }
    }
}

enum AppGlobalShortcutOwner {
    case appLauncher
    case clipboardHistory
    case screenshotSaveAndCopy
    case clipboardImageConversion
    case cleanMarkdown
}

extension AppSettings {
    func storedShortcut(
        forKey key: String,
        fallback: GlobalHotKey.Shortcut
    ) -> GlobalHotKey.Shortcut {
        guard let stored = defaults.dictionary(forKey: key),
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
            return fallback
        }
        return shortcut
    }

    func storeShortcut(
        _ shortcut: GlobalHotKey.Shortcut,
        forKey key: String,
        current: GlobalHotKey.Shortcut
    ) {
        guard shortcut != current else { return }
        defaults.set([
            "keyCode": Int(shortcut.keyCode),
            "modifiers": Int(shortcut.modifiers),
            "keyName": shortcut.keyName
        ], forKey: key)
        onChange?()
    }

    func shortcutConflictsWithSidekickShortcut(
        _ shortcut: GlobalHotKey.Shortcut,
        excluding owner: AppGlobalShortcutOwner
    ) -> Bool {
        if owner != .screenshotSaveAndCopy,
           shortcut.hasSameChord(as: screenshotSaveAndCopyShortcut) {
            return true
        }
        if owner != .clipboardImageConversion,
           shortcut.hasSameChord(as: clipboardImageConversionShortcut) {
            return true
        }
        if owner != .cleanMarkdown,
           shortcut.hasSameChord(as: cleanMarkdownShortcut) {
            return true
        }
        if owner != .appLauncher, shortcut.hasSameChord(as: appLauncherShortcut) {
            return true
        }
        return owner != .clipboardHistory
            && shortcut.hasSameChord(as: clipboardHistoryShortcut)
    }
}

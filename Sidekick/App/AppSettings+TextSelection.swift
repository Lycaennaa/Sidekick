import Foundation

private enum TextSelectionSettingsKey {
    static let words = "selectionWordCountsEnabled"
    static let characters = "selectionCharacterCountsEnabled"
    static let tokens = "selectionTokenCountsEnabled"
    static let excludedApplications = "excludedSelectionApplicationBundleIdentifiers"
    static let actionOrder = "selectionActionOrder"
    static let enabledActions = "selectionEnabledActions"
    static let enabledActionsMigrationVersion = "selectionEnabledActionsMigrationVersion"
    static let currentEnabledActionsMigrationVersion = 1
    static let searchEngine = "selectionSearchEngine"
}

@MainActor
extension AppSettings {
    var selectionWordCountsEnabled: Bool {
        get { defaults.object(forKey: TextSelectionSettingsKey.words) as? Bool ?? true }
        set {
            guard newValue != selectionWordCountsEnabled else { return }
            defaults.set(newValue, forKey: TextSelectionSettingsKey.words)
            onChange?()
        }
    }

    var selectionCharacterCountsEnabled: Bool {
        get { defaults.object(forKey: TextSelectionSettingsKey.characters) as? Bool ?? true }
        set {
            guard newValue != selectionCharacterCountsEnabled else { return }
            defaults.set(newValue, forKey: TextSelectionSettingsKey.characters)
            onChange?()
        }
    }

    var selectionTokenCountsEnabled: Bool {
        get { defaults.object(forKey: TextSelectionSettingsKey.tokens) as? Bool ?? true }
        set {
            guard newValue != selectionTokenCountsEnabled else { return }
            defaults.set(newValue, forKey: TextSelectionSettingsKey.tokens)
            onChange?()
        }
    }
    var selectionActionOrder: [TextSelectionAction] {
        get {
            guard let rawValues = defaults.stringArray(forKey: TextSelectionSettingsKey.actionOrder) else {
                return TextSelectionAction.defaultOrder
            }
            return completeActionOrder(rawValues.compactMap(TextSelectionAction.init(rawValue:)))
        }
        set {
            let normalized = completeActionOrder(newValue)
            guard normalized != selectionActionOrder else { return }
            defaults.set(normalized.map(\.rawValue), forKey: TextSelectionSettingsKey.actionOrder)
            onChange?()
        }
    }

    var selectionEnabledActions: Set<TextSelectionAction> {
        get {
            guard let rawValues = defaults.stringArray(forKey: TextSelectionSettingsKey.enabledActions) else {
                return Set(TextSelectionAction.allCases)
            }
            var values = Set(rawValues)
            if defaults.integer(forKey: TextSelectionSettingsKey.enabledActionsMigrationVersion)
                < TextSelectionSettingsKey.currentEnabledActionsMigrationVersion {
                values.insert(TextSelectionAction.openInFinder.rawValue)
            }
            return Set(TextSelectionAction.allCases.filter { values.contains($0.rawValue) })
        }
        set {
            let normalized = Set(TextSelectionAction.allCases.filter { newValue.contains($0) })
            guard normalized != selectionEnabledActions else { return }
            defaults.set(
                TextSelectionAction.allCases.filter { normalized.contains($0) }.map(\.rawValue),
                forKey: TextSelectionSettingsKey.enabledActions
            )
            defaults.set(
                TextSelectionSettingsKey.currentEnabledActionsMigrationVersion,
                forKey: TextSelectionSettingsKey.enabledActionsMigrationVersion
            )
            onChange?()
        }
    }

    var selectionSearchEngine: TextSelectionSearchEngine {
        get {
            TextSelectionSearchEngine(
                rawValue: defaults.string(forKey: TextSelectionSettingsKey.searchEngine) ?? ""
            ) ?? .google
        }
        set {
            guard newValue != selectionSearchEngine else { return }
            defaults.set(newValue.rawValue, forKey: TextSelectionSettingsKey.searchEngine)
            onChange?()
        }
    }

    private func completeActionOrder(_ actions: [TextSelectionAction]) -> [TextSelectionAction] {
        var result: [TextSelectionAction] = []
        for action in actions where !result.contains(action) {
            result.append(action)
        }
        for action in TextSelectionAction.defaultOrder where !result.contains(action) {
            result.append(action)
        }
        return result
    }

    var excludedSelectionApplicationBundleIdentifiers: Set<String> {
        get {
            Set(defaults.stringArray(
                forKey: TextSelectionSettingsKey.excludedApplications
            ) ?? [])
        }
        set {
            let normalized = Set(newValue.lazy.filter { !$0.isEmpty })
            guard normalized != excludedSelectionApplicationBundleIdentifiers else { return }
            defaults.set(
                normalized.sorted(),
                forKey: TextSelectionSettingsKey.excludedApplications
            )
            onChange?()
        }
    }
}
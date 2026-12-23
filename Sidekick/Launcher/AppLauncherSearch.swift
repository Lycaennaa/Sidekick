import Foundation

enum AppLauncherSearch {
    private struct MatchScore: Comparable {
        let category: Int
        let start: Int
        let skippedCharacters: Int

        static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.category != rhs.category { return lhs.category < rhs.category }
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.skippedCharacters < rhs.skippedCharacters
        }
    }

    private struct ScoredResult<Value> {
        let value: Value
        let name: String
        let id: String
        let score: MatchScore
    }

    static func results(
        for query: String,
        in applications: [AppLauncherApplication]
    ) -> [AppLauncherApplication] {
        rankedResults(for: query, in: applications, name: { $0.name }, id: { $0.id })
    }

    static func androidEmulatorResults(
        for query: String,
        in emulators: [AppLauncherAndroidEmulator]
    ) -> [AppLauncherAndroidEmulator] {
        let normalizedQuery = normalize(query)
        if normalizedQuery == "android" || normalizedQuery == "avd" {
            return emulators.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
        return rankedResults(for: query, in: emulators, name: { $0.name }, id: { $0.id })
    }

    private static func rankedResults<Item>(
        for query: String,
        in items: [Item],
        name: (Item) -> String,
        id: (Item) -> String
    ) -> [Item] {
        let normalizedQuery = normalize(query)
        guard !normalizedQuery.isEmpty else { return [] }

        return items.compactMap { item -> ScoredResult<Item>? in
            let itemName = name(item)
            guard let score = score(normalizedQuery, against: normalizedName(itemName)) else { return nil }
            return ScoredResult(value: item, name: itemName, id: id(item), score: score)
        }
        .sorted(by: isBetterMatch)
        .map(\.value)
    }
    static func matches(_ query: String, against text: String) -> Bool {
        let normalizedQuery = normalize(query)
        guard !normalizedQuery.isEmpty else { return false }
        return score(normalizedQuery, against: normalize(text)) != nil
    }

    private static func isBetterMatch<Value>(
        _ lhs: ScoredResult<Value>,
        _ rhs: ScoredResult<Value>
    ) -> Bool {
        if lhs.score != rhs.score { return lhs.score < rhs.score }
        let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
        if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
        return lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending
    }

    private static func score(_ query: String, against name: String) -> MatchScore? {
        guard !name.isEmpty else { return nil }
        if query == name {
            return MatchScore(category: 0, start: 0, skippedCharacters: 0)
        }
        if name.hasPrefix(query) {
            return MatchScore(category: 1, start: 0, skippedCharacters: 0)
        }
        if let range = name.range(of: query) {
            return MatchScore(
                category: 2,
                start: name.distance(from: name.startIndex, to: range.lowerBound),
                skippedCharacters: 0
            )
        }
        return subsequenceScore(query, in: name)
    }

    private static func subsequenceScore(_ query: String, in name: String) -> MatchScore? {
        let queryCharacters = Array(query)
        let nameCharacters = Array(name)
        var searchIndex = 0
        var firstMatch: Int?
        var previousMatch = -1
        var skippedCharacters = 0

        for queryCharacter in queryCharacters {
            guard let matchIndex = nameCharacters[searchIndex...]
                .firstIndex(of: queryCharacter) else {
                return nil
            }
            if firstMatch == nil { firstMatch = matchIndex }
            if previousMatch >= 0 {
                skippedCharacters += matchIndex - previousMatch - 1
            }
            previousMatch = matchIndex
            searchIndex = matchIndex + 1
        }

        return MatchScore(
            category: 3,
            start: firstMatch ?? 0,
            skippedCharacters: skippedCharacters
        )
    }

    private static func normalize(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    // Folding (ICU) dominates search cost; app/emulator names change only
    // when the catalog refreshes, so fold each distinct name once.
    private static let normalizedNameCache = BoundedCache<String, String>(capacity: 512)

    private static func normalizedName(_ value: String) -> String {
        normalizedNameCache.value(forKey: value) {
            AppLauncherSearch.normalize(value)
        }
    }
}

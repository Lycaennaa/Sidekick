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

    private struct ScoredApplication {
        let application: AppLauncherApplication
        let score: MatchScore
    }

    static func results(
        for query: String,
        in applications: [AppLauncherApplication]
    ) -> [AppLauncherApplication] {
        let normalizedQuery = normalize(query)
        guard !normalizedQuery.isEmpty else { return [] }

        return applications.compactMap { application in
            guard let score = score(
                normalizedQuery,
                against: normalize(application.name)
            ) else {
                return nil
            }
            return ScoredApplication(application: application, score: score)
        }
        .sorted(by: isBetterMatch)
        .map(\.application)
    }
    static func matches(_ query: String, against text: String) -> Bool {
        let normalizedQuery = normalize(query)
        guard !normalizedQuery.isEmpty else { return false }
        return score(normalizedQuery, against: normalize(text)) != nil
    }

    private static func isBetterMatch(
        _ lhs: ScoredApplication,
        _ rhs: ScoredApplication
    ) -> Bool {
        if lhs.score != rhs.score { return lhs.score < rhs.score }
        let nameOrder = lhs.application.name.localizedStandardCompare(rhs.application.name)
        if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
        return lhs.application.id.localizedStandardCompare(rhs.application.id) == .orderedAscending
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
}

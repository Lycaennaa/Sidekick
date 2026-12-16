import Foundation
import OSLog

struct AppLauncherCalculatorResult: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let query: String
    let answer: String
    let interpretation: String
    let swappedQuery: String?
    let selectionDiscriminator: String?

    var selectionIdentifier: String {
        // Answers can change while a query is open, so identify the parsed meaning and resolved alternative.
        [query, interpretation, swappedQuery ?? "", selectionDiscriminator ?? ""]
            .map { "\($0.utf8.count):\($0)" }
            .joined(separator: "|")
    }

    init(
        id: UUID = UUID(),
        query: String,
        answer: String,
        interpretation: String,
        swappedQuery: String? = nil,
        selectionDiscriminator: String? = nil
    ) {
        self.id = id
        self.query = query
        self.answer = answer
        self.interpretation = interpretation
        self.swappedQuery = swappedQuery
        self.selectionDiscriminator = selectionDiscriminator
    }
}

@MainActor
final class AppLauncherCalculatorHistoryStore {
    private static let key = "appLauncherCalculatorHistory"
    private static let maximumEntryCount = 500
    private static let maximumSerializedBytes = 2_500_000
    private static let logger = Logger(subsystem: "Sidekick", category: "CalculatorHistory")

    private var storedEntries: [AppLauncherCalculatorResult] = []
    private var didLoadEntries = false
    private let defaults: UserDefaults

    var entries: [AppLauncherCalculatorResult] {
        loadIfNeeded()
        return storedEntries
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func record(_ result: AppLauncherCalculatorResult) {
        guard result.query.utf8.count <= 512,
              result.answer.utf8.count <= 2_048,
              result.interpretation.utf8.count <= 2_048,
              (result.swappedQuery?.utf8.count ?? 0) <= 512 else {
            return
        }
        loadIfNeeded()

        var candidateEntries = storedEntries
        candidateEntries.removeAll {
            $0.query == result.query && $0.answer == result.answer && $0.interpretation == result.interpretation
        }
        candidateEntries.insert(result, at: 0)
        guard let persistedEntries = persist(candidateEntries) else { return }
        storedEntries = persistedEntries
    }

    func clear() {
        didLoadEntries = true
        storedEntries = []
        defaults.removeObject(forKey: Self.key)
    }

    private func loadIfNeeded() {
        guard !didLoadEntries else { return }
        didLoadEntries = true
        guard let data = defaults.data(forKey: Self.key) else { return }
        guard data.count <= Self.maximumSerializedBytes else {
            defaults.removeObject(forKey: Self.key)
            Self.logger.error("Discarded oversized calculator history cache.")
            return
        }

        do {
            let decoded = try JSONDecoder().decode([AppLauncherCalculatorResult].self, from: data)
            let boundedEntries = Array(decoded.prefix(Self.maximumEntryCount))
            if decoded.count != boundedEntries.count {
                storedEntries = persist(boundedEntries) ?? boundedEntries
            } else {
                storedEntries = boundedEntries
            }
        } catch {
            defaults.removeObject(forKey: Self.key)
            Self.logger.error("Discarded unreadable calculator history cache.")
        }
    }

    private func persist(_ candidateEntries: [AppLauncherCalculatorResult]) -> [AppLauncherCalculatorResult]? {
        let entries = Array(candidateEntries.prefix(Self.maximumEntryCount))
        let encoder = JSONEncoder()
        func encodedPrefix(_ count: Int) -> Data? {
            try? encoder.encode(Array(entries.prefix(count)))
        }

        guard !entries.isEmpty else {
            guard let data = encodedPrefix(0) else {
                Self.logger.error("Could not encode calculator history cache.")
                return nil
            }
            defaults.set(data, forKey: Self.key)
            return []
        }

        guard let firstEntryData = encodedPrefix(1),
              firstEntryData.count <= Self.maximumSerializedBytes else {
            Self.logger.error("Newest calculator history entry exceeded its storage bound.")
            return nil
        }

        // The candidate is newest-first, so a fitting prefix preserves recency while removing oldest entries.
        var lowerBound = 1
        var upperBound = entries.count
        while lowerBound < upperBound {
            let midpoint = lowerBound + (upperBound - lowerBound + 1) / 2
            guard let data = encodedPrefix(midpoint), data.count <= Self.maximumSerializedBytes else {
                upperBound = midpoint - 1
                continue
            }
            lowerBound = midpoint
        }

        guard let data = encodedPrefix(lowerBound), data.count <= Self.maximumSerializedBytes else {
            Self.logger.error("Could not encode calculator history within its storage bound.")
            return nil
        }
        let persistedEntries = Array(entries.prefix(lowerBound))
        defaults.set(data, forKey: Self.key)
        return persistedEntries
    }
}

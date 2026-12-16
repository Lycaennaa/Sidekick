import Foundation
import XCTest

@MainActor
final class AppLauncherCalculatorTests: XCTestCase {
    private let historyKey = "appLauncherCalculatorHistory"

    func testArithmeticPercentagesAndOfflineUnitConversions() throws {
        XCTAssertEqual(try calculatorResult("18 * (3 + 2)").answer, "90")
        XCTAssertEqual(try calculatorResult("15% tip on 80").answer, "Tip 12 · Total 92")
        XCTAssertEqual(try calculatorResult("5 ft in cm").answer, "5 ft → 152.4 cm")
    }
    func testNumberMagnitudeSuffixesWorkInArithmetic() throws {
        let locale = Locale(identifier: "en_US")
        XCTAssertEqual(try calculatorResult("100k", locale: locale).answer, "100,000")
        XCTAssertEqual(try calculatorResult("1.5m + 2k", locale: locale).answer, "1,502,000")
        XCTAssertEqual(try calculatorResult("2B / 4", locale: locale).answer, "500,000,000")
        XCTAssertEqual(try calculatorResult("1t - 1", locale: locale).answer, "999,999,999,999")
        XCTAssertEqual(try calculatorResult("3mil", locale: locale).answer, "3,000,000")
        XCTAssertEqual(try calculatorResult("2BIL", locale: locale).answer, "2,000,000,000")
        XCTAssertTrue(AppLauncherCalculatorQueryParser.results(for: "100x", locale: locale).isEmpty)
    }

    func testNumberMagnitudeSuffixesRespectDecimalLocale() throws {
        let result = try calculatorResult("1,5k + 2", locale: Locale(identifier: "de_DE"))
        XCTAssertEqual(result.answer, "1.502")
    }

    func testLocaleNumberFormatting() throws {
        let result = try calculatorResult("1,5 + 2", locale: Locale(identifier: "de_DE"))
        XCTAssertEqual(result.answer, "3,5")
    }

    func testTimeZoneMatchesShowAlternativesAndTimeConversionsResolveZones() throws {
        let now = try referenceNow()
        let alternatives = AppLauncherCalculatorQueryParser.results(
            for: "time in CST",
            now: now,
            locale: Locale(identifier: "en_US"),
            timeZone: try utcTimeZone()
        )
        XCTAssertGreaterThan(alternatives.count, 1)
        XCTAssertTrue(alternatives.allSatisfy { $0.interpretation.hasPrefix("Current time in ") })

        let conversion = try calculatorResult("9 am London to New York", now: now)
        XCTAssertTrue(conversion.answer.contains("9:00") && conversion.answer.contains("GMT"))
        XCTAssertTrue(conversion.answer.contains("4:00") && conversion.answer.contains("EST"))
        XCTAssertEqual(conversion.interpretation, "Convert London time to New York time")
    }

    func testGMTUsesFixedOffsetDuringUKDaylightSavingTime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try utcTimeZone()
        let summerNow = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 7, day: 1, hour: 12)))
        let londonTimeZone = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let results = try XCTUnwrap(
            AppLauncherCalculatorTimeZoneParser.results(
                for: "time in GMT",
                now: summerNow,
                locale: Locale(identifier: "en_US"),
                localTimeZone: londonTimeZone
            )
        )

        XCTAssertEqual(results.count, 1)
        XCTAssertTrue(results[0].answer.contains("GMT"))
        XCTAssertFalse(results[0].answer.contains("BST"))
    }

    func testDurationConversionAndUnsupportedQueries() throws {
        let duration = try calculatorResult("90 minutes to hours")
        XCTAssertEqual(duration.interpretation, "Convert duration to hours")
        XCTAssertTrue(AppLauncherCalculatorQueryParser.results(for: "find photos near moon").isEmpty)
        XCTAssertTrue(AppLauncherCalculatorQueryParser.results(for: "9223372036854775808 days to timespan").isEmpty)
    }

    func testYearlessDayCountsResolveAccordingToSinceOrUntilDirection() throws {
        let now = try referenceNow()
        let since = try calculatorResult("days since feb 1", now: now)
        let until = try calculatorResult("days until feb 1", now: now)
        let til = try calculatorResult("days til feb 1", now: now)
        let till = try calculatorResult("days till feb 1", now: now)

        XCTAssertTrue(since.answer.contains("318 days since"))
        XCTAssertTrue(until.answer.contains("47 days until"))
        XCTAssertTrue(til.answer.contains("47 days until"))
        XCTAssertTrue(till.answer.contains("47 days until"))

        let explicitYear = try calculatorResult("days since 2027-02-01", now: now)
        XCTAssertTrue(explicitYear.answer.contains("-47 days since"))
    }

    func testPanelRowsUseTypedIdentifiers() {
        let calculator = storedResult(query: "3 * 4")
        let application = AppLauncherApplication(
            url: URL(fileURLWithPath: "/Applications/Safari.app"),
            name: "Safari",
            bundleIdentifier: "com.apple.Safari"
        )
        let rows: [AppLauncherPanelRow] = [
            .calculator(calculator, isAlternative: false),
            .application(application)
        ]

        XCTAssertEqual(rows[0].identifier, .calculator(calculator.selectionIdentifier))
        XCTAssertEqual(rows[1].identifier, .application(application.id))
    }

    func testCalculatorAlternativeSelectionIdentifierSurvivesRecomputation() throws {
        let now = try referenceNow()
        let laterNow = now.addingTimeInterval(60)
        let locale = Locale(identifier: "en_US")
        let timeZone = try utcTimeZone()
        let firstResults = AppLauncherCalculatorQueryParser.results(
            for: "time in CST",
            now: now,
            locale: locale,
            timeZone: timeZone
        )
        let refreshedResults = AppLauncherCalculatorQueryParser.results(
            for: "time in CST",
            now: laterNow,
            locale: locale,
            timeZone: timeZone
        )
        XCTAssertGreaterThan(firstResults.count, 1)
        XCTAssertGreaterThan(refreshedResults.count, 1)

        let selectedBeforeRefresh = firstResults[1]
        let selectedAfterRefresh = refreshedResults[1]
        XCTAssertNotEqual(selectedBeforeRefresh.answer, selectedAfterRefresh.answer)
        XCTAssertNotEqual(selectedBeforeRefresh.id, selectedAfterRefresh.id)
        XCTAssertEqual(
            AppLauncherPanelRow.calculator(selectedBeforeRefresh, isAlternative: true).identifier,
            AppLauncherPanelRow.calculator(selectedAfterRefresh, isAlternative: true).identifier
        )
    }

    func testTimezoneConversionAlternativesHaveDistinctStableRowIdentifiers() throws {
        let now = try referenceNow()
        let laterNow = now.addingTimeInterval(60)
        let locale = Locale(identifier: "en_US")
        let timeZone = try utcTimeZone()
        let firstResults = AppLauncherCalculatorQueryParser.results(
            for: "9 am EST to CST",
            now: now,
            locale: locale,
            timeZone: timeZone
        )
        let refreshedResults = AppLauncherCalculatorQueryParser.results(
            for: "9 am EST to CST",
            now: laterNow,
            locale: locale,
            timeZone: timeZone
        )
        XCTAssertGreaterThan(firstResults.count, 1)
        XCTAssertEqual(firstResults.count, refreshedResults.count)

        let firstIdentifiers = firstResults.map {
            AppLauncherPanelRow.calculator($0, isAlternative: true).identifier
        }
        let refreshedIdentifiers = refreshedResults.map {
            AppLauncherPanelRow.calculator($0, isAlternative: true).identifier
        }
        XCTAssertEqual(firstIdentifiers, refreshedIdentifiers)
        XCTAssertEqual(Set(firstResults.map(\.selectionIdentifier)).count, firstResults.count)
        XCTAssertNotEqual(firstResults[0].id, refreshedResults[0].id)
    }

    func testHistoryRowsUseSnapshotIdentifiers() {
        let older = AppLauncherCalculatorResult(
            query: "time in GMT",
            answer: "12:00 PM GMT",
            interpretation: "Current time in GMT",
            selectionDiscriminator: "Etc/GMT"
        )
        let newer = AppLauncherCalculatorResult(
            query: older.query,
            answer: "12:01 PM GMT",
            interpretation: older.interpretation,
            selectionDiscriminator: older.selectionDiscriminator
        )
        let rows = [newer, older].map { AppLauncherPanelRow.calculator($0, isAlternative: false) }

        XCTAssertEqual(
            rows[0].selectionIdentifier(isHistoryEntry: false),
            rows[1].selectionIdentifier(isHistoryEntry: false)
        )
        XCTAssertNotEqual(
            rows[0].selectionIdentifier(isHistoryEntry: true),
            rows[1].selectionIdentifier(isHistoryEntry: true)
        )
        let selectedOlderEntry = rows[1].selectionIdentifier(isHistoryEntry: true)
        XCTAssertEqual(
            rows.firstIndex { $0.selectionIdentifier(isHistoryEntry: true) == selectedOlderEntry },
            1
        )
    }

    func testHistoryLoadsPersistedDataOnFirstAccess() throws {
        let (defaults, suiteName) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(try JSONEncoder().encode([storedResult(query: "first")]), forKey: historyKey)
        let store = AppLauncherCalculatorHistoryStore(defaults: defaults)
        defaults.set(try JSONEncoder().encode([storedResult(query: "second")]), forKey: historyKey)

        XCTAssertEqual(store.entries.map(\.query), ["second"])
    }
    func testPanelInitializationDoesNotLoadHistory() throws {
        let (defaults, suiteName) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(try JSONEncoder().encode([storedResult(query: "first")]), forKey: historyKey)
        let store = AppLauncherCalculatorHistoryStore(defaults: defaults)
        let controller = AppLauncherPanelController(calculatorHistory: store)
        XCTAssertNotNil(controller.panel.contentView)

        defaults.set(try JSONEncoder().encode([storedResult(query: "second")]), forKey: historyKey)
        XCTAssertEqual(store.entries.map(\.query), ["second"])
    }

    func testHistoryRecordUsesStandardUserDefaultsByDefault() throws {
        let defaults = UserDefaults.standard
        let previousData = defaults.data(forKey: historyKey)
        defer {
            if let previousData {
                defaults.set(previousData, forKey: historyKey)
            } else {
                defaults.removeObject(forKey: historyKey)
            }
        }
        defaults.removeObject(forKey: historyKey)

        let result = storedResult(query: "default-store-\(UUID().uuidString)")
        AppLauncherCalculatorHistoryStore().record(result)

        let data = try XCTUnwrap(defaults.data(forKey: historyKey))
        let persisted = try JSONDecoder().decode([AppLauncherCalculatorResult].self, from: data)
        XCTAssertEqual(persisted.first?.query, result.query)
    }

    func testHistoryRecordKeepsTheBoundedMostRecentEntries() throws {
        let (defaults, suiteName) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let initialEntries = (0..<500).map { storedResult(query: "entry-\($0)") }
        defaults.set(try JSONEncoder().encode(initialEntries), forKey: historyKey)

        let store = AppLauncherCalculatorHistoryStore(defaults: defaults)
        let newest = storedResult(query: "newest")
        store.record(newest)

        XCTAssertEqual(store.entries.count, 500)
        XCTAssertEqual(store.entries.first?.query, "newest")
        XCTAssertFalse(store.entries.contains { $0.query == "entry-499" })
        let persistedData = try XCTUnwrap(defaults.data(forKey: historyKey))
        let persistedEntries = try JSONDecoder().decode([AppLauncherCalculatorResult].self, from: persistedData)
        XCTAssertEqual(persistedEntries.count, 500)
    }

    func testHistoryRecordEvictsOldestEntriesToStayWithinSerializedByteLimit() throws {
        let (defaults, suiteName) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let maximumSerializedBytes = 2_500_000
        func maximumSizedResult(queryPrefix: String) -> AppLauncherCalculatorResult {
            let query = queryPrefix + String(repeating: "q", count: 512 - queryPrefix.utf8.count)
            return AppLauncherCalculatorResult(
                query: query,
                answer: String(repeating: "a", count: 2_048),
                interpretation: String(repeating: "i", count: 2_048),
                swappedQuery: String(repeating: "s", count: 512)
            )
        }

        let candidates = (0..<500).map { maximumSizedResult(queryPrefix: "entry-\($0)") }
        let newest = maximumSizedResult(queryPrefix: "newest")
        let encoder = JSONEncoder()
        var lowerBound = 1
        var upperBound = 499
        while lowerBound < upperBound {
            let midpoint = lowerBound + (upperBound - lowerBound + 1) / 2
            let data = try encoder.encode(Array(candidates.prefix(midpoint)))
            if data.count <= maximumSerializedBytes {
                lowerBound = midpoint
            } else {
                upperBound = midpoint - 1
            }
        }

        let initialEntries = Array(candidates.prefix(lowerBound))
        let initialData = try encoder.encode(initialEntries)
        XCTAssertLessThanOrEqual(initialData.count, maximumSerializedBytes)
        defaults.set(initialData, forKey: historyKey)
        XCTAssertGreaterThan(try encoder.encode([newest] + initialEntries).count, maximumSerializedBytes)

        let store = AppLauncherCalculatorHistoryStore(defaults: defaults)
        store.record(newest)

        let persistedData = try XCTUnwrap(defaults.data(forKey: historyKey))
        let persistedEntries = try JSONDecoder().decode([AppLauncherCalculatorResult].self, from: persistedData)
        XCTAssertLessThanOrEqual(persistedData.count, maximumSerializedBytes)
        XCTAssertEqual(store.entries, persistedEntries)
        XCTAssertEqual(store.entries.first?.query, newest.query)
        XCTAssertFalse(store.entries.contains { $0.query == initialEntries.last?.query })
    }

    private func calculatorResult(
        _ query: String,
        now: Date = Date(),
        locale: Locale = Locale(identifier: "en_US"),
        timeZone: TimeZone? = nil
    ) throws -> AppLauncherCalculatorResult {
        try XCTUnwrap(
            AppLauncherCalculatorQueryParser.results(
                for: query,
                now: now,
                locale: locale,
                timeZone: try timeZone ?? utcTimeZone()
            ).first,
            "No calculator result for \(query)"
        )
    }

    private func referenceNow() throws -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try utcTimeZone()
        return try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 12)))
    }

    private func utcTimeZone() throws -> TimeZone {
        try XCTUnwrap(TimeZone(secondsFromGMT: 0))
    }

    private func isolatedDefaults() throws -> (UserDefaults, String) {
        let suiteName = "AppLauncherCalculatorHistoryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    private func storedResult(query: String) -> AppLauncherCalculatorResult {
        AppLauncherCalculatorResult(
            query: query,
            answer: "answer-\(query)",
            interpretation: "test result"
        )
    }
}

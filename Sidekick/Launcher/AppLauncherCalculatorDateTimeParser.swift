import Foundation
import OSLog

enum AppLauncherCalculatorDateTimeParser {
    private struct DurationUnit {
        let name: String
        let symbol: String
        let seconds: Double
        let aliases: [String]
        init(_ name: String, _ symbol: String, _ seconds: Double, aliases: [String]) {
            self.name = name
            self.symbol = symbol
            self.seconds = seconds
            self.aliases = aliases
        }
    }

    private static let logger = Logger(subsystem: "Sidekick", category: "CalculatorDateParser")
    private static let durationUnits: [DurationUnit] = [
        DurationUnit("milliseconds", "ms", 0.001, aliases: ["ms", "millisecond", "milliseconds"]),
        DurationUnit("seconds", "s", 1, aliases: ["s", "sec", "secs", "second", "seconds"]),
        DurationUnit("minutes", "min", 60, aliases: ["m", "min", "mins", "minute", "minutes"]),
        DurationUnit("hours", "h", 3_600, aliases: ["h", "hr", "hrs", "hour", "hours"]),
        DurationUnit("days", "d", 86_400, aliases: ["d", "day", "days"]),
        DurationUnit("weeks", "wk", 604_800, aliases: ["wk", "wks", "week", "weeks"])
    ]

    static func results(
        for query: String,
        now: Date = Date(),
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> [AppLauncherCalculatorResult] {
        guard query.utf8.count <= 512 else { return [] }
        if let results = AppLauncherCalculatorTimeZoneParser.results(
            for: query,
            now: now,
            locale: locale,
            localTimeZone: timeZone
        ) {
            return results
        }
        if let result = durationConversionResult(query, locale: locale) { return [result] }
        if let result = clockDifferenceResult(query, locale: locale) { return [result] }
        if let result = relativeDateResult(query, now: now, locale: locale, timeZone: timeZone) { return [result] }
        if let result = dayCountResult(query, now: now, locale: locale, timeZone: timeZone) { return [result] }
        return []
    }

    // Alias alternation is sorted longest-first, built once.
    private static let durationConversionPattern: String = {
        let aliases = durationUnits.flatMap(\.aliases)
            .sorted { lhs, rhs in lhs.count == rhs.count ? lhs < rhs : lhs.count > rhs.count }
            .map(NSRegularExpression.escapedPattern(for:))
            .joined(separator: "|")
        let number = "[0-9]+(?:[.,][0-9]+)?"
        return "^\\s*(\(number))\\s*(\(aliases))(?:\\s*(\(number))\\s*(\(aliases)))?\\s+(?:to|in)\\s*(\(aliases)|timespan)\\s*$"
    }()

    private static func durationConversionResult(
        _ query: String,
        locale: Locale
    ) -> AppLauncherCalculatorResult? {
        guard let groups = calculatorCaptures(for: Self.durationConversionPattern, in: query),
              let firstValueText = groups[safe: 1],
              let firstUnitText = groups[safe: 2],
              let firstValue = AppLauncherCalculatorMathParser.parseDecimal(firstValueText, locale: locale),
              let firstUnit = durationUnit(matching: firstUnitText) else {
            return nil
        }

        var totalSeconds = NSDecimalNumber(decimal: firstValue).doubleValue * firstUnit.seconds
        var interpretationParts = ["\(firstValueText) \(unitName(firstUnit, amount: firstValue))"]
        if let secondValueText = groups[safe: 3], !secondValueText.isEmpty,
           let secondUnitText = groups[safe: 4], !secondUnitText.isEmpty,
           let secondValue = AppLauncherCalculatorMathParser.parseDecimal(secondValueText, locale: locale),
           let secondUnit = durationUnit(matching: secondUnitText) {
            totalSeconds += NSDecimalNumber(decimal: secondValue).doubleValue * secondUnit.seconds
            interpretationParts.append("\(secondValueText) \(unitName(secondUnit, amount: secondValue))")
        }
        guard totalSeconds.isFinite else { return nil }

        let sourceText = interpretationParts.joined(separator: " ")
        let targetText = groups[safe: 5] ?? ""
        let answer: String
        let interpretation: String
        if targetText.localizedCaseInsensitiveCompare("timespan") == .orderedSame {
            guard let totalMinutes = Int(exactly: (totalSeconds / 60).rounded()) else { return nil }
            answer = "\(sourceText) → \(durationDescription(minutes: totalMinutes))"
            interpretation = "Break duration into hours and minutes"
        } else {
            guard let target = durationUnit(matching: targetText) else { return nil }
            let converted = totalSeconds / target.seconds
            answer = "\(sourceText) → \(AppLauncherCalculatorMathParser.format(Decimal(converted), locale: locale, maximumFractionDigits: 6)) \(target.symbol)"
            interpretation = "Convert duration to \(target.name)"
        }
        return AppLauncherCalculatorResult(
            query: query,
            answer: answer,
            interpretation: interpretation,
        )
    }

    private static func clockDifferenceResult(
        _ query: String,
        locale: Locale
    ) -> AppLauncherCalculatorResult? {
        guard let groups = calculatorCaptures(
            for: "^\\s*(\\d{1,2}(?::\\d{2})?\\s*(?:am|pm))\\s+(?:to|until)\\s+(\\d{1,2}(?::\\d{2})?\\s*(?:am|pm))\\s*$",
            in: query
        ), let startText = groups[safe: 1],
           let endText = groups[safe: 2],
           let start = parseClock(startText, locale: locale),
           let end = parseClock(endText, locale: locale) else {
            return nil
        }

        var minutes = (end.hour * 60 + end.minute) - (start.hour * 60 + start.minute)
        if minutes <= 0 { minutes += 24 * 60 }
        return AppLauncherCalculatorResult(
            query: query,
            answer: durationDescription(minutes: minutes),
            interpretation: "Time from \(startText) to \(endText)",
        )
    }

    private static func relativeDateResult(
        _ query: String,
        now: Date,
        locale: Locale,
        timeZone: TimeZone
    ) -> AppLauncherCalculatorResult? {
        guard let (date, context) = relativeDate(query, now: now, locale: locale, timeZone: timeZone) else {
            return nil
        }
        return dateResult(query, date: date, context: context, locale: locale, timeZone: timeZone)
    }

    private static func relativeDate(
        _ query: String,
        now: Date,
        locale: Locale,
        timeZone: TimeZone
    ) -> (Date, String)? {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
        var calendar = Calendar.current
        calendar.locale = locale
        calendar.timeZone = timeZone

        if ["today", "tomorrow", "yesterday"].contains(normalized) {
            let offset = normalized == "tomorrow" ? 1 : normalized == "yesterday" ? -1 : 0
            guard let date = calendar.date(byAdding: .day, value: offset, to: now) else { return nil }
            return (date, normalized)
        }

        let number = "([0-9]+)"
        let units = "(seconds?|minutes?|mins?|hours?|hrs?|days?|weeks?|months?|years?)"
        let patterns = [
            ("^\\s*in\\s+\(number)\\s+\(units)\\s*$", 1),
            ("^\\s*\(number)\\s+\(units)\\s+ago\\s*$", -1),
            ("^\\s*\(number)\\s+\(units)\\s+from\\s+now\\s*$", 1)
        ]
        for (pattern, direction) in patterns {
            guard let groups = calculatorCaptures(for: pattern, in: query),
                  let amountText = groups[safe: 1],
                  let unitText = groups[safe: 2],
                  let amount = Int(amountText),
                  let component = calendarComponent(for: unitText),
                  let date = calendar.date(byAdding: component, value: amount * direction, to: now) else {
                continue
            }
            let context = direction < 0
                ? "\(amount) \(unitName(unitText, amount: amount)) ago"
                : "in \(amount) \(unitName(unitText, amount: amount))"
            return (date, context)
        }

        if let groups = calculatorCaptures(for: "^\\s*next\\s+(.+?)\\s*$", in: query),
           let weekdayName = groups[safe: 1],
           let targetWeekday = weekday(weekdayName, calendar: calendar, locale: locale) {
            let currentWeekday = calendar.component(.weekday, from: now)
            let delta = (targetWeekday - currentWeekday + 7) % 7
            let days = delta == 0 ? 7 : delta
            guard let date = calendar.date(byAdding: .day, value: days, to: now) else { return nil }
            return (date, "next \(weekdayName)")
        }

        if let groups = calculatorCaptures(for: "^\\s*(.+?)\\s+in\\s+([0-9]+)\\s+weeks?\\s*$", in: query),
           let weekdayName = groups[safe: 1],
           let weeksText = groups[safe: 2],
           let targetWeekday = weekday(weekdayName, calendar: calendar, locale: locale),
           let weeks = Int(weeksText),
           let shifted = calendar.date(byAdding: .weekOfYear, value: weeks, to: now),
           let weekInterval = calendar.dateInterval(of: .weekOfYear, for: shifted) {
            let weekStart = calendar.component(.weekday, from: weekInterval.start)
            let dayOffset = (targetWeekday - weekStart + 7) % 7
            guard let date = calendar.date(byAdding: .day, value: dayOffset, to: weekInterval.start) else { return nil }
            return (date, "\(weekdayName) in \(weeks) weeks")
        }

        return nil
    }

    private static func dayCountResult(
        _ query: String,
        now: Date,
        locale: Locale,
        timeZone: TimeZone
    ) -> AppLauncherCalculatorResult? {
        guard let groups = calculatorCaptures(for: "^\\s*days?\\s+(until|til|till|since)\\s+(.+?)\\s*$", in: query),
              let direction = groups[safe: 1],
              let dateText = groups[safe: 2],
              let target = parseDate(
                dateText,
                now: now,
                locale: locale,
                timeZone: timeZone,
                direction: direction
              ) else {
            return nil
        }

        var calendar = Calendar.current
        calendar.locale = locale
        calendar.timeZone = timeZone
        let start = calendar.startOfDay(for: now)
        let end = calendar.startOfDay(for: target)
        guard let days = calendar.dateComponents([.day], from: start, to: end).day else { return nil }
        let count = direction == "since" ? -days : days
        let unit = abs(count) == 1 ? "day" : "days"
        let context = direction == "since" ? "\(count) \(unit) since" : "\(count) \(unit) until"
        return dateResult(query, date: target, context: context, locale: locale, timeZone: timeZone)
    }

    private final class DateDetectorCache: @unchecked Sendable {
        private let lock = NSLock()
        private var detector: NSDataDetector?

        func makeDetector() throws -> NSDataDetector {
            lock.lock()
            defer { lock.unlock() }
            if let detector { return detector }
            let created = try NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
            detector = created
            return created
        }
    }

    private static let dateDetectorCache = DateDetectorCache()

    private static func dateDetector() throws -> NSDataDetector {
        try dateDetectorCache.makeDetector()
    }

    private static func parseDate(
        _ text: String,
        now: Date,
        locale: Locale,
        timeZone: TimeZone,
        direction: String
    ) -> Date? {
        if let (date, _) = relativeDate(text, now: now, locale: locale, timeZone: timeZone) {
            return date
        }

        var calendar = Calendar.current
        calendar.locale = locale
        calendar.timeZone = timeZone
        let hasExplicitYear = text.range(
            of: "\\b\\d{4}\\b",
            options: .regularExpression
        ) != nil

        do {
            let detector = try Self.dateDetector()
            let range = NSRange(text.startIndex..., in: text)
            if let date = detector.matches(in: text, options: [], range: range).first?.date {
                return hasExplicitYear
                    ? date
                    : annualDateOccurrence(for: date, now: now, direction: direction, calendar: calendar)
            }
        } catch {
            logger.error("Natural-language date detector could not be created; using locale date formats.")
        }

        let patterns = [
            "yyyy-MM-dd", "MMMM d, yyyy", "MMM d, yyyy", "d MMMM yyyy", "d MMM yyyy",
            "MMMM d", "MMM d", "d MMMM", "d MMM", "M/d/yyyy", "d/M/yyyy"
        ]
        for pattern in patterns {
            let formatter = Self.dateFormatter(for: pattern, locale: locale, timeZone: timeZone)
            guard let parsed = formatter.date(from: text) else { continue }
            if pattern.contains("yyyy") { return parsed }
            return annualDateOccurrence(for: parsed, now: now, direction: direction, calendar: calendar)
        }
        return nil
    }

    // DateFormatter construction dominates parseDate; cache by
    // (pattern, locale, timeZone).
    private static let dateFormatterCache = BoundedCache<String, DateFormatter>(capacity: 64)

    private static func dateFormatter(for pattern: String, locale: Locale, timeZone: TimeZone) -> DateFormatter {
        dateFormatterCache.value(forKey: pattern + "\u{1}" + locale.identifier + "\u{1}" + timeZone.identifier) {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = timeZone
            formatter.dateFormat = pattern
            return formatter
        }
    }

    private static func annualDateOccurrence(
        for date: Date,
        now: Date,
        direction: String,
        calendar: Calendar
    ) -> Date? {
        let components = calendar.dateComponents([.month, .day, .hour, .minute, .second], from: date)
        guard let month = components.month, let day = components.day else { return nil }
        let currentYear = calendar.component(.year, from: now)
        let today = calendar.startOfDay(for: now)
        let yearStep = direction == "since" ? -1 : 1

        for yearOffset in 0...8 {
            var occurrence = components
            occurrence.year = currentYear + yearStep * yearOffset
            guard let candidate = calendar.date(from: occurrence) else { continue }
            let actual = calendar.dateComponents([.month, .day], from: candidate)
            guard actual.month == month, actual.day == day else { continue }
            let candidateDay = calendar.startOfDay(for: candidate)
            if direction == "since" ? candidateDay <= today : candidateDay >= today {
                return candidate
            }
        }
        return nil
    }

    private static func dateResult(
        _ query: String,
        date: Date,
        context: String,
        locale: Locale,
        timeZone: TimeZone
    ) -> AppLauncherCalculatorResult {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .full
        formatter.timeStyle = .short
        return AppLauncherCalculatorResult(
            query: query,
            answer: "\(formatter.string(from: date)) · \(context)",
            interpretation: "Calendar calculation using the device time zone",
        )
    }

    private static func parseClock(_ value: String, locale: Locale) -> (hour: Int, minute: Int)? {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for pattern in ["h:mm a", "h a", "ha"] {
            formatter.dateFormat = pattern
            guard let date = formatter.date(from: value.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                continue
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
            let components = calendar.dateComponents([.hour, .minute], from: date)
            if let hour = components.hour, let minute = components.minute {
                return (hour, minute)
            }
        }
        return nil
    }

    private static func durationUnit(matching alias: String) -> DurationUnit? {
        durationUnits.first {
            $0.aliases.contains { $0.localizedCaseInsensitiveCompare(alias) == .orderedSame }
        }
    }

    private static func calendarComponent(for unit: String) -> Calendar.Component? {
        switch unit.lowercased() {
        case "second", "seconds": .second
        case "minute", "minutes", "min", "mins": .minute
        case "hour", "hours", "hr", "hrs": .hour
        case "day", "days": .day
        case "week", "weeks": .weekOfYear
        case "month", "months": .month
        case "year", "years": .year
        default: nil
        }
    }

    private static func unitName(_ unit: DurationUnit, amount: Decimal) -> String {
        let value = NSDecimalNumber(decimal: amount).doubleValue
        return abs(value) == 1 ? String(unit.name.dropLast()) : unit.name
    }

    private static func unitName(_ unit: String, amount: Int) -> String {
        let singular = unit.lowercased().hasSuffix("s") ? String(unit.dropLast()) : unit
        return abs(amount) == 1 ? singular : unit
    }

    private static func weekday(_ value: String, calendar: Calendar, locale: Locale) -> Int? {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
        let names = calendar.weekdaySymbols + calendar.shortWeekdaySymbols + [
            "sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday",
            "sun", "mon", "tue", "wed", "thu", "fri", "sat"
        ]
        for (index, name) in names.enumerated()
        where name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale) == normalized {
            return index % 7 + 1
        }
        return nil
    }

    private static func durationDescription(minutes: Int) -> String {
        let hours = minutes / 60
        let remainingMinutes = minutes % 60
        let hourUnit = hours == 1 ? "hour" : "hours"
        let minuteUnit = remainingMinutes == 1 ? "minute" : "minutes"
        if hours == 0 { return "\(remainingMinutes) \(minuteUnit)" }
        if remainingMinutes == 0 { return "\(hours) \(hourUnit)" }
        return "\(hours) \(hourUnit) \(remainingMinutes) \(minuteUnit)"
    }

}

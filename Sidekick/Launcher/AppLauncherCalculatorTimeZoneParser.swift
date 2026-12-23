import Foundation

enum AppLauncherCalculatorTimeZoneParser {
    private struct ZoneMatch {
        let zone: TimeZone
        let label: String
    }

    private static let zoneIdentifiersByAlias: [String: [String]] = [
        "utc": ["Etc/UTC"],
        "gmt": ["Etc/GMT"],
        "london": ["Europe/London"],
        "ldn": ["Europe/London"],
        "sf": ["America/Los_Angeles"],
        "san francisco": ["America/Los_Angeles"],
        "la": ["America/Los_Angeles"],
        "los angeles": ["America/Los_Angeles"],
        "pt": ["America/Los_Angeles"],
        "pst": ["America/Los_Angeles", "Asia/Manila"],
        "pdt": ["America/Los_Angeles"],
        "new york": ["America/New_York"],
        "ny": ["America/New_York"],
        "nyc": ["America/New_York"],
        "et": ["America/New_York"],
        "est": ["America/New_York", "Australia/Brisbane", "America/Panama"],
        "edt": ["America/New_York"],
        "ct": ["America/Chicago"],
        "cst": ["America/Chicago", "Asia/Shanghai", "Australia/Darwin"],
        "cdt": ["America/Chicago"],
        "mt": ["America/Denver"],
        "mst": ["America/Denver", "Asia/Ho_Chi_Minh"],
        "mdt": ["America/Denver"],
        "tokyo": ["Asia/Tokyo"],
        "japan": ["Asia/Tokyo"],
        "paris": ["Europe/Paris"],
        "france": ["Europe/Paris"],
        "dubai": ["Asia/Dubai"],
        "brisbane": ["Australia/Brisbane"],
        "singapore": ["Asia/Singapore"],
        "hong kong": ["Asia/Hong_Kong"],
        "shanghai": ["Asia/Shanghai"],
        "india": ["Asia/Kolkata"],
        "ist": ["Asia/Kolkata", "Europe/Dublin", "Asia/Jerusalem"],
        "dublin": ["Europe/Dublin"],
        "ireland": ["Europe/Dublin"],
        "bst": ["Europe/London", "Asia/Dhaka"],
        "sydney": ["Australia/Sydney"],
        "auckland": ["Pacific/Auckland"]
    ]
    // Built once from knownTimeZoneIdentifiers; keys are lowercased
    // last-segment names with underscores expanded to spaces.
    private static let zoneIdentifiersByLastSegment: [String: [String]] = {
        var index: [String: [String]] = [:]
        for identifier in TimeZone.knownTimeZoneIdentifiers {
            guard let last = identifier.split(separator: "/").last else { continue }
            let key = last.replacingOccurrences(of: "_", with: " ").lowercased()
            index[key, default: []].append(identifier)
        }
        return index
    }()

    static func results(
        for query: String,
        now: Date,
        locale: Locale,
        localTimeZone: TimeZone
    ) -> [AppLauncherCalculatorResult]? {
        guard query.utf8.count <= 512 else { return nil }
        if let results = timeInZoneResults(query, now: now, locale: locale, localTimeZone: localTimeZone) {
            return results
        }
        return timeZoneConversionResults(query, now: now, locale: locale, localTimeZone: localTimeZone)
    }

    private static func timeInZoneResults(
        _ query: String,
        now: Date,
        locale: Locale,
        localTimeZone: TimeZone
    ) -> [AppLauncherCalculatorResult]? {
        guard let groups = calculatorCaptures(
            for: "^\\s*(?:time|current time|what time is it)\\s+(?:in|at)\\s+(.+?)\\s*$",
            in: query
        ), let zoneName = groups[safe: 1] else {
            return nil
        }

        let zones = timeZones(matching: zoneName, locale: locale, preferred: localTimeZone)
        guard !zones.isEmpty else { return nil }

        return zones.prefix(5).map { match in
            let abbreviation = match.zone.abbreviation(for: now) ?? match.zone.identifier
            return AppLauncherCalculatorResult(
                query: query,
                answer: "\(format(now, locale: locale, timeZone: match.zone)) \(abbreviation)",
                interpretation: "Current time in \(match.label)",
                selectionDiscriminator: match.zone.identifier
            )
        }
    }

    private static func timeZoneConversionResults(
        _ query: String,
        now: Date,
        locale: Locale,
        localTimeZone: TimeZone
    ) -> [AppLauncherCalculatorResult]? {
        guard let groups = calculatorCaptures(
            for: "^\\s*(\\d{1,2}(?::\\d{2})?\\s*(?:am|pm)?)\\s+(.+?)\\s+(?:in|to)\\s+(.+?)\\s*$",
            in: query
        ), let timeText = groups[safe: 1],
           let sourceName = groups[safe: 2],
           let targetName = groups[safe: 3],
           let clock = parseClock(timeText, locale: locale) else {
            return nil
        }

        let sources = timeZones(matching: sourceName, locale: locale, preferred: localTimeZone)
        let targets = timeZones(matching: targetName, locale: locale, preferred: localTimeZone)
        guard !sources.isEmpty, !targets.isEmpty else { return nil }

        var results: [AppLauncherCalculatorResult] = []
        for source in sources {
            for target in targets {
                guard let sourceDate = date(for: clock, on: now, timeZone: source.zone, locale: locale) else {
                    continue
                }
                let sourceLabel = source.zone.abbreviation(for: sourceDate) ?? source.zone.identifier
                let targetLabel = target.zone.abbreviation(for: sourceDate) ?? target.zone.identifier
                let sourceTime = format(sourceDate, locale: locale, timeZone: source.zone) + " " + sourceLabel
                let targetTime = format(sourceDate, locale: locale, timeZone: target.zone) + " " + targetLabel
                let answer = "\(sourceTime) → \(targetTime)"
                results.append(AppLauncherCalculatorResult(
                    query: query,
                    answer: answer,
                    interpretation: "Convert \(sourceName) time to \(targetName) time",
                    selectionDiscriminator: "\(source.zone.identifier)|\(target.zone.identifier)"
                ))
                if results.count == 5 { return results }
            }
        }
        return results.isEmpty ? nil : results
    }

    private static func timeZones(
        matching name: String,
        locale: Locale,
        preferred: TimeZone
    ) -> [ZoneMatch] {
        // Locale-independent lowercasing: the static index keys are
        // built the same way, and zone names are ASCII. Locale-aware
        // folding (e.g. Turkish I -> ı) would miss index entries.
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: " ")
            .lowercased()

        if normalized == "local" || normalized == "here" {
            return [ZoneMatch(zone: preferred, label: "local time")]
        }

        // Fallback index built once: last path segment, lowercased,
        // underscores expanded — mirrors the previous per-query filter.
        let identifiers = zoneIdentifiersByAlias[normalized]
            ?? Self.zoneIdentifiersByLastSegment[normalized] ?? []
        var zones = identifiers.compactMap(TimeZone.init(identifier:))
        if zones.isEmpty, let abbreviation = TimeZone(abbreviation: normalized.uppercased()) {
            zones = [abbreviation]
        }
        if zones.contains(where: { $0.identifier == preferred.identifier }) {
            zones.sort { $0.identifier == preferred.identifier && $1.identifier != preferred.identifier }
        }
        return zones.map { zone in
            let label = zone.localizedName(for: .generic, locale: locale)
                ?? zone.identifier.replacingOccurrences(of: "_", with: " ")
            return ZoneMatch(zone: zone, label: label)
        }
    }

    private static func parseClock(_ value: String, locale: Locale) -> (hour: Int, minute: Int)? {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for pattern in ["h:mm a", "h a", "ha", "H:mm", "H"] {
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

    private static func date(
        for clock: (hour: Int, minute: Int),
        on now: Date,
        timeZone: TimeZone,
        locale: Locale
    ) -> Date? {
        var calendar = Calendar.current
        calendar.locale = locale
        calendar.timeZone = timeZone
        var components = calendar.dateComponents([.year, .month, .day], from: now)
        components.hour = clock.hour
        components.minute = clock.minute
        components.second = 0
        return calendar.date(from: components)
    }

    private static func format(_ date: Date, locale: Locale, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

}

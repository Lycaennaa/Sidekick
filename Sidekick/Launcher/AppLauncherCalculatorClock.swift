import Foundation

/// Shared clock parsing for calculator date/time and time-zone queries.
/// `allows24Hour` adds the `H:mm`/`H` patterns used only by time-zone queries.
enum AppLauncherCalculatorClock {
    static func parseClock(
        _ value: String,
        locale: Locale,
        allows24Hour: Bool = false
    ) -> (hour: Int, minute: Int)? {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        var patterns = ["h:mm a", "h a", "ha"]
        if allows24Hour { patterns += ["H:mm", "H"] }
        for pattern in patterns {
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
}

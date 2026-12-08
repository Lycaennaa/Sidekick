import Foundation

@MainActor
final class AutoQuitPreferences {
    enum RestartPolicy: String, CaseIterable {
        case freshTimers
        case resumeSavedTimestamps

        var title: String {
            switch self {
            case .freshTimers: "Fresh full timers"
            case .resumeSavedTimestamps: "Resume saved timestamps"
            }
        }
    }

    private enum Key {
        static let enabled = "autoQuitEnabled"
        static let idleTimeout = "autoQuitIdleTimeout"
        static let forceQuitDelay = "autoQuitForceQuitDelay"
        static let lastWindowEnabled = "autoQuitLastWindowEnabled"
        static let restartPolicy = "autoQuitRestartPolicy"
        static let idleExcluded = "autoQuitIdleExcludedBundleIdentifiers"
        static let lastWindowExcluded = "autoQuitLastWindowExcludedBundleIdentifiers"
        static let timestamps = "autoQuitActivityTimestamps"
    }

    static let defaultIdleTimeout: TimeInterval = 7200
    static let minimumIdleTimeout: TimeInterval = 900
    static let maximumIdleTimeout: TimeInterval = 7200
    static let defaultForceQuitDelay: TimeInterval = 300
    static let minimumForceQuitDelay: TimeInterval = 60
    static let maximumForceQuitDelay: TimeInterval = 1800
    private static let activityTimestampPersistenceInterval: TimeInterval = 30

    private let defaults: UserDefaults
    private var activityTimestamps: [String: TimeInterval]
    private var activityTimestampsNeedPersistence = false
    private var lastActivityTimestampPersistenceUptime: TimeInterval

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.activityTimestamps = defaults.dictionary(forKey: Key.timestamps) as? [String: TimeInterval] ?? [:]
        self.lastActivityTimestampPersistenceUptime = ProcessInfo.processInfo.systemUptime
        defaults.register(defaults: [
            Key.enabled: false,
            Key.idleTimeout: Self.defaultIdleTimeout,
            Key.forceQuitDelay: Self.defaultForceQuitDelay,
            Key.lastWindowEnabled: false,
            Key.restartPolicy: RestartPolicy.freshTimers.rawValue,
            Key.idleExcluded: [String](),
            Key.lastWindowExcluded: [String]()
        ])
    }

    var isEnabled: Bool {
        get { defaults.bool(forKey: Key.enabled) }
        set { defaults.set(newValue, forKey: Key.enabled) }
    }

    var idleTimeout: TimeInterval {
        get { Self.clamp(defaults.double(forKey: Key.idleTimeout), to: Self.minimumIdleTimeout...Self.maximumIdleTimeout) }
        set { defaults.set(Self.clamp(newValue, to: Self.minimumIdleTimeout...Self.maximumIdleTimeout), forKey: Key.idleTimeout) }
    }

    var forceQuitDelay: TimeInterval {
        get { Self.clamp(defaults.double(forKey: Key.forceQuitDelay), to: Self.minimumForceQuitDelay...Self.maximumForceQuitDelay) }
        set { defaults.set(Self.clamp(newValue, to: Self.minimumForceQuitDelay...Self.maximumForceQuitDelay), forKey: Key.forceQuitDelay) }
    }

    var lastWindowEnabled: Bool {
        get { defaults.bool(forKey: Key.lastWindowEnabled) }
        set { defaults.set(newValue, forKey: Key.lastWindowEnabled) }
    }


    var restartPolicy: RestartPolicy {
        get { defaults.string(forKey: Key.restartPolicy).flatMap(RestartPolicy.init(rawValue:)) ?? .freshTimers }
        set { defaults.set(newValue.rawValue, forKey: Key.restartPolicy) }
    }

    func idleQuittingEnabled(for bundleIdentifier: String) -> Bool {
        !exclusions(for: Key.idleExcluded).contains(bundleIdentifier)
    }

    func setIdleQuitting(_ enabled: Bool, for bundleIdentifier: String) {
        setExcluded(!enabled, bundleIdentifier: bundleIdentifier, key: Key.idleExcluded)
    }

    func lastWindowQuittingEnabled(for bundleIdentifier: String) -> Bool {
        !exclusions(for: Key.lastWindowExcluded).contains(bundleIdentifier)
    }

    func setLastWindowQuitting(_ enabled: Bool, for bundleIdentifier: String) {
        setExcluded(!enabled, bundleIdentifier: bundleIdentifier, key: Key.lastWindowExcluded)
    }

    func setBothQuitting(_ enabled: Bool, for bundleIdentifier: String) {
        setExcluded(!enabled, bundleIdentifier: bundleIdentifier, key: Key.idleExcluded)
        setExcluded(!enabled, bundleIdentifier: bundleIdentifier, key: Key.lastWindowExcluded)
    }
    func activityTimestamp(for bundleIdentifier: String) -> Date? {
        guard let timestamp = activityTimestamps[bundleIdentifier], timestamp.isFinite, timestamp > 0 else { return nil }
        return Date(timeIntervalSince1970: timestamp)
    }

    func setActivityTimestamp(_ date: Date, for bundleIdentifier: String) {
        let timestamp = date.timeIntervalSince1970
        guard timestamp.isFinite, activityTimestamps[bundleIdentifier] != timestamp else { return }
        activityTimestamps[bundleIdentifier] = timestamp
        activityTimestampsNeedPersistence = true
    }

    func retainActivityTimestamps(for bundleIdentifiers: Set<String>) {
        let retained = activityTimestamps.filter { bundleIdentifiers.contains($0.key) }
        guard retained.count != activityTimestamps.count else { return }
        activityTimestamps = retained
        activityTimestampsNeedPersistence = true
    }

    func persistActivityTimestampsIfDue(
        atUptime uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        guard activityTimestampsNeedPersistence,
              uptime.isFinite,
              uptime - lastActivityTimestampPersistenceUptime >= Self.activityTimestampPersistenceInterval else {
            return
        }
        persistActivityTimestamps()
    }

    func persistActivityTimestamps() {
        guard activityTimestampsNeedPersistence else { return }
        defaults.set(activityTimestamps, forKey: Key.timestamps)
        activityTimestampsNeedPersistence = false
        lastActivityTimestampPersistenceUptime = ProcessInfo.processInfo.systemUptime
    }

    func shiftActivityTimestamps(by interval: TimeInterval) {
        guard interval.isFinite, interval > 0 else { return }
        var updated = activityTimestamps
        for (bundleIdentifier, timestamp) in updated {
            updated[bundleIdentifier] = timestamp + interval
        }
        activityTimestamps = updated
        activityTimestampsNeedPersistence = true
    }


    private func exclusions(for key: String) -> Set<String> {
        Set(defaults.stringArray(forKey: key) ?? [])
    }

    private func setExcluded(_ excluded: Bool, bundleIdentifier: String, key: String) {
        var values = exclusions(for: key)
        if excluded { values.insert(bundleIdentifier) } else { values.remove(bundleIdentifier) }
        defaults.set(values.sorted(), forKey: key)
    }

    private static func clamp(_ value: TimeInterval, to range: ClosedRange<TimeInterval>) -> TimeInterval {
        guard value.isFinite else { return range.lowerBound }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

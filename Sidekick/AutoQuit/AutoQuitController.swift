import AppKit
import Foundation

struct AutoQuitApplicationRowModel {
    let processIdentifier: pid_t
    let bundleIdentifier: String
    let name: String
    let icon: NSImage?
    let idleQuittingEnabled: Bool
    let lastWindowQuittingEnabled: Bool
    let idleToggleEnabled: Bool
    let lastWindowToggleEnabled: Bool
    let countdownText: String
    let statusText: String
    var bothRulesEnabled: Bool { idleQuittingEnabled && lastWindowQuittingEnabled }
    var isFullyOptedOut: Bool { !idleQuittingEnabled && !lastWindowQuittingEnabled }
}
@MainActor
protocol AutoQuitClock {
    var activeTime: TimeInterval { get }
    var continuousTime: TimeInterval { get }
    var awakeTimeSinceBoot: TimeInterval { get }
}

@MainActor
struct SystemAutoQuitClock: AutoQuitClock {
    private let suspendingClock = SuspendingClock()
    private let continuousClock = ContinuousClock()
    private let activeOrigin: SuspendingClock.Instant
    private let continuousOrigin: ContinuousClock.Instant

    init() {
        activeOrigin = suspendingClock.now
        continuousOrigin = continuousClock.now
    }

    var activeTime: TimeInterval {
        Self.seconds(activeOrigin.duration(to: suspendingClock.now))
    }

    var continuousTime: TimeInterval {
        Self.seconds(continuousOrigin.duration(to: continuousClock.now))
    }
    var awakeTimeSinceBoot: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        let components = duration.components
        return TimeInterval(components.seconds)
            + TimeInterval(components.attoseconds) / 1_000_000_000_000_000_000
    }
}

@MainActor
final class AutoQuitController: NSObject {
    enum QuitReason: Equatable {
        case idle
        case lastWindow
    }

    struct ProcessIdentity: Equatable {
        let bundleIdentifier: String
        let launchDate: Date?
    }

    struct PendingQuit {
        enum Countdown: Equatable {
            case running(until: TimeInterval)
            case paused(remaining: TimeInterval)
        }

        let reason: QuitReason
        let notificationIdentifier: String
        var countdown: Countdown
    }

    struct TrackedApplication {
        let processIdentifier: pid_t
        let bundleIdentifier: String
        var launchDate: Date? = nil
        var name: String
        var icon: NSImage?
        var lastActivity: Date
        var lastActivityUptime: TimeInterval
        var lastVisibleWindow: Bool?
        var hasShownVisibleWindow = false
        var mustShowWindowBeforeLastWindowQuit = false
        var blockedUntilVisibilityChange = false
        var activeWork = false
        var hasBlockingModal = false
        var inspectionUnavailable = false
        var idleForceSuppressed = false
        var pendingQuit: PendingQuit?
    }

    let preferences: AutoQuitPreferences
    let platform: AutoQuitPlatform
    let clock: AutoQuitClock
    var pollTimer: Timer?
    var interactionMonitor: Any?
    var isStarted = false
    var isPolling = false
    var refreshRequestedWhilePolling = false
    var isAsleep = false
    var sleepStartedAt: TimeInterval?
    var hasCompletedStartupReconciliation = false
    var stateGeneration: UInt64 = 0
    var trackedApplications: [pid_t: TrackedApplication] = [:]
    var accessibilityWasGranted: Bool?
    var inputMonitoringWasGranted: Bool?

    var accessibilityPermissionGranted = false
    var inputMonitoringPermissionGranted = false
    var launchAtLoginError: String?
    var onChange: (() -> Void)?

    init(
        preferences: AutoQuitPreferences = AutoQuitPreferences(),
        platform: AutoQuitPlatform = MacAutoQuitPlatform(),
        clock: AutoQuitClock = SystemAutoQuitClock()
    ) {
        self.preferences = preferences
        self.platform = platform
        self.clock = clock
        super.init()
    }

    var isEnabled: Bool { preferences.isEnabled }
    var idleTimeout: TimeInterval { preferences.idleTimeout }
    var forceQuitDelay: TimeInterval { preferences.forceQuitDelay }
    var lastWindowEnabled: Bool { preferences.lastWindowEnabled }
    var restartPolicy: AutoQuitPreferences.RestartPolicy { preferences.restartPolicy }
    func resetActivity(for application: inout TrackedApplication, at date: Date = Date()) {
        application.lastActivity = date
        application.lastActivityUptime = clock.activeTime
        preferences.setActivityTimestamp(date, for: application.bundleIdentifier)
    }

    var launchAtLoginEnabled: Bool { platform.isRegisteredAtLogin }

    var statusMessage: String {
        guard isEnabled else { return "Auto Quit is off." }
        guard accessibilityPermissionGranted else {
            return "Paused until Accessibility access is available."
        }
        guard inputMonitoringPermissionGranted else {
            return "Idle quitting is paused until Input Monitoring access is available."
        }
        return "Auto Quit is active. Activity timestamps are stored; input contents are never recorded."
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        guard isEnabled else {
            hasCompletedStartupReconciliation = true
            preferences.retainActivityTimestamps(for: [])
            preferences.persistActivityTimestamps()
            for identifier in preferences.clearPendingQuitRecords() {
                platform.removeForceQuitNotice(identifier: identifier)
            }
            return
        }
        startMonitoring()
    }

    /// Fast sweep while anything is pending (countdowns, visibility
    /// flips); slow sweep when every tracked app is idle-stable. The
    /// force-quit deadline is re-checked on every sweep, so the slow
    /// cadence only adds up to one interval of latency.
    static let fastPollInterval: TimeInterval = 4
    static let slowPollInterval: TimeInterval = 15

    /// Creates or re-tunes the sweep timer from the current tracked
    /// state. Called at every transition that can change the desired
    /// cadence — start, launch, terminate, settings, and the poll tail
    /// — so the timer never drifts from `trackedApplications`. Fast
    /// while anything has a pending quit or an unavailable
    /// inspection; slow otherwise.
    func retunePollInterval() {
        guard isStarted, isEnabled else { return }
        let desired: TimeInterval = trackedApplications.values.contains {
            $0.pendingQuit != nil || $0.inspectionUnavailable
        } ? Self.fastPollInterval : Self.slowPollInterval
        if pollTimer?.timeInterval == desired { return }
        pollTimer?.invalidate()
        let timer = Timer(timeInterval: desired, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.poll() }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
        RunLoop.main.add(timer, forMode: .modalPanel)
        pollTimer = timer
    }

    private func startMonitoring() {
        guard isStarted, isEnabled, pollTimer == nil else { return }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceCenter.addObserver(
            self,
            selector: #selector(applicationDidLaunch(_:)),
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil
        )
        workspaceCenter.addObserver(
            self,
            selector: #selector(applicationDidTerminate(_:)),
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil
        )
        retunePollInterval()
        Task { @MainActor [weak self] in await self?.poll() }
    }

    private func stopMonitoring() {
        pollTimer?.invalidate()
        pollTimer = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if let interactionMonitor {
            platform.removeInteractionMonitor(interactionMonitor)
            self.interactionMonitor = nil
        }
    }

    func removeTrackedApplication(processIdentifier: pid_t) {
        let application = trackedApplications.removeValue(forKey: processIdentifier)
        let savedNotice = preferences.removePendingQuitRecord(for: processIdentifier)
        if let pending = application?.pendingQuit {
            platform.removeForceQuitNotice(identifier: pending.notificationIdentifier)
        } else if let savedNotice {
            platform.removeForceQuitNotice(identifier: savedNotice)
        }
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        stopMonitoring()
        trackedApplications.removeAll()
        preferences.persistActivityTimestamps()
        stateGeneration &+= 1
    }
    func stopAndCancelPendingQuits() {
        let trackedNoticeIdentifiers = trackedApplications.values.compactMap {
            $0.pendingQuit?.notificationIdentifier
        }
        let hasPendingQuitState = isStarted
            || !trackedApplications.isEmpty
            || !preferences.allPendingQuitRecords().isEmpty
        guard hasPendingQuitState else { return }

        let wasStarted = isStarted
        stop()
        trackedApplications.removeAll()
        let persistedNoticeIdentifiers = preferences.clearPendingQuitRecords()
        for identifier in Set(trackedNoticeIdentifiers + persistedNoticeIdentifiers) {
            platform.removeForceQuitNotice(identifier: identifier)
        }
        preferences.persistActivityTimestamps()
        if !wasStarted { stateGeneration &+= 1 }
        onChange?()
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != preferences.isEnabled else { return }
        preferences.isEnabled = enabled
        stateGeneration &+= 1

        if enabled {
            hasCompletedStartupReconciliation = true
            _ = platform.accessibilityTrusted(prompt: true)
            _ = platform.requestInputMonitoring()
            platform.requestNotificationAuthorization()
            accessibilityPermissionGranted = platform.accessibilityTrusted(prompt: false)
            inputMonitoringPermissionGranted = platform.inputMonitoringTrusted()
            let now = Date()
            for processIdentifier in Array(trackedApplications.keys) {
                guard var application = trackedApplications[processIdentifier] else { continue }
                resetActivity(for: &application, at: now)
                application.idleForceSuppressed = false
                application.mustShowWindowBeforeLastWindowQuit =
                    preferences.lastWindowEnabled && !application.hasShownVisibleWindow
                trackedApplications[processIdentifier] = application
            }
            synchronizeInteractionMonitor()
            startMonitoring()
            if !accessibilityPermissionGranted || !inputMonitoringPermissionGranted {
                onChange?()
            }
        } else {
            for processIdentifier in Array(trackedApplications.keys) {
                guard var application = trackedApplications[processIdentifier] else { continue }
                cancelPendingQuit(&application, suppressLastWindowRetry: false)
                trackedApplications[processIdentifier] = application
            }
            stopMonitoring()
            trackedApplications.removeAll()
            for identifier in preferences.clearPendingQuitRecords() {
                platform.removeForceQuitNotice(identifier: identifier)
            }
            preferences.retainActivityTimestamps(for: [])
            preferences.persistActivityTimestamps()
            hasCompletedStartupReconciliation = true
            onChange?()
        }
    }

    func setIdleTimeout(_ timeout: TimeInterval) {
        preferences.idleTimeout = timeout
        stateGeneration &+= 1
        onChange?()
    }

    func setForceQuitDelay(_ delay: TimeInterval) {
        preferences.forceQuitDelay = delay
        stateGeneration &+= 1
        onChange?()
    }

    func setRestartPolicy(_ policy: AutoQuitPreferences.RestartPolicy) {
        preferences.restartPolicy = policy
        stateGeneration &+= 1
        onChange?()
    }

    func setLastWindowEnabled(_ enabled: Bool) {
        guard preferences.lastWindowEnabled != enabled else { return }
        preferences.lastWindowEnabled = enabled
        stateGeneration &+= 1
        for processIdentifier in Array(trackedApplications.keys) {
            guard var application = trackedApplications[processIdentifier] else { continue }
            if enabled {
                application.mustShowWindowBeforeLastWindowQuit = !application.hasShownVisibleWindow
                application.lastVisibleWindow = nil
            } else if application.pendingQuit?.reason == .lastWindow {
                cancelPendingQuit(&application, suppressLastWindowRetry: false)
            }
            trackedApplications[processIdentifier] = application
        }
        onChange?()
        if enabled { refresh() }
    }

    func setIdleQuitting(_ enabled: Bool, for bundleIdentifier: String) {
        preferences.setIdleQuitting(enabled, for: bundleIdentifier)
        stateGeneration &+= 1
        for processIdentifier in Array(trackedApplications.keys) {
            guard var application = trackedApplications[processIdentifier],
                  application.bundleIdentifier == bundleIdentifier else { continue }
            if !enabled, application.pendingQuit?.reason == .idle {
                cancelPendingQuit(&application, suppressLastWindowRetry: false)
            } else if enabled {
                resetActivity(for: &application)
                application.idleForceSuppressed = false
            }
            trackedApplications[processIdentifier] = application
        }
        onChange?()
    }

    func setLastWindowQuitting(_ enabled: Bool, for bundleIdentifier: String) {
        preferences.setLastWindowQuitting(enabled, for: bundleIdentifier)
        stateGeneration &+= 1
        for processIdentifier in Array(trackedApplications.keys) {
            guard var application = trackedApplications[processIdentifier],
                  application.bundleIdentifier == bundleIdentifier else { continue }
            if enabled {
                application.mustShowWindowBeforeLastWindowQuit = !application.hasShownVisibleWindow
                application.lastVisibleWindow = nil
            } else if application.pendingQuit?.reason == .lastWindow {
                cancelPendingQuit(&application, suppressLastWindowRetry: false)
            }
            trackedApplications[processIdentifier] = application
        }
        onChange?()
        if enabled { refresh() }
    }

    func setBothQuitting(_ enabled: Bool, for bundleIdentifier: String) {
        preferences.setBothQuitting(enabled, for: bundleIdentifier)
        stateGeneration &+= 1
        let now = Date()
        for processIdentifier in Array(trackedApplications.keys) {
            guard var application = trackedApplications[processIdentifier],
                  application.bundleIdentifier == bundleIdentifier else { continue }
            if enabled {
                resetActivity(for: &application, at: now)
                application.idleForceSuppressed = false
                application.mustShowWindowBeforeLastWindowQuit = !application.hasShownVisibleWindow
                application.lastVisibleWindow = nil
            } else if application.pendingQuit != nil {
                cancelPendingQuit(&application, suppressLastWindowRetry: false)
            }
            trackedApplications[processIdentifier] = application
        }
        if isStarted && isEnabled { refresh() } else { onChange?() }
    }


    func resetIdleTimer(processIdentifier: pid_t) {
        guard var application = trackedApplications[processIdentifier] else { return }
        resetActivity(for: &application)
        application.idleForceSuppressed = false
        if application.pendingQuit?.reason == .idle {
            cancelPendingQuit(&application, suppressLastWindowRetry: false)
        }
        trackedApplications[processIdentifier] = application
        stateGeneration &+= 1
        onChange?()
    }

    @discardableResult
    func setLaunchAtLogin(_ enabled: Bool) -> Bool {
        launchAtLoginError = nil
        do {
            try platform.setLaunchAtLogin(enabled)
            onChange?()
            return true
        } catch {
            launchAtLoginError = error.localizedDescription
            onChange?()
            return false
        }
    }

    func forceQuitCancellationRequested(notificationIdentifier: String) {
        guard let processIdentifier = trackedApplications.first(where: {
            $0.value.pendingQuit?.notificationIdentifier == notificationIdentifier
        })?.key,
              var application = trackedApplications[processIdentifier] else { return }
        let reason = application.pendingQuit?.reason
        cancelPendingQuit(&application, suppressLastWindowRetry: reason == .lastWindow)
        resetActivity(for: &application)
        application.idleForceSuppressed = false
        trackedApplications[processIdentifier] = application
        stateGeneration &+= 1
        onChange?()
    }

    func systemWillSleep() {
        guard !isAsleep else { return }
        isAsleep = true
        sleepStartedAt = clock.continuousTime
        stateGeneration &+= 1
        for processIdentifier in Array(trackedApplications.keys) {
            guard var application = trackedApplications[processIdentifier] else { continue }
            pausePendingQuit(&application, nowUptime: clock.activeTime)
            trackedApplications[processIdentifier] = application
        }
        // Pausing pending quits can change the desired cadence, and
        // refresh() may no-op while a poll is in flight — re-tune now.
        retunePollInterval()
    }

    func systemDidWake() {
        guard isAsleep else { return }
        let sleepDuration = max(0, clock.continuousTime - (sleepStartedAt ?? clock.continuousTime))
        preferences.shiftActivityTimestamps(by: sleepDuration)
        for processIdentifier in Array(trackedApplications.keys) {
            guard var application = trackedApplications[processIdentifier] else { continue }
            application.lastActivity = application.lastActivity.addingTimeInterval(sleepDuration)
            resumePendingQuit(&application, nowUptime: clock.activeTime)
            trackedApplications[processIdentifier] = application
        }
        sleepStartedAt = nil
        isAsleep = false
        stateGeneration &+= 1
        retunePollInterval()
        refresh()
    }

    func refresh() {
        guard isStarted, isEnabled else { return }
        if isPolling {
            refreshRequestedWhilePolling = true
            return
        }
        Task { @MainActor [weak self] in await self?.poll() }
    }

    func rowModels() -> [AutoQuitApplicationRowModel] {
        let nowUptime = clock.activeTime
        return platform.runningApplications().compactMap { runningApplication in
            guard let bundleIdentifier = runningApplication.bundleIdentifier else { return nil }
            let processIdentifier = runningApplication.processIdentifier
            let application = trackedApplications[processIdentifier]
            let idleEnabled = preferences.idleQuittingEnabled(for: bundleIdentifier)
            let appLastWindowEnabled = preferences.lastWindowQuittingEnabled(for: bundleIdentifier)
            return AutoQuitApplicationRowModel(
                processIdentifier: processIdentifier,
                bundleIdentifier: bundleIdentifier,
                name: runningApplication.localizedName ?? bundleIdentifier,
                icon: runningApplication.icon,
                idleQuittingEnabled: idleEnabled,
                lastWindowQuittingEnabled: appLastWindowEnabled,
                idleToggleEnabled: isEnabled,
                lastWindowToggleEnabled: isEnabled,
                countdownText: countdown(
                    for: application,
                    idleEnabled: idleEnabled,
                    nowUptime: nowUptime
                ),
                statusText: rowStatus(for: application, idleEnabled: idleEnabled, lastWindowEnabled: appLastWindowEnabled)
            )
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func refreshPermissionStatus() {
        guard isEnabled else { return }
        updatePermissionAvailability(
            accessibility: platform.accessibilityTrusted(prompt: false),
            inputMonitoring: platform.inputMonitoringTrusted()
        )
    }

}

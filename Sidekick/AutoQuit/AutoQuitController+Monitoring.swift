import AppKit
import Foundation

extension AutoQuitController {
    func poll() async {
        guard isStarted, isEnabled, !isPolling else { return }
        isPolling = true
        defer {
            isPolling = false
            if refreshRequestedWhilePolling {
                refreshRequestedWhilePolling = false
                refresh()
            }
        }

        let applications = platform.runningApplications()
        reconcile(applications)
        preferences.persistActivityTimestampsIfDue()
        guard !isAsleep else {
            onChange?()
            return
        }

        let accessibility = platform.accessibilityTrusted(prompt: false)
        let inputMonitoring = platform.inputMonitoringTrusted()
        updatePermissionAvailability(accessibility: accessibility, inputMonitoring: inputMonitoring)
        synchronizeInteractionMonitor()

        guard accessibilityPermissionGranted else {
            onChange?()
            return
        }

        let initialIdentities = identities(of: applications)
        let inspectedPIDs = Array(initialIdentities.keys)
        let scanGeneration = stateGeneration
        let results = await platform.inspect(processIdentifiers: inspectedPIDs)

        // Permission and ownership can change while Accessibility inspection is suspended.
        let currentAccessibility = platform.accessibilityTrusted(prompt: false)
        let currentInputMonitoring = platform.inputMonitoringTrusted()
        guard currentAccessibility == accessibilityPermissionGranted,
              currentInputMonitoring == inputMonitoringPermissionGranted else {
            updatePermissionAvailability(
                accessibility: currentAccessibility,
                inputMonitoring: currentInputMonitoring
            )
            refresh()
            return
        }
        guard !Task.isCancelled, preferences.isEnabled else { return }
        guard scanGeneration == stateGeneration else {
            refresh()
            return
        }
        guard currentAccessibility else {
            onChange?()
            return
        }

        let currentApplications = platform.runningApplications()
        guard identities(of: currentApplications) == initialIdentities else {
            reconcile(currentApplications)
            stateGeneration &+= 1
            onChange?()
            return
        }

        let now = Date()
        let nowUptime = clock.activeTime
        for runningApplication in currentApplications {
            let processIdentifier = runningApplication.processIdentifier
            guard var application = trackedApplications[processIdentifier],
                  application.bundleIdentifier == runningApplication.bundleIdentifier else {
                continue
            }
            let inspection = results[processIdentifier] ?? .unavailable
            application.name = runningApplication.localizedName ?? application.bundleIdentifier
            application.icon = runningApplication.icon
            applyInspection(
                inspection,
                to: &application,
                runningApplication: runningApplication,
                now: now,
                nowUptime: nowUptime
            )
            trackedApplications[processIdentifier] = application
        }
        stateGeneration &+= 1
        onChange?()
    }

    func reconcile(_ applications: [NSRunningApplication]) {
        var currentByPID: [pid_t: NSRunningApplication] = [:]
        for application in applications {
            guard application.bundleIdentifier != nil else { continue }
            currentByPID[application.processIdentifier] = application
        }
        preferences.retainActivityTimestamps(for: Set(currentByPID.values.compactMap(\.bundleIdentifier)))
        for processIdentifier in Array(trackedApplications.keys) where currentByPID[processIdentifier] == nil {
            if let pending = trackedApplications[processIdentifier]?.pendingQuit {
                platform.removeForceQuitNotice(identifier: pending.notificationIdentifier)
            }
            trackedApplications.removeValue(forKey: processIdentifier)
        }

        let now = Date()
        let nowUptime = clock.activeTime
        for runningApplication in applications {
            guard let bundleIdentifier = runningApplication.bundleIdentifier else { continue }
            let processIdentifier = runningApplication.processIdentifier
            if var existing = trackedApplications[processIdentifier] {
                guard existing.bundleIdentifier == bundleIdentifier else {
                    trackedApplications.removeValue(forKey: processIdentifier)
                    continue
                }
                existing.name = runningApplication.localizedName ?? bundleIdentifier
                existing.icon = runningApplication.icon
                trackedApplications[processIdentifier] = existing
                continue
            }

            let isStartupApplication = !hasCompletedStartupReconciliation
            let savedActivity = isStartupApplication
                && preferences.restartPolicy == .resumeSavedTimestamps
                ? preferences.activityTimestamp(for: bundleIdentifier)
                : nil
            let initialActivity = savedActivity.flatMap { $0 <= now ? $0 : nil } ?? now
            let elapsedActivity = max(0, now.timeIntervalSince(initialActivity))
            trackedApplications[processIdentifier] = TrackedApplication(
                processIdentifier: processIdentifier,
                bundleIdentifier: bundleIdentifier,
                name: runningApplication.localizedName ?? bundleIdentifier,
                icon: runningApplication.icon,
                lastActivity: initialActivity,
                lastActivityUptime: nowUptime - elapsedActivity,
                mustShowWindowBeforeLastWindowQuit: !isStartupApplication
                    && preferences.isEnabled
                    && preferences.lastWindowEnabled
            )
            preferences.setActivityTimestamp(initialActivity, for: bundleIdentifier)
        }
        hasCompletedStartupReconciliation = true
    }

    func applyInspection(
        _ inspection: AutoQuitInspection,
        to application: inout TrackedApplication,
        runningApplication: NSRunningApplication,
        now: Date,
        nowUptime: TimeInterval
    ) {
        guard inspection.isComplete else {
            application.inspectionUnavailable = true
            if application.pendingQuit != nil {
                updatePendingQuitPause(&application, blocked: true, nowUptime: nowUptime)
            }
            return
        }

        application.inspectionUnavailable = false
        let hasVisibleWindow = inspection.hasVisibleWindow
        let activeWork = inspection.isPlaybackActive || inspection.hasVisibleProgress
        let hasBlockingModal = inspection.hasBlockingModal
        let previouslyVisible = application.lastVisibleWindow
        let initialPendingQuitReason = application.pendingQuit?.reason

        if hasVisibleWindow {
            application.hasShownVisibleWindow = true
            application.mustShowWindowBeforeLastWindowQuit = false
            application.blockedUntilVisibilityChange = false
            if initialPendingQuitReason == .lastWindow {
                cancelPendingQuit(&application, suppressLastWindowRetry: false)
            }
        } else if activeWork {
            application.blockedUntilVisibilityChange = true
            if initialPendingQuitReason == .lastWindow {
                cancelPendingQuit(&application, suppressLastWindowRetry: true)
            }
        }

        application.activeWork = activeWork
        application.hasBlockingModal = hasBlockingModal
        application.lastVisibleWindow = hasVisibleWindow

        let lastWindowRuleEnabled = preferences.isEnabled
            && preferences.lastWindowEnabled
            && preferences.lastWindowQuittingEnabled(for: application.bundleIdentifier)

        if lastWindowRuleEnabled,
           !hasVisibleWindow,
           !activeWork,
           !hasBlockingModal,
           !application.blockedUntilVisibilityChange,
           !application.mustShowWindowBeforeLastWindowQuit,
           application.pendingQuit == nil,
           (previouslyVisible == true || previouslyVisible == nil) {
            beginQuit(
                for: &application,
                application: runningApplication,
                reason: .lastWindow,
                nowUptime: nowUptime
            )
        }

        if let pendingQuitReason = application.pendingQuit?.reason {
            let blocked = isAsleep || activeWork || hasBlockingModal
                || !accessibilityPermissionGranted
                || (pendingQuitReason == .idle && !inputMonitoringPermissionGranted)
            updatePendingQuitPause(&application, blocked: blocked, nowUptime: nowUptime)
            if let countdown = application.pendingQuit?.countdown,
               case let .running(until: dueAt) = countdown,
               dueAt <= nowUptime {
                forceQuit(&application, application: runningApplication, now: now, nowUptime: nowUptime)
            }
            return
        }

        let idleRuleEnabled = preferences.isEnabled
            && preferences.idleQuittingEnabled(for: application.bundleIdentifier)
            && inputMonitoringPermissionGranted
            && accessibilityPermissionGranted
        guard idleRuleEnabled,
              !activeWork,
              !hasBlockingModal,
              !application.idleForceSuppressed else { return }
        if nowUptime - application.lastActivityUptime >= preferences.idleTimeout {
            beginQuit(
                for: &application,
                application: runningApplication,
                reason: .idle,
                nowUptime: nowUptime
            )
        }
    }

    func beginQuit(
        for application: inout TrackedApplication,
        application runningApplication: NSRunningApplication,
        reason: QuitReason,
        nowUptime: TimeInterval
    ) {
        guard application.pendingQuit == nil else { return }
        _ = platform.sendQuit(to: runningApplication)
        let notificationIdentifier = "Sidekick.AutoQuit.\(application.processIdentifier).\(UUID().uuidString)"
        application.pendingQuit = PendingQuit(
            reason: reason,
            notificationIdentifier: notificationIdentifier,
            countdown: .running(until: nowUptime + preferences.forceQuitDelay)
        )
        platform.postForceQuitNotice(
            identifier: notificationIdentifier,
            applicationName: application.name,
            delay: preferences.forceQuitDelay
        )
    }

    func forceQuit(
        _ application: inout TrackedApplication,
        application runningApplication: NSRunningApplication,
        now: Date,
        nowUptime: TimeInterval
    ) {
        guard let pending = application.pendingQuit else { return }
        _ = platform.forceQuit(runningApplication)
        platform.removeForceQuitNotice(identifier: pending.notificationIdentifier)
        application.pendingQuit = nil
        if pending.reason == .lastWindow {
            application.blockedUntilVisibilityChange = true
        } else {
            application.idleForceSuppressed = true
        }
        application.lastActivity = max(application.lastActivity, now)
        application.lastActivityUptime = nowUptime
        preferences.setActivityTimestamp(application.lastActivity, for: application.bundleIdentifier)
        stateGeneration &+= 1
    }

    func cancelPendingQuit(_ application: inout TrackedApplication, suppressLastWindowRetry: Bool) {
        guard let pending = application.pendingQuit else { return }
        platform.removeForceQuitNotice(identifier: pending.notificationIdentifier)
        application.pendingQuit = nil
        if pending.reason == .lastWindow && suppressLastWindowRetry {
            application.blockedUntilVisibilityChange = true
        }
    }

    func updatePendingQuitPause(
        _ application: inout TrackedApplication,
        blocked: Bool,
        nowUptime: TimeInterval
    ) {
        guard var pending = application.pendingQuit else { return }
        switch pending.countdown {
        case let .running(until: dueAt):
            if blocked {
                pending.countdown = .paused(remaining: max(0, dueAt - nowUptime))
            }
        case let .paused(remaining: remaining):
            if !blocked {
                pending.countdown = .running(until: nowUptime + remaining)
            }
        }
        application.pendingQuit = pending
    }

    func pausePendingQuit(_ application: inout TrackedApplication, nowUptime: TimeInterval) {
        updatePendingQuitPause(&application, blocked: true, nowUptime: nowUptime)
    }

    func resumePendingQuit(_ application: inout TrackedApplication, nowUptime: TimeInterval) {
        updatePendingQuitPause(&application, blocked: false, nowUptime: nowUptime)
    }

    func updatePermissionAvailability(accessibility: Bool, inputMonitoring: Bool) {
        let accessibilityChanged = accessibilityWasGranted.map { $0 != accessibility } ?? false
        let inputChanged = inputMonitoringWasGranted.map { $0 != inputMonitoring } ?? false
        let accessibilityRecovered = accessibilityWasGranted == false && accessibility
        let inputMonitoringRecovered = inputMonitoringWasGranted == false && inputMonitoring

        accessibilityWasGranted = accessibility
        inputMonitoringWasGranted = inputMonitoring
        accessibilityPermissionGranted = accessibility
        inputMonitoringPermissionGranted = inputMonitoring

        if accessibilityRecovered || inputMonitoringRecovered {
            let now = Date()
            let nowUptime = clock.activeTime
            for processIdentifier in Array(trackedApplications.keys) {
                guard var application = trackedApplications[processIdentifier] else { continue }
                resetActivity(for: &application, at: now)
                application.idleForceSuppressed = false
                let pendingIdleQuit = application.pendingQuit?.reason == .idle
                let blocked = isAsleep || application.activeWork || application.hasBlockingModal
                    || application.inspectionUnavailable || !accessibility
                    || (pendingIdleQuit && !inputMonitoring)
                updatePendingQuitPause(&application, blocked: blocked, nowUptime: nowUptime)
                trackedApplications[processIdentifier] = application
            }
        } else if !accessibility || !inputMonitoring {
            let nowUptime = clock.activeTime
            for processIdentifier in Array(trackedApplications.keys) {
                guard var application = trackedApplications[processIdentifier] else { continue }
                if !accessibility || application.pendingQuit?.reason == .idle {
                    pausePendingQuit(&application, nowUptime: nowUptime)
                }
                trackedApplications[processIdentifier] = application
            }
        }

        synchronizeInteractionMonitor()
        if accessibilityChanged || inputChanged {
            stateGeneration &+= 1
            onChange?()
        }
    }

    func synchronizeInteractionMonitor() {
        guard isStarted, preferences.isEnabled, inputMonitoringPermissionGranted else {
            if let interactionMonitor {
                platform.removeInteractionMonitor(interactionMonitor)
                self.interactionMonitor = nil
            }
            return
        }
        guard interactionMonitor == nil else { return }
        interactionMonitor = platform.installInteractionMonitor { [weak self] processIdentifier in
            self?.recordInteraction(for: processIdentifier)
        }
    }

    func recordInteraction(for processIdentifier: pid_t) {
        guard var application = trackedApplications[processIdentifier] else { return }
        let reason = application.pendingQuit?.reason
        cancelPendingQuit(&application, suppressLastWindowRetry: reason == .lastWindow)
        resetActivity(for: &application)
        application.idleForceSuppressed = false
        trackedApplications[processIdentifier] = application
        stateGeneration &+= 1
        onChange?()
    }

    @objc func applicationDidLaunch(_ notification: Notification) {
        guard isStarted, isEnabled else { return }
        guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let bundleIdentifier = application.bundleIdentifier else { return }
        guard application.activationPolicy == .regular,
              application.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        let now = Date()
        let processIdentifier = application.processIdentifier
        trackedApplications[processIdentifier] = TrackedApplication(
            processIdentifier: processIdentifier,
            bundleIdentifier: bundleIdentifier,
            name: application.localizedName ?? bundleIdentifier,
            icon: application.icon,
            lastActivity: now,
            lastActivityUptime: clock.activeTime,
            mustShowWindowBeforeLastWindowQuit: preferences.isEnabled && preferences.lastWindowEnabled
        )
        preferences.setActivityTimestamp(now, for: bundleIdentifier)
        stateGeneration &+= 1
        onChange?()
    }

    @objc func applicationDidTerminate(_ notification: Notification) {
        guard isStarted, isEnabled else { return }
        guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        if let tracked = trackedApplications.removeValue(forKey: application.processIdentifier),
           let pending = tracked.pendingQuit {
            platform.removeForceQuitNotice(identifier: pending.notificationIdentifier)
        }
        stateGeneration &+= 1
        onChange?()
    }

    func identities(of applications: [NSRunningApplication]) -> [pid_t: String] {
        Dictionary(uniqueKeysWithValues: applications.compactMap { application in
            guard let bundleIdentifier = application.bundleIdentifier else { return nil }
            return (application.processIdentifier, bundleIdentifier)
        })
    }

}

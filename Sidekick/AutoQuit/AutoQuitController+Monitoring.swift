import AppKit
import Foundation

extension AutoQuitController {
    func poll() async {
        guard isStarted, isEnabled, !isPolling else { return }
        isPolling = true
        defer {
            // Re-tune on every exit — including the early returns below
            // (asleep, permissions, cancelled scan, identity mismatch)
            // that never reach the success tail. No-op when the
            // cadence already matches the tracked state.
            retunePollInterval()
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
        guard processIdentitiesMatch(initialIdentities, identities(of: currentApplications)) else {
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
        retunePollInterval()
    }

    func reconcile(_ applications: [NSRunningApplication]) {
        let currentIdentities = identities(of: applications)
        var currentByPID: [pid_t: NSRunningApplication] = [:]
        for application in applications {
            guard application.bundleIdentifier != nil else { continue }
            currentByPID[application.processIdentifier] = application
        }
        preferences.retainActivityTimestamps(for: Set(currentByPID.values.compactMap(\.bundleIdentifier)))
        prunePendingQuitRecords(for: currentIdentities)
        for processIdentifier in Array(trackedApplications.keys) where currentByPID[processIdentifier] == nil {
            removeTrackedApplication(processIdentifier: processIdentifier)
        }

        let now = Date()
        let nowUptime = clock.activeTime
        let nowAwakeTime = clock.awakeTimeSinceBoot
        for runningApplication in applications {
            guard let bundleIdentifier = runningApplication.bundleIdentifier else { continue }
            let processIdentifier = runningApplication.processIdentifier
            guard let identity = currentIdentities[processIdentifier] else { continue }
            if transitionTrackedApplication(to: runningApplication, identity: identity) == .same {
                continue
            }

            let isStartupApplication = !hasCompletedStartupReconciliation
            let savedActivity = isStartupApplication
                && preferences.restartPolicy == .resumeSavedTimestamps
                ? preferences.activityTimestamp(for: bundleIdentifier)
                : nil
            let initialActivity = savedActivity.flatMap { $0 <= now ? $0 : nil } ?? now
            let elapsedActivity = max(0, now.timeIntervalSince(initialActivity))
            var tracked = TrackedApplication(
                processIdentifier: processIdentifier,
                bundleIdentifier: bundleIdentifier,
                launchDate: identity.launchDate,
                name: runningApplication.localizedName ?? bundleIdentifier,
                icon: runningApplication.icon,
                lastActivity: initialActivity,
                lastActivityUptime: nowUptime - elapsedActivity,
                mustShowWindowBeforeLastWindowQuit: !isStartupApplication
                    && preferences.isEnabled
                    && preferences.lastWindowEnabled
            )
            tracked.pendingQuit = restorePendingQuit(
                for: processIdentifier,
                identity: identity,
                nowUptime: nowUptime,
                nowAwakeTime: nowAwakeTime
            )
            trackedApplications[processIdentifier] = tracked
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
        guard application.pendingQuit == nil,
              let identity = processIdentity(for: runningApplication),
              processIdentityMatch(
                ProcessIdentity(bundleIdentifier: application.bundleIdentifier, launchDate: application.launchDate),
                identity
              ) == .same else { return }
        _ = platform.sendQuit(to: runningApplication)
        let notificationIdentifier = "Sidekick.AutoQuit.\(application.processIdentifier).\(UUID().uuidString)"
        application.pendingQuit = PendingQuit(
            reason: reason,
            notificationIdentifier: notificationIdentifier,
            countdown: .running(until: nowUptime + preferences.forceQuitDelay)
        )
        persistPendingQuit(for: application)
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
        guard let pending = application.pendingQuit,
              let identity = processIdentity(for: runningApplication),
              processIdentityMatch(
                ProcessIdentity(bundleIdentifier: application.bundleIdentifier, launchDate: application.launchDate),
                identity
              ) == .same,
              platform.forceQuit(runningApplication) else { return }
        platform.removeForceQuitNotice(identifier: pending.notificationIdentifier)
        _ = preferences.removePendingQuitRecord(for: application.processIdentifier)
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
        _ = preferences.removePendingQuitRecord(for: application.processIdentifier)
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
        let previousCountdown = pending.countdown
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
        if pending.countdown != previousCountdown {
            persistPendingQuit(for: application)
        }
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
        guard isStarted, isEnabled,
              let notificationApplication = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
            return
        }
        let processIdentifier = notificationApplication.processIdentifier
        guard let application = platform.runningApplications().first(where: {
            $0.processIdentifier == processIdentifier
        }), let identity = processIdentity(for: application) else { return }
        guard application.activationPolicy == .regular,
              processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        let bundleIdentifier = identity.bundleIdentifier
        if transitionTrackedApplication(to: application, identity: identity) == .same { return }

        let now = Date()
        let nowUptime = clock.activeTime
        let nowAwakeTime = clock.awakeTimeSinceBoot
        let pendingQuit = restorePendingQuit(
            for: processIdentifier,
            identity: identity,
            nowUptime: nowUptime,
            nowAwakeTime: nowAwakeTime
        )
        let savedActivity = pendingQuit == nil
            ? nil
            : preferences.activityTimestamp(for: bundleIdentifier).flatMap { $0 <= now ? $0 : nil }
        let initialActivity = savedActivity ?? now
        let elapsedActivity = max(0, now.timeIntervalSince(initialActivity))
        var tracked = TrackedApplication(
            processIdentifier: processIdentifier,
            bundleIdentifier: bundleIdentifier,
            launchDate: identity.launchDate,
            name: application.localizedName ?? bundleIdentifier,
            icon: application.icon,
            lastActivity: initialActivity,
            lastActivityUptime: nowUptime - elapsedActivity,
            mustShowWindowBeforeLastWindowQuit: preferences.isEnabled && preferences.lastWindowEnabled
        )
        tracked.pendingQuit = pendingQuit
        trackedApplications[processIdentifier] = tracked
        preferences.setActivityTimestamp(initialActivity, for: bundleIdentifier)
        stateGeneration &+= 1
        retunePollInterval()
        onChange?()
    }

    @objc func applicationDidTerminate(_ notification: Notification) {
        guard isStarted, isEnabled else { return }
        reconcileCurrentApplications()
    }

    func reconcileCurrentApplications() {
        reconcile(platform.runningApplications())
        stateGeneration &+= 1
        retunePollInterval()
        onChange?()
    }

    func identities(of applications: [NSRunningApplication]) -> [pid_t: ProcessIdentity] {
        Dictionary(uniqueKeysWithValues: applications.compactMap { application in
            guard let identity = processIdentity(for: application) else { return nil }
            return (application.processIdentifier, identity)
        })
    }

}

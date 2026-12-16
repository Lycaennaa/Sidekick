import AppKit
import Foundation

extension AutoQuitController {
    func prunePendingQuitRecords(for currentIdentities: [pid_t: ProcessIdentity]) {
        let nowAwakeTime = clock.awakeTimeSinceBoot
        for record in preferences.allPendingQuitRecords() {
            let recordIdentity = ProcessIdentity(
                bundleIdentifier: record.bundleIdentifier,
                launchDate: record.launchDate
            )
            guard let currentIdentity = currentIdentities[record.processIdentifier],
                  processIdentityMatch(recordIdentity, currentIdentity) == .same,
                  pendingQuitRecordIsValid(record, nowAwakeTime: nowAwakeTime) else {
                removePendingQuitRecord(processIdentifier: record.processIdentifier)
                continue
            }
        }
    }

    func restorePendingQuit(
        for processIdentifier: pid_t,
        identity: ProcessIdentity,
        nowUptime: TimeInterval,
        nowAwakeTime: TimeInterval
    ) -> PendingQuit? {
        guard let record = preferences.pendingQuitRecord(for: processIdentifier) else { return nil }
        let recordIdentity = ProcessIdentity(
            bundleIdentifier: record.bundleIdentifier,
            launchDate: record.launchDate
        )
        guard processIdentityMatch(recordIdentity, identity) == .same,
              pendingQuitRecordIsValid(record, nowAwakeTime: nowAwakeTime) else {
            removePendingQuitRecord(processIdentifier: processIdentifier)
            return nil
        }
        let reason: QuitReason = switch record.reason {
        case .idle: .idle
        case .lastWindow: .lastWindow
        }
        let countdown: PendingQuit.Countdown = switch record.countdown {
        case let .running(untilAwakeTime):
            .running(until: nowUptime + max(0, untilAwakeTime - nowAwakeTime))
        case let .paused(remaining):
            .paused(remaining: remaining)
        }
        return PendingQuit(
            reason: reason,
            notificationIdentifier: record.notificationIdentifier,
            countdown: countdown
        )
    }

    func pendingQuitRecordIsValid(
        _ record: AutoQuitPreferences.PendingQuitRecord,
        nowAwakeTime: TimeInterval
    ) -> Bool {
        guard record.processIdentifier > 0,
              !record.bundleIdentifier.isEmpty,
              !record.notificationIdentifier.isEmpty,
              nowAwakeTime.isFinite,
              record.savedAtAwakeTime.isFinite,
              nowAwakeTime >= record.savedAtAwakeTime else { return false }
        switch record.countdown {
        case let .running(untilAwakeTime):
            let remaining = untilAwakeTime - nowAwakeTime
            return untilAwakeTime.isFinite
                && remaining.isFinite
                && remaining <= AutoQuitPreferences.maximumForceQuitDelay
        case let .paused(remaining):
            return remaining.isFinite
                && remaining >= 0
                && remaining <= AutoQuitPreferences.maximumForceQuitDelay
        }
    }

    func removePendingQuitRecord(processIdentifier: pid_t) {
        if let identifier = preferences.removePendingQuitRecord(for: processIdentifier) {
            platform.removeForceQuitNotice(identifier: identifier)
        }
    }

    func persistPendingQuit(for application: TrackedApplication) {
        guard let pending = application.pendingQuit else {
            _ = preferences.removePendingQuitRecord(for: application.processIdentifier)
            return
        }
        let awakeTime = clock.awakeTimeSinceBoot
        guard awakeTime.isFinite else { return }
        let persistedCountdown: AutoQuitPreferences.PendingQuitRecord.Countdown
        switch pending.countdown {
        case let .running(until: dueAt):
            let activeTime = clock.activeTime
            guard dueAt.isFinite, activeTime.isFinite else { return }
            persistedCountdown = .running(
                untilAwakeTime: awakeTime + max(0, dueAt - activeTime)
            )
        case let .paused(remaining):
            guard remaining.isFinite else { return }
            persistedCountdown = .paused(remaining: max(0, remaining))
        }
        let reason: AutoQuitPreferences.PendingQuitRecord.Reason = switch pending.reason {
        case .idle: .idle
        case .lastWindow: .lastWindow
        }
        preferences.setPendingQuitRecord(
            AutoQuitPreferences.PendingQuitRecord(
                processIdentifier: application.processIdentifier,
                bundleIdentifier: application.bundleIdentifier,
                launchDate: application.launchDate,
                reason: reason,
                notificationIdentifier: pending.notificationIdentifier,
                countdown: persistedCountdown,
                savedAtAwakeTime: awakeTime
            )
        )
    }
}
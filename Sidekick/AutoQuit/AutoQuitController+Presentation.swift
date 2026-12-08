import AppKit
import Foundation

extension AutoQuitController {
    func countdown(
        for application: TrackedApplication?,
        idleEnabled: Bool,
        nowUptime: TimeInterval
    ) -> String {
        guard isEnabled, let application else { return "—" }
        if let pending = application.pendingQuit {
            switch pending.countdown {
            case let .running(until: dueAt):
                return "Force quit in \(Self.duration(max(0, dueAt - nowUptime)))"
            case .paused:
                return "Force quit paused"
            }
        }
        if application.activeWork || application.hasBlockingModal || application.inspectionUnavailable {
            return "Paused"
        }
        guard accessibilityPermissionGranted, inputMonitoringPermissionGranted, idleEnabled else {
            return "—"
        }
        return Self.duration(max(0, preferences.idleTimeout - (nowUptime - application.lastActivityUptime)))
    }

    func rowStatus(
        for application: TrackedApplication?,
        idleEnabled: Bool,
        lastWindowEnabled: Bool
    ) -> String {
        guard isEnabled else { return "Auto Quit is off" }
        guard accessibilityPermissionGranted else { return "Accessibility access required" }
        if !inputMonitoringPermissionGranted && idleEnabled { return "Input Monitoring access required" }
        if let application, application.inspectionUnavailable { return "Accessibility inspection unavailable" }
        if let application, application.hasBlockingModal { return "Waiting for dialog or sheet" }
        if let application, application.activeWork { return "Protected while work is active" }
        if let pending = application?.pendingQuit {
            return pending.reason == .idle ? "Quit requested for inactivity" : "Quit requested after windows closed"
        }
        if application?.idleForceSuppressed == true { return "Force quit cancelled; waiting for activity" }
        let lastWindowRuleEnabled = preferences.lastWindowEnabled && lastWindowEnabled
        switch (idleEnabled, lastWindowRuleEnabled) {
        case (true, true): return "Idle and last-window rules"
        case (true, false): return "Idle rule"
        case (false, true): return "Last-window rule"
        case (false, false): return "Excluded"
        }
    }

    static func duration(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval.rounded(.up)))
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let remainingSeconds = seconds % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, remainingSeconds)
            : String(format: "%02d:%02d", minutes, remainingSeconds)
    }
}

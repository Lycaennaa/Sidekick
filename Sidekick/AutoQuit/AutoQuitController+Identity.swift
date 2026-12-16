import AppKit
import Foundation

extension AutoQuitController {
    enum ProcessIdentityMatch: Equatable {
        case same
        case different
        case unknown
    }

    func processIdentity(for application: NSRunningApplication) -> ProcessIdentity? {
        guard let bundleIdentifier = application.bundleIdentifier else { return nil }
        return ProcessIdentity(
            bundleIdentifier: bundleIdentifier,
            launchDate: platform.processStartDate(for: application.processIdentifier) ?? application.launchDate
        )
    }

    func processIdentityMatch(_ first: ProcessIdentity, _ second: ProcessIdentity) -> ProcessIdentityMatch {
        guard first.bundleIdentifier == second.bundleIdentifier else { return .different }
        guard let firstLaunchDate = first.launchDate, let secondLaunchDate = second.launchDate else {
            return .unknown
        }
        return firstLaunchDate == secondLaunchDate ? .same : .different
    }

    func transitionTrackedApplication(
        to runningApplication: NSRunningApplication,
        identity: ProcessIdentity
    ) -> ProcessIdentityMatch? {
        let processIdentifier = runningApplication.processIdentifier
        guard var tracked = trackedApplications[processIdentifier] else { return nil }
        let trackedIdentity = ProcessIdentity(
            bundleIdentifier: tracked.bundleIdentifier,
            launchDate: tracked.launchDate
        )
        let match = processIdentityMatch(trackedIdentity, identity)
        switch match {
        case .same:
            tracked.name = runningApplication.localizedName ?? identity.bundleIdentifier
            tracked.icon = runningApplication.icon
            trackedApplications[processIdentifier] = tracked
        case .different, .unknown:
            removeTrackedApplication(processIdentifier: processIdentifier)
        }
        return match
    }

    func processIdentitiesMatch(
        _ first: [pid_t: ProcessIdentity],
        _ second: [pid_t: ProcessIdentity]
    ) -> Bool {
        guard Set(first.keys) == Set(second.keys) else { return false }
        return first.allSatisfy { processIdentifier, identity in
            guard let currentIdentity = second[processIdentifier] else { return false }
            return processIdentityMatch(identity, currentIdentity) == .same
        }
    }
}
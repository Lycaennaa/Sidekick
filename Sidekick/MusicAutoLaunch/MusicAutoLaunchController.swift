import AppKit

@MainActor
final class MusicAutoLaunchController: NSObject {
    private typealias TerminationRequester = @MainActor (NSRunningApplication) -> Bool
    private typealias ReplacementOpener = @MainActor (URL) -> Bool

    private struct PendingTermination {
        let application: NSRunningApplication
        let observation: NSKeyValueObservation
        let timeout: DispatchWorkItem
    }

    private static let terminationObservationTimeout: TimeInterval = 10

    private let settings: AppSettings
    private let workspace: NSWorkspace
    private let blockedBundleIdentifiers: Set<String>
    private let onReplacementFailure: () -> Void
    private let requestTermination: TerminationRequester
    private let replacementOpener: ReplacementOpener
    private let mediaKeyLaunchGuard = MusicMediaKeyLaunchGuard()
    private var isObservingLaunches = false
    private var pendingTerminations: [pid_t: PendingTermination] = [:]

    init(
        settings: AppSettings,
        workspace: NSWorkspace = .shared,
        blockedBundleIdentifiers: Set<String> = AppSettings.musicAutoLaunchBundleIdentifiers,
        onReplacementFailure: @escaping () -> Void = {},
        terminationRequester: (@MainActor (NSRunningApplication) -> Bool)? = nil,
        replacementOpener: (@MainActor (URL) -> Bool)? = nil
    ) {
        self.settings = settings
        self.workspace = workspace
        self.blockedBundleIdentifiers = blockedBundleIdentifiers
        self.onReplacementFailure = onReplacementFailure
        self.requestTermination = terminationRequester ?? { $0.terminate() }
        self.replacementOpener = replacementOpener ?? { workspace.open($0) }
        super.init()
    }

    func applySettings() {
        guard settings.musicAutoLaunchBlockingEnabled else {
            stop()
            return
        }
        if !mediaKeyLaunchGuard.start() {
            NSLog("Sidekick: MediaRemote pre-launch registration is unavailable; using the post-launch close fallback.")
        }
        guard !isObservingLaunches else { return }

        workspace.notificationCenter.addObserver(
            self,
            selector: #selector(applicationDidLaunch(_:)),
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil
        )
        isObservingLaunches = true

        for application in workspace.runningApplications {
            closeIfBlocked(application)
        }
    }

    func stop() {
        for processIdentifier in Array(pendingTerminations.keys) {
            cancelPendingTermination(for: processIdentifier)
        }
        mediaKeyLaunchGuard.stop()
        guard isObservingLaunches else { return }
        workspace.notificationCenter.removeObserver(
            self,
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil
        )
        isObservingLaunches = false
    }

    @objc private func applicationDidLaunch(_ notification: Notification) {
        guard settings.musicAutoLaunchBlockingEnabled,
              let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
                as? NSRunningApplication else {
            return
        }
        closeIfBlocked(application)
    }

    private func closeIfBlocked(_ application: NSRunningApplication) {
        guard settings.musicAutoLaunchBlockingEnabled,
              let bundleIdentifier = application.bundleIdentifier,
              blockedBundleIdentifiers.contains(bundleIdentifier) else {
            return
        }

        guard configuredReplacementURL() != nil else {
            _ = requestTermination(application)
            return
        }

        terminateAndWaitForExit(application)
    }

    private func terminateAndWaitForExit(_ application: NSRunningApplication) {
        let processIdentifier = application.processIdentifier
        guard pendingTerminations[processIdentifier] == nil else { return }

        let observation = application.observe(\.isTerminated, options: [.new]) { [weak self] _, change in
            guard change.newValue == true else { return }
            Task { @MainActor [weak self] in
                self?.completePendingTermination(for: processIdentifier)
            }
        }
        let timeout = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.expirePendingTermination(for: processIdentifier)
            }
        }
        pendingTerminations[processIdentifier] = PendingTermination(
            application: application,
            observation: observation,
            timeout: timeout
        )

        let terminationRequested = requestTermination(application)
        guard terminationRequested || application.isTerminated else {
            cancelPendingTermination(for: processIdentifier)
            return
        }

        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.terminationObservationTimeout,
            execute: timeout
        )
        if application.isTerminated {
            completePendingTermination(for: processIdentifier)
        }
    }

    private func completePendingTermination(for processIdentifier: pid_t) {
        guard let pending = pendingTerminations[processIdentifier],
              pending.application.isTerminated else {
            return
        }
        cancelPendingTermination(for: processIdentifier)

        guard settings.musicAutoLaunchBlockingEnabled,
              let replacementURL = configuredReplacementURL() else {
            return
        }
        guard replacementOpener(replacementURL) else {
            onReplacementFailure()
            return
        }
    }

    private func expirePendingTermination(for processIdentifier: pid_t) {
        guard let pending = pendingTerminations[processIdentifier] else { return }
        if pending.application.isTerminated {
            completePendingTermination(for: processIdentifier)
        } else {
            cancelPendingTermination(for: processIdentifier)
        }
    }

    private func cancelPendingTermination(for processIdentifier: pid_t) {
        guard let pending = pendingTerminations.removeValue(forKey: processIdentifier) else { return }
        pending.timeout.cancel()
        pending.observation.invalidate()
    }

    private func configuredReplacementURL() -> URL? {
        guard let replacementURL = settings.musicAutoLaunchReplacementURL else { return nil }
        if replacementURL.isFileURL,
           let replacementBundleIdentifier = Bundle(url: replacementURL)?.bundleIdentifier,
           blockedBundleIdentifiers.contains(replacementBundleIdentifier) {
            return nil
        }
        return replacementURL
    }
}

import AppKit
import ApplicationServices
import Foundation
import os

@MainActor
final class FinderSelectionObservationMonitor {
    static let finderBundleIdentifier = "com.apple.finder"

    private static let observedNotifications: [CFString] = [
        kAXCreatedNotification as CFString,
        kAXWindowCreatedNotification as CFString,
        kAXSheetCreatedNotification as CFString,
        kAXFocusedWindowChangedNotification as CFString,
        kAXFocusedUIElementChangedNotification as CFString
    ]
    private static let selectionNotifications: [CFString] = [
        kAXSelectedRowsChangedNotification as CFString,
        kAXSelectedChildrenChangedNotification as CFString
    ]

    private let workspace: NSWorkspace
    private let onAccessibilityChange: () -> Void
    private var observer: AXObserver?
    private var observedApplicationElement: AXUIElement?
    private var observedProcessIdentifier: pid_t?
    private var isStarted = false
    private var selectionObservationElements: [AXUIElement] = []
    private var selectionCache = FinderOpenTrashAlertSelectionCache()
    private var pendingAccessibilityInspection: Task<Void, Never>?
    private var accessibilityInspectionGeneration: UInt64 = 0
    private var lastLoggedAccessibilityTrust: Bool?
    private var lastLoggedSelectionReadResult: String?

    var isObservingFinder: Bool { observer != nil }
    var currentFinderProcessIdentifier: pid_t? { observedProcessIdentifier }
    var cachedApplicationURL: URL? { selectionCache.applicationURL }

    init(workspace: NSWorkspace, onAccessibilityChange: @escaping () -> Void) {
        self.workspace = workspace
        self.onAccessibilityChange = onAccessibilityChange
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        let center = workspace.notificationCenter
        center.addObserver(
            self,
            selector: #selector(applicationDidLaunch(_:)),
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(applicationDidTerminate(_:)),
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil
        )
        refreshAccessibilityAuthorization()
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        workspace.notificationCenter.removeObserver(self)
        detachFromFinder()
    }

    func refreshAccessibilityAuthorization() {
        guard isStarted else { return }
        let isTrusted = AXIsProcessTrusted()
        if lastLoggedAccessibilityTrust != isTrusted {
            lastLoggedAccessibilityTrust = isTrusted
            FinderOpenTrashAlertReader.logger.info(
                "Accessibility trust for Finder monitoring: \(isTrusted, privacy: .public)"
            )
        }
        guard isTrusted else {
            FinderOpenTrashAlertReader.logger.debug("Finder AX observer detached while Accessibility is untrusted")
            detachFromFinder()
            return
        }
        guard let finder = runningFinder() else {
            FinderOpenTrashAlertReader.logger.debug("Finder process is unavailable for AX observation")
            detachFromFinder()
            return
        }
        if observedProcessIdentifier == finder.processIdentifier, observer != nil {
            scheduleAccessibilityInspection()
        } else {
            attach(to: finder)
        }
    }

    func cacheSelectedApplication(at applicationURL: URL) {
        guard isStarted else {
            FinderOpenTrashAlertReader.logger.debug(
                "Finder selection cache request ignored because the monitor is not started"
            )
            return
        }
        guard FinderRunningApplicationLookup.isApplicationBundle(applicationURL) else {
            FinderOpenTrashAlertReader.logger.debug(
                "Finder selection cache request rejected because the item is not an app bundle"
            )
            return
        }
        guard !FinderRunningApplicationLookup.applications(at: applicationURL).isEmpty else {
            FinderOpenTrashAlertReader.logger.debug(
                "Finder selection cache request rejected because the app is not running"
            )
            return
        }
        selectionCache.update(
            with: .selected([applicationURL.standardizedFileURL]),
            isSelectionChange: true
        )
        FinderOpenTrashAlertReader.logger.debug("Finder selection cache request accepted")
    }

    func cacheMatchedApplication(at applicationURL: URL) {
        selectionCache.update(
            with: .selected([applicationURL.standardizedFileURL]),
            isSelectionChange: true
        )
    }

    func prepareForAlertInspection(finderIsFrontmost: Bool, finderHasFocusedDialog: Bool) {
        let maximumRequests = selectionCache.applicationURL == nil
            ? FinderCutPasteSelectionReader.maximumSynchronousAccessibilityRequests
            : 16
        if finderIsFrontmost && (!finderHasFocusedDialog || selectionCache.applicationURL == nil) {
            updateSelectionCache(isSelectionChange: true, maximumRequests: maximumRequests)
        } else if selectionCache.applicationURL == nil {
            updateSelectionCache(isSelectionChange: false, maximumRequests: maximumRequests)
        }
    }

    @objc private func applicationDidLaunch(_ notification: Notification) {
        guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
            as? NSRunningApplication,
              application.bundleIdentifier == Self.finderBundleIdentifier else {
            return
        }
        attach(to: application)
    }

    @objc private func applicationDidTerminate(_ notification: Notification) {
        guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
            as? NSRunningApplication,
              application.processIdentifier == observedProcessIdentifier else {
            return
        }
        detachFromFinder()
    }

    private func runningFinder() -> NSRunningApplication? {
        workspace.runningApplications.first {
            $0.bundleIdentifier == Self.finderBundleIdentifier && !$0.isTerminated
        }
    }

    private func attach(to application: NSRunningApplication) {
        guard isStarted,
              application.bundleIdentifier == Self.finderBundleIdentifier,
              !application.isTerminated else {
            return
        }
        let isTrusted = AXIsProcessTrusted()
        if lastLoggedAccessibilityTrust != isTrusted {
            lastLoggedAccessibilityTrust = isTrusted
            FinderOpenTrashAlertReader.logger.info(
                "Accessibility trust for Finder monitoring: \(isTrusted, privacy: .public)"
            )
        }
        guard isTrusted else { return }
        if observedProcessIdentifier == application.processIdentifier, observer != nil {
            return
        }
        detachFromFinder()

        let processIdentifier = application.processIdentifier
        var createdObserver: AXObserver?
        let creationError = AXObserverCreate(
            processIdentifier,
            Self.accessibilityCallback,
            &createdObserver
        )
        guard creationError == .success, let createdObserver else {
            FinderOpenTrashAlertReader.logger.error(
                "AXObserverCreate for Finder failed with status \(creationError.rawValue, privacy: .public)"
            )
            return
        }

        let applicationElement = AXUIElementCreateApplication(processIdentifier)
        // The observer and its run-loop source stay owned by this instance until stop/detach.
        let context = Unmanaged.passUnretained(self).toOpaque()
        var registeredNotificationCount = 0
        for notification in Self.observedNotifications {
            let error = AXObserverAddNotification(
                createdObserver,
                applicationElement,
                notification,
                context
            )
            if error == .success || error == .notificationAlreadyRegistered {
                registeredNotificationCount += 1
            }
        }
        // Only treat the observer as live when every notification
        // attached. A partial registration (e.g. sheet creation
        // missing) must not disable the poll fallback, which is the
        // only path that catches alerts the observer missed.
        guard registeredNotificationCount == Self.observedNotifications.count else {
            FinderOpenTrashAlertReader.logger.error(
                "Finder AX observer registered only \(registeredNotificationCount, privacy: .public) of \(Self.observedNotifications.count, privacy: .public) notifications (pid: \(processIdentifier, privacy: .public))"
            )
            return
        }

        observer = createdObserver
        observedApplicationElement = applicationElement
        observedProcessIdentifier = processIdentifier
        CFRunLoopAddSource(
            CFRunLoopGetMain(),
            AXObserverGetRunLoopSource(createdObserver),
            .commonModes
        )
        refreshSelectionObservationTargets()
        updateSelectionCache(isSelectionChange: true)
        FinderOpenTrashAlertReader.logger.info(
            "Finder AX observer attached (pid: \(processIdentifier, privacy: .public), notifications: \(registeredNotificationCount, privacy: .public))"
        )
    }

    private func detachFromFinder() {
        cancelPendingAccessibilityInspection()
        removeSelectionObservationTargets()
        guard let observer else {
            observedApplicationElement = nil
            observedProcessIdentifier = nil
            selectionCache.reset()
            return
        }
        if let observedApplicationElement {
            for notification in Self.observedNotifications {
                _ = AXObserverRemoveNotification(
                    observer,
                    observedApplicationElement,
                    notification
                )
            }
        }
        CFRunLoopRemoveSource(
            CFRunLoopGetMain(),
            AXObserverGetRunLoopSource(observer),
            .commonModes
        )
        self.observer = nil
        observedApplicationElement = nil
        observedProcessIdentifier = nil
        selectionCache.reset()
    }

    private func removeSelectionObservationTargets() {
        guard let observer else {
            selectionObservationElements.removeAll()
            return
        }
        for element in selectionObservationElements {
            for notification in Self.selectionNotifications {
                _ = AXObserverRemoveNotification(observer, element, notification)
            }
        }
        selectionObservationElements.removeAll()
    }

    private func refreshSelectionObservationTargets() {
        guard let observer, let applicationElement = observedApplicationElement else { return }
        removeSelectionObservationTargets()
        var budget = FinderAccessibilityMessageBudget()
        guard var element = FinderAccessibilityAttributeReader.copyElement(
            from: applicationElement,
            attribute: kAXFocusedUIElementAttribute as CFString,
            budget: &budget
        ) else {
            return
        }

        var targets: [AXUIElement] = []
        for _ in 0..<8 {
            targets.append(element)
            guard let parent = FinderAccessibilityAttributeReader.copyElement(
                from: element,
                attribute: kAXParentAttribute as CFString,
                budget: &budget
            ) else {
                break
            }
            element = parent
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        for target in targets {
            var didRegister = false
            for notification in Self.selectionNotifications {
                let error = AXObserverAddNotification(observer, target, notification, context)
                if error == .success || error == .notificationAlreadyRegistered {
                    didRegister = true
                }
            }
            if didRegister {
                selectionObservationElements.append(target)
            }
        }
    }

    private func updateSelectionCache(
        isSelectionChange: Bool,
        maximumRequests: Int = FinderAccessibilityMessageBudget.maximumRequests
    ) {
        guard let processIdentifier = observedProcessIdentifier else { return }
        var budget = FinderAccessibilityMessageBudget(maximumRequests: maximumRequests)
        let result = FinderCutPasteSelectionReader.readSelectionSynchronously(
            processIdentifier: processIdentifier,
            budget: &budget
        )
        let resultDescription: String
        switch result {
        case let .selected(urls):
            let applicationBundleCount = urls.filter {
                $0.pathExtension.caseInsensitiveCompare("app") == .orderedSame
            }.count
            resultDescription = "selected items=\(urls.count) app bundles=\(applicationBundleCount)"
        case .selectionLimitExceeded:
            resultDescription = "selection limit exceeded"
        case .unavailable:
            resultDescription = "unavailable"
        }
        if lastLoggedSelectionReadResult != resultDescription {
            lastLoggedSelectionReadResult = resultDescription
            FinderOpenTrashAlertReader.logger.debug(
                "Finder selection read result: \(resultDescription, privacy: .public)"
            )
        }
        selectionCache.update(with: result, isSelectionChange: isSelectionChange)
    }

    private func handleAccessibilityNotification(_ notification: String) {
        guard isStarted else { return }
        let focusedElementChanged =
            notification == (kAXFocusedUIElementChangedNotification as String)
        let selectionChanged = Self.selectionNotifications.contains {
            ($0 as String) == notification
        }
        if focusedElementChanged {
            refreshSelectionObservationTargets()
            updateSelectionCache(isSelectionChange: false)
        } else if selectionChanged {
            updateSelectionCache(isSelectionChange: true)
        }
        scheduleAccessibilityInspection()
    }

    private func scheduleAccessibilityInspection() {
        guard let processIdentifier = observedProcessIdentifier else { return }
        pendingAccessibilityInspection?.cancel()
        accessibilityInspectionGeneration &+= 1
        let generation = accessibilityInspectionGeneration
        pendingAccessibilityInspection = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(80))
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  self.isStarted,
                  self.observedProcessIdentifier == processIdentifier,
                  self.accessibilityInspectionGeneration == generation else {
                return
            }
            self.pendingAccessibilityInspection = nil
            self.accessibilityDidChange()
        }
    }

    private func cancelPendingAccessibilityInspection() {
        accessibilityInspectionGeneration &+= 1
        pendingAccessibilityInspection?.cancel()
        pendingAccessibilityInspection = nil
    }

    private func accessibilityDidChange() {
        guard isStarted, observedProcessIdentifier != nil else { return }
        onAccessibilityChange()
    }


    private static let accessibilityCallback: AXObserverCallback = {
        _, _, notification, context in
        guard let context else { return }
        let monitor = Unmanaged<FinderSelectionObservationMonitor>
            .fromOpaque(context)
            .takeUnretainedValue()
        let notificationName = notification as String
        // AXObserver callbacks run on the main run loop where this source is installed.
        MainActor.assumeIsolated {
            monitor.handleAccessibilityNotification(notificationName)
        }
    }
}

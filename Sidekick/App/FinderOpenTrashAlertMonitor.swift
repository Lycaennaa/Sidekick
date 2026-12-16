import AppKit
import ApplicationServices
import Foundation

@MainActor
final class FinderOpenTrashAlertMonitor {
    private static let finderBundleIdentifier = "com.apple.finder"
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
    private let onOpenTrashAlert: (URL) -> Void
    private var observer: AXObserver?
    private var observedApplicationElement: AXUIElement?
    private var observedProcessIdentifier: pid_t?
    private var isStarted = false
    private var isHandlingAlert = false
    private var selectionObservationElements: [AXUIElement] = []
    private var selectionCache = FinderOpenTrashAlertSelectionCache()
    private var pendingAccessibilityInspection: Task<Void, Never>?
    private var accessibilityInspectionGeneration: UInt64 = 0
    private var alertPollingTask: Task<Void, Never>?
    private var alertPollingGeneration: UInt64 = 0
    private let alertHandoff = FinderOpenTrashAlertHandoff()

    var isObservingFinder: Bool { observer != nil }
    var currentFinderProcessIdentifier: pid_t? { observedProcessIdentifier }
    var cachedApplicationURL: URL? { selectionCache.applicationURL }

    func cacheSelectedApplication(at applicationURL: URL) {
        guard isStarted else {
            return
        }
        guard FinderRunningApplicationLookup.isApplicationBundle(applicationURL) else {
            return
        }
        guard !FinderRunningApplicationLookup.applications(at: applicationURL).isEmpty else {
            return
        }
        selectionCache.update(
            with: .selected([applicationURL.standardizedFileURL]),
            isSelectionChange: true
        )
    }

    init(
        workspace: NSWorkspace = .shared,
        onOpenTrashAlert: @escaping (URL) -> Void
    ) {
        self.workspace = workspace
        self.onOpenTrashAlert = onOpenTrashAlert
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        startAlertPolling()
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
        alertHandoff.cancel()
        isHandlingAlert = false
        stopAlertPolling()
        workspace.notificationCenter.removeObserver(self)
        detachFromFinder()
    }

    func refreshAccessibilityAuthorization() {
        guard isStarted else { return }
        guard AXIsProcessTrusted() else {
            detachFromFinder()
            return
        }
        guard let finder = runningFinder() else {
            detachFromFinder()
            return
        }
        if observedProcessIdentifier == finder.processIdentifier, observer != nil {
            scheduleAccessibilityInspection()
        } else {
            attach(to: finder)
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
              !application.isTerminated,
              AXIsProcessTrusted() else {
            return
        }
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
        guard registeredNotificationCount > 0 else {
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
        guard var element = copyElement(
            from: applicationElement,
            attribute: kAXFocusedUIElementAttribute as CFString,
            budget: &budget
        ) else {
            return
        }

        var targets: [AXUIElement] = []
        for _ in 0..<8 {
            targets.append(element)
            guard let parent = copyElement(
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

    private func copyElement(
        from element: AXUIElement,
        attribute: CFString,
        budget: inout FinderAccessibilityMessageBudget
    ) -> AXUIElement? {
        guard budget.beginRequest(on: element) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: AXUIElement.self)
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
        guard !isHandlingAlert,
              isStarted,
              let processIdentifier = observedProcessIdentifier,
              let applicationURL = selectionCache.applicationURL else {
            return
        }
        guard let matchedApplicationURL = FinderOpenTrashAlertReader
            .dismissOpenAppTrashAlert(
                in: processIdentifier,
                selectedApplicationURL: applicationURL
            ) else {
            return
        }

        handleOpenTrashAlert(matchedApplicationURL)
    }

    private func startAlertPolling() {
        guard alertPollingTask == nil else { return }
        alertPollingGeneration &+= 1
        let generation = alertPollingGeneration
        alertPollingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
                guard let self,
                      !Task.isCancelled,
                      self.isStarted,
                      self.alertPollingGeneration == generation else {
                    return
                }
                self.pollFocusedFinderDialog()
            }
        }
    }

    private func stopAlertPolling() {
        alertPollingGeneration &+= 1
        alertPollingTask?.cancel()
        alertPollingTask = nil
    }

    private func pollFocusedFinderDialog() {
        guard !isHandlingAlert,
              isStarted,
              let processIdentifier = observedProcessIdentifier else {
            return
        }

        let focusedDialog = FinderOpenTrashAlertReader.hasFocusedDialog(
            in: processIdentifier
        )
        if workspace.frontmostApplication?.bundleIdentifier == Self.finderBundleIdentifier,
           !focusedDialog || selectionCache.applicationURL == nil {
            updateSelectionCache(isSelectionChange: true, maximumRequests: 16)
        }
        guard focusedDialog else { return }

        let selectedApplicationURL = selectionCache.applicationURL
        guard let matchedApplicationURL = FinderOpenTrashAlertReader
            .dismissOpenAppTrashAlert(
                in: processIdentifier,
                selectedApplicationURL: selectedApplicationURL
            ) else {
            return
        }
        if selectionCache.applicationURL == nil {
            selectionCache.update(
                with: .selected([matchedApplicationURL]),
                isSelectionChange: true
            )
        }
        handleOpenTrashAlert(matchedApplicationURL)
    }

    private func handleOpenTrashAlert(_ applicationURL: URL) {
        guard !isHandlingAlert,
              let processIdentifier = observedProcessIdentifier else {
            return
        }
        isHandlingAlert = true
        alertHandoff.waitForDialogToClose(
            for: applicationURL,
            processIdentifier: processIdentifier,
            isCurrent: { [weak self] in
                guard let self else { return false }
                return self.isStarted
                    && self.isHandlingAlert
                    && self.observedProcessIdentifier == processIdentifier
            },
            onOpen: { [weak self] applicationURL in
                self?.onOpenTrashAlert(applicationURL)
            },
            onFinished: { [weak self] in
                self?.isHandlingAlert = false
            }
        )
    }

    private static let accessibilityCallback: AXObserverCallback = {
        _, _, notification, context in
        guard let context else { return }
        let monitor = Unmanaged<FinderOpenTrashAlertMonitor>
            .fromOpaque(context)
            .takeUnretainedValue()
        let notificationName = notification as String
        // AXObserver callbacks run on the main run loop where this source is installed.
        MainActor.assumeIsolated {
            monitor.handleAccessibilityNotification(notificationName)
        }
    }
}
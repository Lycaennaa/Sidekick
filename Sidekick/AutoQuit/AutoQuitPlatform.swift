import Darwin
import AppKit
import ApplicationServices
import CoreGraphics
import ServiceManagement
import UserNotifications


struct AutoQuitInspection: Sendable {
    let isComplete: Bool
    let hasVisibleWindow: Bool
    let isPlaybackActive: Bool
    let hasVisibleProgress: Bool
    let hasBlockingModal: Bool

    nonisolated static let unavailable = AutoQuitInspection(
        isComplete: false,
        hasVisibleWindow: false,
        isPlaybackActive: false,
        hasVisibleProgress: false,
        hasBlockingModal: false
    )
}

nonisolated private struct AccessibilityNodeInspection {
    let isComplete: Bool
    let hasBlockingModal: Bool
    let isPlaybackActive: Bool
    let hasVisibleProgress: Bool
    let children: [AXUIElement]
}

nonisolated private struct AccessibilityTreeInspection {
    let isComplete: Bool
    let isPlaybackActive: Bool
    let hasVisibleProgress: Bool
    let hasBlockingModal: Bool
}
@MainActor
protocol AutoQuitPlatform: AnyObject {
    func runningApplications() -> [NSRunningApplication]
    func processStartDate(for processIdentifier: pid_t) -> Date?
    func accessibilityTrusted(prompt: Bool) -> Bool
    func inputMonitoringTrusted() -> Bool
    func requestInputMonitoring() -> Bool
    func installInteractionMonitor(onInteraction: @escaping @MainActor @Sendable (pid_t) -> Void) -> Any?
    func removeInteractionMonitor(_ token: Any)
    func inspect(processIdentifiers: [pid_t]) async -> [pid_t: AutoQuitInspection]
    func sendQuit(to application: NSRunningApplication) -> Bool
    func forceQuit(_ application: NSRunningApplication) -> Bool
    func requestNotificationAuthorization()
    func postForceQuitNotice(identifier: String, applicationName: String, delay: TimeInterval)
    func removeForceQuitNotice(identifier: String)
    func setLaunchAtLogin(_ enabled: Bool) throws
    var isRegisteredAtLogin: Bool { get }
}

@MainActor
private func autoQuitEligibleApplications(
    in applications: [NSRunningApplication],
    sidekickBundleIdentifier: String?,
    currentProcessIdentifier: pid_t
) -> [NSRunningApplication] {
    let sidekickBuildCount = sidekickBundleIdentifier.map { bundleIdentifier in
        applications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier == bundleIdentifier
        }.count
    } ?? 1

    return applications.filter { application in
        application.activationPolicy == .regular
            && application.bundleIdentifier != nil
            && !MacAutoQuitPlatform.isSystemApplication(
                bundleIdentifier: application.bundleIdentifier,
                bundleURL: application.bundleURL
            )
            && !shouldExcludeSidekickFromAutoQuit(
                applicationBundleIdentifier: application.bundleIdentifier,
                applicationBundleURL: application.bundleURL,
                isCurrentProcess: application.processIdentifier == currentProcessIdentifier,
                sidekickBundleIdentifier: sidekickBundleIdentifier,
                sidekickBuildCount: sidekickBuildCount
            )
    }
}

func shouldExcludeSidekickFromAutoQuit(
    applicationBundleIdentifier: String?,
    applicationBundleURL: URL?,
    isCurrentProcess: Bool,
    sidekickBundleIdentifier: String?,
    sidekickBuildCount: Int
) -> Bool {
    guard let sidekickBundleIdentifier,
          applicationBundleIdentifier == sidekickBundleIdentifier else {
        return isCurrentProcess
    }
    if let path = applicationBundleURL?.resolvingSymlinksInPath().standardizedFileURL.path,
       path == "/Applications" || path.hasPrefix("/Applications/") {
        return true
    }
    return isCurrentProcess && sidekickBuildCount == 1
}

@MainActor
final class MacAutoQuitPlatform: AutoQuitPlatform {
    private lazy var notificationCenter = UNUserNotificationCenter.current()
    private static let forceQuitCategory = "Sidekick.AutoQuit.ForceQuit"
    static let cancelForceQuitAction = "Sidekick.AutoQuit.CancelForceQuit"




    func runningApplications() -> [NSRunningApplication] {
        autoQuitEligibleApplications(
            in: NSWorkspace.shared.runningApplications,
            sidekickBundleIdentifier: Bundle.main.bundleIdentifier,
            currentProcessIdentifier: ProcessInfo.processInfo.processIdentifier
        )
    }
    func processStartDate(for processIdentifier: pid_t) -> Date? {
        var information = proc_bsdinfo()
        let byteCount = withUnsafeMutablePointer(to: &information) { pointer in
            proc_pidinfo(
                processIdentifier,
                PROC_PIDTBSDINFO,
                0,
                pointer,
                Int32(MemoryLayout<proc_bsdinfo>.size)
            )
        }
        guard byteCount == Int32(MemoryLayout<proc_bsdinfo>.size) else { return nil }
        let seconds = TimeInterval(information.pbi_start_tvsec)
            + TimeInterval(information.pbi_start_tvusec) / 1_000_000
        guard seconds.isFinite, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    func accessibilityTrusted(prompt: Bool) -> Bool {
        let options: CFDictionary? = prompt
            ? ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            : nil
        return AXIsProcessTrustedWithOptions(options)
    }

    func inputMonitoringTrusted() -> Bool { CGPreflightListenEventAccess() }
    func requestInputMonitoring() -> Bool { CGRequestListenEventAccess() }

    func installInteractionMonitor(onInteraction: @escaping @MainActor @Sendable (pid_t) -> Void) -> Any? {
        let mask: NSEvent.EventTypeMask = [
            .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel,
            .gesture, .magnify, .rotate, .swipe, .pressure
        ]
        return NSEvent.addGlobalMonitorForEvents(
            matching: mask,
            handler: Self.interactionMonitorHandler(
                frontmostProcessIdentifier: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
                onInteraction: onInteraction
            )
        )
    }

    static func interactionMonitorHandler(
        frontmostProcessIdentifier: @escaping @MainActor () -> pid_t?,
        onInteraction: @escaping @MainActor @Sendable (pid_t) -> Void
    ) -> @Sendable (NSEvent) -> Void {
        { _ in
            // AppKit invokes global monitor handlers on the main thread. Capture the PID before any task hop.
            MainActor.assumeIsolated {
                guard let processIdentifier = frontmostProcessIdentifier() else { return }
                onInteraction(processIdentifier)
            }
        }
    }

    func removeInteractionMonitor(_ token: Any) { NSEvent.removeMonitor(token) }

    func inspect(processIdentifiers: [pid_t]) async -> [pid_t: AutoQuitInspection] {
        let currentProcessIdentifier = getpid()
        // Querying this process can re-enter AppKit accessibility callbacks, so keep it out of
        // the detached scan where those main-actor callbacks would trap.
        let inspectedProcessIdentifiers = processIdentifiers.filter {
            $0 != currentProcessIdentifier
        }
        return await Task.detached(priority: .utility) {
            let audioInspection = AutoQuitCoreAudioInspector.inspect()
            var inspections: [pid_t: AutoQuitInspection] = [:]
            for processIdentifier in inspectedProcessIdentifiers {
                inspections[processIdentifier] = Self.inspectProcess(
                    processIdentifier,
                    isPlaybackActive: audioInspection.activeProcessIdentifiers.contains(processIdentifier),
                    isPlaybackStateComplete: audioInspection.isPlaybackStateKnown(for: processIdentifier)
                )
            }
            return inspections
        }.value
    }

    nonisolated private static func inspectProcess(
        _ processIdentifier: pid_t,
        isPlaybackActive: Bool,
        isPlaybackStateComplete: Bool
    ) -> AutoQuitInspection {
        let app = AXUIElementCreateApplication(processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.08)
        let (windowsError, rawWindows) = copyAttribute(app, kAXWindowsAttribute as String)
        guard windowsError == .success, let windows = rawWindows as? [AXUIElement] else {
            return .unavailable
        }
        return inspectWindows(
            windows,
            isPlaybackActive: isPlaybackActive,
            isPlaybackStateComplete: isPlaybackStateComplete
        )
    }

    nonisolated private static func inspectWindows(
        _ windows: [AXUIElement],
        isPlaybackActive: Bool,
        isPlaybackStateComplete: Bool
    ) -> AutoQuitInspection {
        var inspectionComplete = true
        var hasVisibleWindow = false
        var nodes: [(AXUIElement, Int)] = []
        for window in windows {
            AXUIElementSetMessagingTimeout(window, 0.08)
            let (minimizedError, minimizedValue) = copyAttribute(window, kAXMinimizedAttribute as String)
            if minimizedError == .success, let minimized = minimizedValue as? Bool {
                hasVisibleWindow = hasVisibleWindow || !minimized
            } else {
                inspectionComplete = false
            }
            nodes.append((window, 0))
        }

        let tree = inspectAccessibilityTree(nodes, isPlaybackActive: isPlaybackActive)
        return AutoQuitInspection(
            isComplete: isPlaybackStateComplete && inspectionComplete && tree.isComplete,
            hasVisibleWindow: hasVisibleWindow,
            isPlaybackActive: tree.isPlaybackActive,
            hasVisibleProgress: tree.hasVisibleProgress,
            hasBlockingModal: tree.hasBlockingModal
        )
    }

    nonisolated private static func inspectAccessibilityTree(
        _ initialNodes: [(AXUIElement, Int)],
        isPlaybackActive initiallyPlaying: Bool
    ) -> AccessibilityTreeInspection {
        var inspectionComplete = true
        var isPlaybackActive = initiallyPlaying
        var hasVisibleProgress = false
        var hasBlockingModal = false
        var nodes = initialNodes
        var cursor = 0
        while cursor < nodes.count && cursor < 240 {
            let (element, depth) = nodes[cursor]
            cursor += 1
            let inspection = inspectAccessibilityNode(element)
            inspectionComplete = inspectionComplete && inspection.isComplete
            isPlaybackActive = isPlaybackActive || inspection.isPlaybackActive
            hasVisibleProgress = hasVisibleProgress || inspection.hasVisibleProgress
            hasBlockingModal = hasBlockingModal || inspection.hasBlockingModal
            if depth < 5 {
                nodes.append(contentsOf: inspection.children.map { ($0, depth + 1) })
            } else if !inspection.children.isEmpty {
                inspectionComplete = false
            }
        }
        if cursor < nodes.count { inspectionComplete = false }
        return AccessibilityTreeInspection(
            isComplete: inspectionComplete,
            isPlaybackActive: isPlaybackActive,
            hasVisibleProgress: hasVisibleProgress,
            hasBlockingModal: hasBlockingModal
        )
    }

    nonisolated private static func inspectAccessibilityNode(
        _ element: AXUIElement
    ) -> AccessibilityNodeInspection {
        let (roleError, roleValue) = copyAttribute(element, kAXRoleAttribute as String)
        let role = roleValue as? String ?? ""
        let (subroleError, subroleValue) = copyAttribute(element, "AXSubrole")
        let subrole = subroleValue as? String ?? ""
        let roleAndSubroleIsComplete = roleAndSubroleInspectionIsComplete(
            roleError: roleError,
            role: role,
            subroleError: subroleError
        )

        let (valueError, value) = copyAttribute(element, kAXValueAttribute as String)
        let labelReads = [
            copyAttribute(element, kAXTitleAttribute as String),
            copyAttribute(element, kAXDescriptionAttribute as String),
            copyAttribute(element, kAXHelpAttribute as String)
        ]
        let text = textInspection(labelReads: labelReads, valueError: valueError, value: value)
        let progress = progressInspection(role: role, valueError: valueError, value: value, element: element)
        let children = childElements(element)
        return AccessibilityNodeInspection(
            isComplete: roleAndSubroleIsComplete && text.inspectionComplete
                && progress.isComplete && children.isComplete,
            hasBlockingModal: isBlockingModal(role: role, subrole: subrole),
            isPlaybackActive: textIndicatesPlayback(text.values),
            hasVisibleProgress: progress.hasVisibleProgress,
            children: children.elements
        )
    }

    nonisolated private static func progressInspection(
        role: String,
        valueError: AXError,
        value: CFTypeRef?,
        element: AXUIElement
    ) -> (isComplete: Bool, hasVisibleProgress: Bool) {
        guard role == (kAXProgressIndicatorRole as String) else { return (true, false) }
        let (maximumError, maximum) = copyAttribute(element, kAXMaxValueAttribute as String)
        let progress = progressState(
            valueError: valueError,
            value: value,
            maximumError: maximumError,
            maximumValue: maximum
        )
        return (progress.inspectionComplete, progress.hasVisibleProgress)
    }

    nonisolated private static func childElements(
        _ element: AXUIElement
    ) -> (isComplete: Bool, elements: [AXUIElement]) {
        let (childrenError, rawChildren) = copyAttribute(element, kAXChildrenAttribute as String)
        guard childrenError == .success, let children = rawChildren as? [AXUIElement] else {
            return (childrenError == .noValue, [])
        }
        return (true, children)
    }

    nonisolated private static func textIndicatesPlayback(_ values: [String]) -> Bool {
        let text = values.joined(separator: " ").lowercased()
        return text.contains("pause") || text.contains("now playing")
            || text.contains("playing video") || text.contains("playing audio")
    }

    nonisolated private static func copyAttribute(
        _ element: AXUIElement,
        _ name: String
    ) -> (AXError, CFTypeRef?) {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return (error, value)
    }


    nonisolated static func isBlockingModal(role: String, subrole: String) -> Bool {
        role == (kAXSheetRole as String) || role == "AXDialog" || subrole == "AXDialog"
    }

    nonisolated static func roleAndSubroleInspectionIsComplete(
        roleError: AXError,
        role: String,
        subroleError: AXError
    ) -> Bool {
        guard roleError == .success, !role.isEmpty else { return false }
        return subroleError == .success
            || subroleError == .noValue
            || (subroleError == .attributeUnsupported && role != (kAXWindowRole as String))
    }

    nonisolated static func progressState(
        valueError: AXError,
        value: CFTypeRef?,
        maximumError: AXError,
        maximumValue: CFTypeRef?
    ) -> (inspectionComplete: Bool, hasVisibleProgress: Bool) {
        guard valueError == .success,
              let value = value as? NSNumber,
              maximumError == .success,
              let maximum = maximumValue as? NSNumber else {
            return (false, false)
        }
        let progressValue = value.doubleValue
        let maximumValue = maximum.doubleValue
        guard progressValue.isFinite,
              maximumValue.isFinite,
              progressValue >= 0,
              maximumValue > 0,
              progressValue <= maximumValue else {
            return (false, false)
        }
        return (true, progressValue < maximumValue)
    }

    nonisolated static func textInspection(
        labelReads: [(AXError, CFTypeRef?)],
        valueError: AXError,
        value: CFTypeRef?
    ) -> (values: [String], inspectionComplete: Bool) {
        var inspectionComplete = valueError == .success
            || valueError == .noValue
            || valueError == .attributeUnsupported
        var values: [String] = []
        for (error, attributeValue) in labelReads {
            if error != .success && error != .noValue && error != .attributeUnsupported {
                inspectionComplete = false
            }
            guard error == .success else { continue }
            if let string = attributeValue as? String {
                values.append(string)
            } else if let number = attributeValue as? NSNumber {
                values.append(number.stringValue)
            }
        }
        if valueError == .success {
            if let string = value as? String {
                values.append(string)
            } else if let number = value as? NSNumber {
                values.append(number.stringValue)
            }
        }
        return (values, inspectionComplete)
    }

    func sendQuit(to application: NSRunningApplication) -> Bool { application.terminate() }
    func forceQuit(_ application: NSRunningApplication) -> Bool { application.forceTerminate() }

    func requestNotificationAuthorization() {
        registerNotificationCategory()
        notificationCenter.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func postForceQuitNotice(identifier: String, applicationName: String, delay: TimeInterval) {
        let content = UNMutableNotificationContent()
        content.title = "Sidekick requested a quit"
        content.body = "Force quit \(applicationName) in \(Self.durationDescription(delay))."
        content.categoryIdentifier = Self.forceQuitCategory
        content.sound = .default
        notificationCenter.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }

    func removeForceQuitNotice(identifier: String) {
        notificationCenter.removePendingNotificationRequests(withIdentifiers: [identifier])
        notificationCenter.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    func setLaunchAtLogin(_ enabled: Bool) throws {
        if enabled { try SMAppService.mainApp.register() }
        else { try SMAppService.mainApp.unregister() }
    }

    var isRegisteredAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    private func registerNotificationCategory() {
        let categoryIdentifier = Self.forceQuitCategory
        let actionIdentifier = Self.cancelForceQuitAction
        notificationCenter.getNotificationCategories { [categoryIdentifier, actionIdentifier] categories in
            let action = UNNotificationAction(
                identifier: actionIdentifier,
                title: "Cancel force quit",
                options: []
            )
            let category = UNNotificationCategory(
                identifier: categoryIdentifier,
                actions: [action],
                intentIdentifiers: [],
                options: []
            )
            UNUserNotificationCenter.current()
                .setNotificationCategories(categories.union([category]))
        }
    }

    private static let protectedSystemBundleIdentifiers: Set<String> = [
        "com.apple.finder",
        "com.apple.dock",
        "com.apple.systemuiserver",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.loginwindow",
        "com.apple.systempreferences",
        "com.apple.Safari",
    ]
    private static let protectedSystemApplicationPaths = [
        "/System/Applications",
        "/System/Library/CoreServices",
        "/System/Library/PreferencePanes"
    ]

    static func isSystemApplication(bundleIdentifier: String?, bundleURL: URL?) -> Bool {
        if let bundleIdentifier, protectedSystemBundleIdentifiers.contains(bundleIdentifier) { return true }
        guard let path = bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path else { return false }
        let logicalPath = logicalSystemApplicationPath(path)
        return protectedSystemApplicationPaths.contains { root in
            logicalPath == root || logicalPath.hasPrefix(root + "/")
        }
    }

    private static func logicalSystemApplicationPath(_ path: String) -> String {
        let cryptexSystemRoot = "/System/Volumes/Preboot/Cryptexes/App/System"
        guard path == cryptexSystemRoot || path.hasPrefix(cryptexSystemRoot + "/") else { return path }
        return "/System" + path.dropFirst(cryptexSystemRoot.count)
    }

    private static func durationDescription(_ duration: TimeInterval) -> String {
        let minutes = max(1, Int((duration / 60).rounded()))
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }
}

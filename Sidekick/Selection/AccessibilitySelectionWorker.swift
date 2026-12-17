import AppKit
@preconcurrency import ApplicationServices

nonisolated final class AccessibilityElementReference: @unchecked Sendable {
    // This immutable handle is only dereferenced by AccessibilitySelectionWorker on its serial queue.
    let element: AXUIElement

    init(_ element: AXUIElement) {
        self.element = element
    }
}

nonisolated struct AccessibilityTextRange: Equatable, Sendable {
    let location: Int
    let length: Int

    var cfRange: CFRange {
        CFRange(location: location, length: length)
    }
}

// @unchecked Sendable is safe because every lease-state access is protected by this lock.
nonisolated final class AccessibilityDeleteAuthorization: @unchecked Sendable {
    private enum State {
        case pending
        case claimed
        case committed
        case revoked
    }

    private let lock = NSLock()
    private var state = State.pending

    func invalidate() {
        lock.lock()
        defer { lock.unlock() }
        switch state {
        case .pending, .claimed:
            state = .revoked
        case .committed, .revoked:
            break
        }
    }

    func claim(
        expectedText: String,
        currentText: String?,
        expectedRange: AccessibilityTextRange,
        currentRange: AccessibilityTextRange?
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard case .pending = state,
              currentText == expectedText,
              currentRange == expectedRange else {
            state = .revoked
            return false
        }
        state = .claimed
        return true
    }

    func commit() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard case .claimed = state else { return false }
        state = .committed
        return true
    }
}

nonisolated struct AccessibilitySelectionQuery: Sendable {
    let processIdentifier: pid_t
    let bundleIdentifier: String?
    let excludedBundleIdentifiers: Set<String>
    let quartzSamplePoints: [CGPoint]

    init(
        processIdentifier: pid_t,
        bundleIdentifier: String?,
        excludedBundleIdentifiers: Set<String>,
        quartzSamplePoints: [CGPoint] = []
    ) {
        self.processIdentifier = processIdentifier
        self.bundleIdentifier = bundleIdentifier
        self.excludedBundleIdentifiers = excludedBundleIdentifiers
        self.quartzSamplePoints = quartzSamplePoints
    }
}

nonisolated struct AccessibilitySelectionSnapshot: Sendable {
    let id: UUID
    let text: String
    let selectedRange: AccessibilityTextRange?
    let applicationBundleIdentifier: String?
    let selectedTextBounds: CGRect?
    let focusedElement: AccessibilityElementReference
    let isEditable: Bool
}

nonisolated enum AccessibilitySelectionReadOutcome: Sendable {
    case selection(AccessibilitySelectionSnapshot)
    case secureField
    case ignoredControl
    case none
}

nonisolated enum TextSelectionChromePolicy {
    private static let nonTextChromeRoles: Set<String> = [
        kAXScrollBarRole,
        kAXValueIndicatorRole,
        kAXSliderRole,
        kAXSplitterRole,
        kAXGrowAreaRole,
        "AXTitleBar",
        kAXToolbarRole,
        kAXMenuBarRole,
        kAXMenuBarItemRole,
        kAXMenuRole,
        kAXMenuItemRole,
        kAXRulerRole,
        kAXRulerMarkerRole,
        kAXMatteRole,
        "AXDockItem"
    ]
    private static let nonTextChromeSubroles: Set<String> = [
        kAXCloseButtonSubrole,
        kAXMinimizeButtonSubrole,
        kAXZoomButtonSubrole,
        kAXFullScreenButtonSubrole,
        kAXToolbarButtonSubrole,
        kAXSortButtonSubrole
    ]
    private static let atomicInteractiveControlRoles: Set<String> = [
        kAXButtonRole,
        kAXCheckBoxRole,
        kAXRadioButtonRole,
        kAXPopUpButtonRole,
        kAXMenuButtonRole,
        kAXDisclosureTriangleRole,
        kAXIncrementorRole,
        kAXColorWellRole,
        "AXTabButton",
        kAXLevelIndicatorRole,
        kAXProgressIndicatorRole,
        kAXBusyIndicatorRole,
        kAXRelevanceIndicatorRole
    ]
    private static let hitOnlyInteractiveControlRoles: Set<String> = [
        kAXTabGroupRole
    ]

    static func isNonTextChrome(
        role: String?,
        subrole: String?,
        ancestorRoles: [String]
    ) -> Bool {
        if let role, nonTextChromeRoles.contains(role) {
            return true
        }
        if let subrole, nonTextChromeSubroles.contains(subrole) {
            return true
        }
        return ancestorRoles.contains(where: nonTextChromeRoles.contains)
    }

    static func isNonTextInteractiveControl(
        role: String?,
        ancestorRoles: [String] = []
    ) -> Bool {
        if let role,
           atomicInteractiveControlRoles.contains(role)
            || hitOnlyInteractiveControlRoles.contains(role) {
            return true
        }
        return ancestorRoles.contains(where: atomicInteractiveControlRoles.contains)
    }

}

actor AccessibilitySelectionWorker {
    typealias ReadOperation = @Sendable (AccessibilitySelectionQuery) -> AccessibilitySelectionReadOutcome

    // Accessibility calls run serially off the UI actor; cancelled waiters leave without queuing an AX call.
    private let queue = DispatchQueue(label: "app.sidekick.selection-accessibility", qos: .userInitiated)
    private let readOperation: ReadOperation
    private var operationInFlight = false

    init(
        readOperation: @escaping ReadOperation = { query in
            AccessibilitySelectionInspector.readSelection(query: query)
        }
    ) {
        self.readOperation = readOperation
    }

    func readSelection(query: AccessibilitySelectionQuery) async -> AccessibilitySelectionReadOutcome {
        guard await acquireOperationSlot() else { return .none }
        defer { operationInFlight = false }

        return await performRead(query: query) { $0 }
    }

    func selectionMatches(
        query: AccessibilitySelectionQuery,
        expectedText: String,
        expectedRange: AccessibilityTextRange?,
        expectedFocusedElement: AccessibilityElementReference,
        expectedIsEditable: Bool
    ) async -> AccessibilitySelectionSnapshot? {
        guard await acquireOperationSlot() else { return nil }
        defer { operationInFlight = false }

        return await performRead(query: query) { outcome in
            guard case let .selection(snapshot) = outcome,
                  snapshot.text == expectedText,
                  snapshot.selectedRange == expectedRange,
                  snapshot.isEditable == expectedIsEditable,
                  CFEqual(snapshot.focusedElement.element, expectedFocusedElement.element) else {
                return nil
            }
            return snapshot
        }
    }

    private func performRead<Result: Sendable>(
        query: AccessibilitySelectionQuery,
        transform: @escaping @Sendable (AccessibilitySelectionReadOutcome) -> Result
    ) async -> Result {
        let queue = self.queue
        let readOperation = self.readOperation
        return await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: transform(readOperation(query)))
            }
        }
    }

    func readSelection(
        processIdentifier: pid_t,
        bundleIdentifier: String?,
        excluding excludedBundleIdentifiers: Set<String>,
        quartzSamplePoints: [CGPoint] = []
    ) async -> AccessibilitySelectionSnapshot? {
        let query = AccessibilitySelectionQuery(
            processIdentifier: processIdentifier,
            bundleIdentifier: bundleIdentifier,
            excludedBundleIdentifiers: excludedBundleIdentifiers,
            quartzSamplePoints: quartzSamplePoints
        )
        guard case let .selection(snapshot) = await readSelection(query: query) else {
            return nil
        }
        return snapshot
    }

    func deleteSelectedText(
        in focusedElement: AccessibilityElementReference,
        expectedText: String,
        expectedRange: AccessibilityTextRange,
        authorization: AccessibilityDeleteAuthorization
    ) async -> Bool {
        guard await acquireOperationSlot() else { return false }
        defer { operationInFlight = false }

        let queue = self.queue
        return await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: AccessibilitySelectionInspector.deleteSelectedText(
                    in: focusedElement.element,
                    expectedText: expectedText,
                    expectedRange: expectedRange,
                    authorization: authorization
                ))
            }
        }
    }

    private func acquireOperationSlot() async -> Bool {
        while operationInFlight {
            guard !Task.isCancelled else { return false }
            do {
                try await Task.sleep(for: .milliseconds(10))
            } catch {
                return false
            }
        }
        guard !Task.isCancelled else { return false }
        operationInFlight = true
        return true
    }
}

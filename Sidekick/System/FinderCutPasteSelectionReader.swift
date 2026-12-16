import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
nonisolated struct FinderAccessibilityMessageBudget {
    static let maximumRequests = 64
    static let requestTimeout: Float = 0.002

    private var remainingRequests: Int

    init() {
        remainingRequests = Self.maximumRequests
    }

    init(maximumRequests: Int) {
        remainingRequests = max(0, maximumRequests)
    }

    mutating func beginRequest(on element: AXUIElement) -> Bool {
        guard remainingRequests > 0,
              AXUIElementSetMessagingTimeout(element, Self.requestTimeout) == .success else {
            return false
        }
        remainingRequests -= 1
        return true
    }
}

nonisolated enum FinderCutPasteSelectionReader {
    enum Result: Equatable, Sendable {
        case selected(Set<URL>)
        case selectionLimitExceeded
        case unavailable
    }

    enum AuthorizationStatus: Equatable, Sendable {
        case allowed
        case notRequested
        case denied
        case unavailable
    }

    enum Validation: Equatable {
        case matchesSelection
        case doesNotMatchSelection
        case selectionLimitExceeded
        case automationUnavailable
    }

    private static let finderBundleIdentifier = "com.apple.finder"
    static let maximumSelectedItemCount = 40
    static let maximumSynchronousAccessibilityRequests = FinderAccessibilityMessageBudget.maximumRequests
    static let accessibilityRequestTimeout = FinderAccessibilityMessageBudget.requestTimeout
    static var maximumSynchronousAccessibilityMessagingDuration: TimeInterval {
        Double(maximumSynchronousAccessibilityRequests) * Double(accessibilityRequestTimeout)
    }

    struct CutCapture: Sendable {
        let selection: Result
        let authorizationTask: Task<AuthorizationStatus, Never>

        func cancelAuthorization() {
            authorizationTask.cancel()
        }

        func authorizationStatus() async -> AuthorizationStatus {
            await authorizationTask.value
        }
    }

    @MainActor
    static func captureCut(
        processIdentifier: pid_t?,
        accessibilityBudget: inout FinderAccessibilityMessageBudget,
        selectionReader: @MainActor (pid_t?, inout FinderAccessibilityMessageBudget) -> Result,
        authorizationReader: @escaping @Sendable () async -> AuthorizationStatus
    ) -> CutCapture {
        let selection = selectionReader(processIdentifier, &accessibilityBudget)
        let authorizationTask = Task.detached(priority: .userInitiated) {
            await authorizationReader()
        }
        return CutCapture(selection: selection, authorizationTask: authorizationTask)
    }

    static func readSelectionSynchronously(processIdentifier: pid_t?) -> Result {
        var budget = FinderAccessibilityMessageBudget()
        return readSelectionSynchronously(processIdentifier: processIdentifier, budget: &budget)
    }

    static func readSelectionSynchronously(
        processIdentifier: pid_t?,
        budget: inout FinderAccessibilityMessageBudget
    ) -> Result {
        guard let processIdentifier, AXIsProcessTrusted() else { return .unavailable }
        let application = AXUIElementCreateApplication(processIdentifier)
        var focusedValue: CFTypeRef?
        guard budget.beginRequest(on: application),
              AXUIElementCopyAttributeValue(
                application,
                kAXFocusedUIElementAttribute as CFString,
                &focusedValue
              ) == .success,
              let focusedValue,
              CFGetTypeID(focusedValue) == AXUIElementGetTypeID() else {
            return .unavailable
        }

        var currentElement: AXUIElement? = unsafeDowncast(focusedValue, to: AXUIElement.self)
        var focusedItemURL: URL?
        var foundSelectionContainer = false
        for _ in 0..<6 {
            guard let element = currentElement else { break }
            switch selectedElements(of: element, budget: &budget) {
            case .unavailable:
                return .unavailable
            case .selectionLimitExceeded:
                return .selectionLimitExceeded
            case .unsupported:
                break
            case let .elements(elements):
                foundSelectionContainer = true
                if !elements.isEmpty {
                    var selectedURLs = Set<URL>()
                    for selectedElement in elements {
                        guard case let .url(url) = fileURL(of: selectedElement, budget: &budget) else {
                            return .unavailable
                        }
                        selectedURLs.insert(url)
                    }
                    guard selectedURLs.count == elements.count else { return .unavailable }
                    return .selected(selectedURLs)
                }
            }

            if focusedItemURL == nil {
                switch fileURL(of: element, budget: &budget) {
                case let .url(url):
                    focusedItemURL = url
                case .missing:
                    break
                case .unavailable:
                    return .unavailable
                }
            }

            var parentValue: CFTypeRef?
            guard budget.beginRequest(on: element) else { return .unavailable }
            let parentStatus = AXUIElementCopyAttributeValue(
                element,
                kAXParentAttribute as CFString,
                &parentValue
            )
            if parentStatus == .attributeUnsupported || parentStatus == .noValue {
                break
            }
            guard parentStatus == .success,
                  let parentValue,
                  CFGetTypeID(parentValue) == AXUIElementGetTypeID() else {
                return .unavailable
            }
            currentElement = unsafeDowncast(parentValue, to: AXUIElement.self)
        }
        if let focusedItemURL { return .selected([focusedItemURL]) }
        return foundSelectionContainer ? .selected([]) : .unavailable
    }

    private enum SelectedElementsRead {
        case elements([AXUIElement])
        case selectionLimitExceeded
        case unsupported
        case unavailable
    }

    private enum FileURLRead {
        case url(URL)
        case missing
        case unavailable
    }


    private static func selectedElements(
        of element: AXUIElement,
        budget: inout FinderAccessibilityMessageBudget
    ) -> SelectedElementsRead {
        for attribute in [kAXSelectedRowsAttribute, kAXSelectedChildrenAttribute] {
            var valueCount: CFIndex = 0
            guard budget.beginRequest(on: element) else { return .unavailable }
            let countStatus = AXUIElementGetAttributeValueCount(
                element,
                attribute as CFString,
                &valueCount
            )
            if countStatus == .attributeUnsupported
                || countStatus == .noValue
                || countStatus == .illegalArgument {
                continue
            }
            guard countStatus == .success, valueCount >= 0 else { return .unavailable }
            guard valueCount <= CFIndex(maximumSelectedItemCount) else {
                return .selectionLimitExceeded
            }
            guard valueCount > 0 else { return .elements([]) }
            guard budget.beginRequest(on: element) else { return .unavailable }
            var values: CFArray?
            guard AXUIElementCopyAttributeValues(
                element,
                attribute as CFString,
                0,
                valueCount,
                &values
            ) == .success,
                  let values,
                  let selected = values as? [AXUIElement],
                  selected.count == valueCount else {
                return .unavailable
            }
            return .elements(selected)
        }
        return .unsupported
    }

    private static func fileURL(
        of element: AXUIElement,
        budget: inout FinderAccessibilityMessageBudget
    ) -> FileURLRead {
        guard budget.beginRequest(on: element) else { return .unavailable }
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXURLAttribute as CFString, &value)
        if status == .attributeUnsupported || status == .noValue { return .missing }
        guard status == .success,
              let value,
              CFGetTypeID(value) == CFURLGetTypeID(),
              let url = value as? URL else {
            return .unavailable
        }
        return .url(url.standardizedFileURL)
    }
    static func authorizationStatus() async -> AuthorizationStatus {
        await Task.detached(priority: .utility) {
            authorizationStatusSynchronously(askUserIfNeeded: false)
        }.value
    }

    static func requestAuthorization() async -> AuthorizationStatus {
        await Task.detached(priority: .userInitiated) {
            authorizationStatusSynchronously(askUserIfNeeded: true)
        }.value
    }

    @MainActor
    static func validate(
        pasteboard: NSPasteboard,
        expectedChangeCount: Int,
        capture: CutCapture?
    ) async -> Validation {
        guard let capture else { return .doesNotMatchSelection }
        if capture.selection == .selectionLimitExceeded { return .selectionLimitExceeded }
        guard pasteboard.changeCount == expectedChangeCount,
              let items = PasteboardSnapshot.boundedItems(
                from: pasteboard,
                maximumItems: PasteboardSnapshotPolicy.maximumItems,
                rejectingOverflow: true
              ),
              !items.isEmpty,
              items.allSatisfy({
                  $0.types.count <= PasteboardSnapshotPolicy.maximumTypesPerItem
                      && PasteboardTypePolicy.containsFileURL(
                          in: $0,
                          maximumTypesPerItem: PasteboardSnapshotPolicy.maximumTypesPerItem
                      )
              }),
              let pasteboardURLs = await PasteboardSnapshot.boundedFileURLs(
                from: pasteboard,
                maximumItems: PasteboardSnapshotPolicy.maximumItems,
                maximumTypesPerItem: PasteboardSnapshotPolicy.maximumTypesPerItem,
                expectedChangeCount: expectedChangeCount
              ),
              pasteboardURLs.count == items.count,
              pasteboard.changeCount == expectedChangeCount else {
            return .doesNotMatchSelection
        }

        let authorizationStatus = await capture.authorizationStatus()
        guard pasteboard.changeCount == expectedChangeCount else {
            return .doesNotMatchSelection
        }
        guard authorizationStatus == .allowed else {
            return .automationUnavailable
        }
        guard case let .selected(selectedURLs) = capture.selection else {
            return .doesNotMatchSelection
        }
        let clipboardURLs = Set(pasteboardURLs.map(\.standardizedFileURL))
        let normalizedSelection = Set(selectedURLs.map(\.standardizedFileURL))
        return clipboardURLs.count == pasteboardURLs.count
            && clipboardURLs == normalizedSelection
            ? .matchesSelection
            : .doesNotMatchSelection
    }

    private static func authorizationStatusSynchronously(askUserIfNeeded: Bool) -> AuthorizationStatus {
        let bundleIdentifier = Data(finderBundleIdentifier.utf8)
        var target = AEAddressDesc()
        let createStatus = bundleIdentifier.withUnsafeBytes { bytes in
            AECreateDesc(typeApplicationBundleID, bytes.baseAddress, bundleIdentifier.count, &target)
        }
        guard createStatus == noErr else { return .unavailable }
        defer { AEDisposeDesc(&target) }

        let status = AEDeterminePermissionToAutomateTarget(
            &target,
            kAECoreSuite,
            kAEGetData,
            askUserIfNeeded
        )
        if status == 0 { return .allowed }
        if status == -1743 { return .denied }
        if status == -1744 { return .notRequested }
        return .unavailable
    }

}

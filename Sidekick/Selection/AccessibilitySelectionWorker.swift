import AppKit
@preconcurrency import ApplicationServices

nonisolated final class AccessibilityElementReference: @unchecked Sendable {
    // This immutable handle is only dereferenced by AccessibilitySelectionWorker on its serial queue.
    fileprivate let element: AXUIElement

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

nonisolated struct AccessibilitySelectionSnapshot: Sendable {
    let id: UUID
    let text: String
    let selectedRange: AccessibilityTextRange?
    let applicationBundleIdentifier: String
    let selectedRangeBounds: CGRect?
    let selectedTextBounds: CGRect?
    let focusedElementBounds: CGRect?
    let focusedElement: AccessibilityElementReference
    let isEditable: Bool
}

actor AccessibilitySelectionWorker {
    typealias ReadOperation = @Sendable (pid_t, String, Set<String>) -> AccessibilitySelectionSnapshot?

    // Accessibility calls run serially off the UI actor; cancelled waiters leave without queuing an AX call.
    private let queue = DispatchQueue(label: "app.sidekick.selection-accessibility", qos: .userInitiated)
    private let readOperation: ReadOperation
    private var operationInFlight = false

    init(
        readOperation: @escaping ReadOperation = { processIdentifier, bundleIdentifier, excludedBundleIdentifiers in
            AccessibilitySelectionWorker.readSelectionSynchronously(
                processIdentifier: processIdentifier,
                bundleIdentifier: bundleIdentifier,
                excluding: excludedBundleIdentifiers
            )
        }
    ) {
        self.readOperation = readOperation
    }

    func readSelection(
        processIdentifier: pid_t,
        bundleIdentifier: String,
        excluding excludedBundleIdentifiers: Set<String>
    ) async -> AccessibilitySelectionSnapshot? {
        guard await acquireOperationSlot() else { return nil }
        defer { operationInFlight = false }

        let queue = self.queue
        let readOperation = self.readOperation
        return await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: readOperation(
                    processIdentifier,
                    bundleIdentifier,
                    excludedBundleIdentifiers
                ))
            }
        }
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
                continuation.resume(returning: Self.deleteSelectedTextSynchronously(
                    in: focusedElement,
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

    private static func readSelectionSynchronously(
        processIdentifier: pid_t,
        bundleIdentifier: String,
        excluding excludedBundleIdentifiers: Set<String>
    ) -> AccessibilitySelectionSnapshot? {
        guard !bundleIdentifier.isEmpty,
              !excludedBundleIdentifiers.contains(bundleIdentifier) else {
            return nil
        }

        let applicationElement = AXUIElementCreateApplication(processIdentifier)
        var focusedValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            applicationElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedValue
        ) == .success,
        let focusedValue,
        CFGetTypeID(focusedValue) == AXUIElementGetTypeID() else {
            return nil
        }

        // The type-ID check above establishes that this is an AXUIElement reference.
        let focusedElement = unsafeDowncast(focusedValue, to: AXUIElement.self)
        var selectedTextValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            focusedElement,
            kAXSelectedTextAttribute as CFString,
            &selectedTextValue
        ) == .success,
        let selectedText = selectedTextValue as? String else {
            return nil
        }
        let selectedRange = selectedRange(in: focusedElement)

        return AccessibilitySelectionSnapshot(
            id: UUID(),
            text: selectedText,
            selectedRange: selectedRange,
            applicationBundleIdentifier: bundleIdentifier,
            selectedRangeBounds: selectedRange.flatMap {
                selectedRangeBounds(for: $0, in: focusedElement)
            },
            selectedTextBounds: selectedTextBounds(
                for: selectedText,
                selectedRange: selectedRange,
                in: focusedElement
            ),
            focusedElementBounds: focusedElementBounds(focusedElement),
            focusedElement: AccessibilityElementReference(focusedElement),
            isEditable: selectedTextIsSettable(focusedElement)
        )
    }

    private static func deleteSelectedTextSynchronously(
        in focusedElement: AccessibilityElementReference,
        expectedText: String,
        expectedRange: AccessibilityTextRange,
        authorization: AccessibilityDeleteAuthorization
    ) -> Bool {
        let element = focusedElement.element
        guard AXIsProcessTrusted(),
              let currentText = copyAttributeValue(
                kAXSelectedTextAttribute as CFString,
                from: element
              ) as? String,
              !currentText.isEmpty,
              selectedTextIsSettable(element),
              let currentRange = selectedRange(in: element),
              authorization.claim(
                expectedText: expectedText,
                currentText: currentText,
                expectedRange: expectedRange,
                currentRange: currentRange
              ),
              authorization.commit() else {
            return false
        }
        return AXUIElementSetAttributeValue(
            element,
            kAXSelectedTextAttribute as CFString,
            "" as CFString
        ) == .success
    }

    private static func selectedTextIsSettable(_ element: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(
            element,
            kAXSelectedTextAttribute as CFString,
            &settable
        ) == .success && settable.boolValue
    }

    private static func selectedTextBounds(
        for selectedText: String,
        selectedRange: AccessibilityTextRange?,
        in element: AXUIElement
    ) -> CGRect? {
        guard let selectedRange,
              let value = copyAttributeValue(kAXValueAttribute as CFString, from: element) as? String,
              let probeRange = CrossAppTextSelectionReader.selectedTextProbeRange(
                in: value,
                for: selectedText,
                selectedRange: selectedRange
              ) else {
            return nil
        }
        return rangeBounds(for: probeRange, in: element)
    }

    private static func selectedRange(in element: AXUIElement) -> AccessibilityTextRange? {
        guard let rawRange = copyAttributeValue(
            kAXSelectedTextRangeAttribute as CFString,
            from: element
        ),
        CFGetTypeID(rawRange) == AXValueGetTypeID() else {
            return nil
        }

        // The type-ID check establishes that this AX value can be safely downcast.
        let rangeValue = unsafeDowncast(rawRange, to: AXValue.self)
        var selectedRange = CFRange(location: 0, length: 0)
        guard AXValueGetValue(rangeValue, .cfRange, &selectedRange),
              selectedRange.location >= 0,
              selectedRange.length > 0 else {
            return nil
        }
        return AccessibilityTextRange(
            location: selectedRange.location,
            length: selectedRange.length
        )
    }

    private static func selectedRangeBounds(
        for range: AccessibilityTextRange,
        in element: AXUIElement
    ) -> CGRect? {
        rangeBounds(for: range.cfRange, in: element)
    }

    private static func rangeBounds(for range: CFRange, in element: AXUIElement) -> CGRect? {
        var range = range
        guard let rangeValue = AXValueCreate(.cfRange, &range) else { return nil }
        var rawBounds: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            rangeValue,
            &rawBounds
        ) == .success,
        let rawBounds,
        CFGetTypeID(rawBounds) == AXValueGetTypeID() else {
            return nil
        }

        // The type-ID check establishes that this AX value can be safely downcast.
        let boundsValue = unsafeDowncast(rawBounds, to: AXValue.self)
        var bounds = CGRect.zero
        guard AXValueGetValue(boundsValue, .cgRect, &bounds),
              isUsableScreenRect(bounds) else {
            return nil
        }
        return bounds
    }

    private static func focusedElementBounds(_ element: AXUIElement) -> CGRect? {
        guard let rawPosition = copyAttributeValue(kAXPositionAttribute as CFString, from: element),
              let rawSize = copyAttributeValue(kAXSizeAttribute as CFString, from: element),
              CFGetTypeID(rawPosition) == AXValueGetTypeID(),
              CFGetTypeID(rawSize) == AXValueGetTypeID() else {
            return nil
        }

        // The type-ID checks establish that these AX values can be safely downcast.
        let positionValue = unsafeDowncast(rawPosition, to: AXValue.self)
        let sizeValue = unsafeDowncast(rawSize, to: AXValue.self)
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue, .cgPoint, &position),
              AXValueGetValue(sizeValue, .cgSize, &size) else {
            return nil
        }

        let bounds = CGRect(origin: position, size: size)
        return isUsableScreenRect(bounds) ? bounds : nil
    }

    private static func copyAttributeValue(_ attribute: CFString, from element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else {
            return nil
        }
        return value
    }

    private static func isUsableScreenRect(_ rect: CGRect) -> Bool {
        !rect.isNull
            && !rect.isInfinite
            && !rect.isEmpty
            && rect.minX.isFinite
            && rect.minY.isFinite
            && rect.width.isFinite
            && rect.height.isFinite
    }
}
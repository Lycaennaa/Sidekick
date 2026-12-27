import AppKit
@preconcurrency import ApplicationServices

nonisolated enum AccessibilitySelectionInspector {
    private static let manualAccessibilityAttribute = "AXManualAccessibility"
    private static let selectedTextMarkerRangeAttribute = "AXSelectedTextMarkerRange"
    private static let stringForTextMarkerRangeAttribute = "AXStringForTextMarkerRange"
    private static let boundsForTextMarkerRangeAttribute = "AXBoundsForTextMarkerRange"
    private static let editableAncestorAttribute = "AXEditableAncestor"
    private static let messagingTimeoutSeconds: Float = 0.25
    private static let editableInputRoles: Set<String> = [
        kAXTextFieldRole,
        kAXTextAreaRole,
        kAXComboBoxRole,
        "AXSearchField"
    ]
    private static let stopAncestorRoles: Set<String> = [
        kAXWindowRole,
        kAXApplicationRole
    ]

    static func readSelection(query: AccessibilitySelectionQuery) -> AccessibilitySelectionReadOutcome {
        if let bundleIdentifier = query.bundleIdentifier,
           query.excludedBundleIdentifiers.contains(bundleIdentifier) {
            return .none
        }

        let applicationElement = AXUIElementCreateApplication(query.processIdentifier)
        AXUIElementSetMessagingTimeout(applicationElement, messagingTimeoutSeconds)

        let firstPass = findSelection(in: applicationElement, query: query)
        if case .none = firstPass,
           enableManualAccessibilityIfNeeded(on: applicationElement) {
            return findSelection(in: applicationElement, query: query)
        }
        return firstPass
    }

    static func deleteSelectedText(
        in element: AXUIElement,
        expectedText: String,
        expectedRange: AccessibilityTextRange,
        authorization: AccessibilityDeleteAuthorization
    ) -> Bool {
        // The delete runs against the element the read returned, so
        // bound it with the same messaging timeout used for reads.
        // Without it the AX server can block the calling queue
        // indefinitely when the focused text view is not servicing
        // requests (e.g. an invisible test window).
        AXUIElementSetMessagingTimeout(element, messagingTimeoutSeconds)
        guard AXIsProcessTrusted(),
              let currentText = copyAttributeValue(
                kAXSelectedTextAttribute as CFString,
                from: element
              ) as? String,
              !currentText.isEmpty,
              isGenuinelyEditable(element),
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

    private static func findSelection(
        in applicationElement: AXUIElement,
        query: AccessibilitySelectionQuery
    ) -> AccessibilitySelectionReadOutcome {
        var hitElements: [AXUIElement] = []
        for point in query.quartzSamplePoints.prefix(3) {
            guard let hitElement = elementAtPosition(point, in: applicationElement) else { continue }
            if isSecureTextField(hitElement) {
                return .secureField
            }
            if hitElements.isEmpty,
               let chromeOutcome = checkChromeInteraction(
                hitElement,
                bundleIdentifier: query.bundleIdentifier
               ) {
                return chromeOutcome
            }
            hitElements.append(hitElement)
        }

        var candidates: [AXUIElement] = []
        if let focusedElement = copyElementAttribute(
            kAXFocusedUIElementAttribute as CFString,
            from: applicationElement
        ) {
            if isSecureTextField(focusedElement) {
                return .secureField
            }
            appendElementAndAncestors(focusedElement, maxDepth: 4, to: &candidates)
        }

        for hitElement in hitElements {
            appendElementAndAncestors(hitElement, maxDepth: 10, to: &candidates)
        }

        for candidate in candidates {
            if let snapshot = extractSelection(
                from: candidate,
                bundleIdentifier: query.bundleIdentifier
            ) {
                return .selection(snapshot)
            }
        }
        return .none
    }

    private static func checkChromeInteraction(
        _ element: AXUIElement,
        bundleIdentifier: String?
    ) -> AccessibilitySelectionReadOutcome? {
        let role = copyAttributeValue(kAXRoleAttribute as CFString, from: element) as? String
        let subrole = copyAttributeValue(kAXSubroleAttribute as CFString, from: element) as? String
        let ancestorRoles = immediateAncestorRoles(of: element, maxDepth: 4)
        if TextSelectionChromePolicy.isNonTextChrome(
            role: role,
            subrole: subrole,
            ancestorRoles: ancestorRoles
        ) {
            return .ignoredControl
        }
        if TextSelectionChromePolicy.isNonTextInteractiveControl(
            role: role,
            ancestorRoles: ancestorRoles
        ) {
            if let snapshot = extractSelection(from: element, bundleIdentifier: bundleIdentifier) {
                return .selection(snapshot)
            }
            return .ignoredControl
        }
        return nil
    }

    private static func immediateAncestorRoles(of startElement: AXUIElement, maxDepth: Int) -> [String] {
        var roles: [String] = []
        var current = copyElementAttribute(kAXParentAttribute as CFString, from: startElement)
        var depth = 0
        while let element = current, depth < maxDepth {
            guard let role = copyAttributeValue(kAXRoleAttribute as CFString, from: element) as? String else {
                break
            }
            if stopAncestorRoles.contains(role) {
                break
            }
            roles.append(role)
            current = copyElementAttribute(kAXParentAttribute as CFString, from: element)
            depth += 1
        }
        return roles
    }

    private static func appendElementAndAncestors(
        _ startElement: AXUIElement,
        maxDepth: Int,
        to candidates: inout [AXUIElement]
    ) {
        var current: AXUIElement? = startElement
        var depth = 0
        while let element = current, depth <= maxDepth {
            if !candidates.contains(where: { CFEqual($0, element) }) {
                candidates.append(element)
            }
            if let role = copyAttributeValue(kAXRoleAttribute as CFString, from: element) as? String,
               stopAncestorRoles.contains(role) {
                break
            }
            current = copyElementAttribute(kAXParentAttribute as CFString, from: element)
            depth += 1
        }
    }

    private static func extractSelection(
        from element: AXUIElement,
        bundleIdentifier: String?
    ) -> AccessibilitySelectionSnapshot? {
        if let selectedText = copyAttributeValue(
            kAXSelectedTextAttribute as CFString,
            from: element
        ) as? String,
           !selectedText.isEmpty {
            let range = selectedRange(in: element)
            let bounds = textMarkerSelectionBounds(in: element)
                ?? range.flatMap { rangeBounds(for: $0.cfRange, in: element) }
                ?? probeRangeBounds(for: selectedText, selectedRange: range, in: element)
            return AccessibilitySelectionSnapshot(
                id: UUID(),
                text: selectedText,
                selectedRange: range,
                applicationBundleIdentifier: bundleIdentifier,
                selectedTextBounds: bounds,
                focusedElement: AccessibilityElementReference(element),
                isEditable: isGenuinelyEditable(element)
            )
        }

        return extractTextMarkerSelection(from: element, bundleIdentifier: bundleIdentifier)
    }

    private static func extractTextMarkerSelection(
        from element: AXUIElement,
        bundleIdentifier: String?
    ) -> AccessibilitySelectionSnapshot? {
        guard let markerRange = copyAttributeValue(selectedTextMarkerRangeAttribute as CFString, from: element),
              let selectedText = copyParameterizedAttributeValue(
                stringForTextMarkerRangeAttribute as CFString,
                parameter: markerRange,
                from: element
              ) as? String,
              !selectedText.isEmpty else {
            return nil
        }

        let bounds = boundsForTextMarkerRange(markerRange, in: element)
        let range = selectedRange(in: element)
        return AccessibilitySelectionSnapshot(
            id: UUID(),
            text: selectedText,
            selectedRange: range,
            applicationBundleIdentifier: bundleIdentifier,
            selectedTextBounds: bounds,
            focusedElement: AccessibilityElementReference(element),
            isEditable: isGenuinelyEditable(element)
        )
    }

}

nonisolated extension AccessibilitySelectionInspector {
    private static func enableManualAccessibilityIfNeeded(on applicationElement: AXUIElement) -> Bool {
        if let existing = copyAttributeValue(
            manualAccessibilityAttribute as CFString,
            from: applicationElement
        ) as? Bool,
           existing {
            return false
        }
        return AXUIElementSetAttributeValue(
            applicationElement,
            manualAccessibilityAttribute as CFString,
            kCFBooleanTrue
        ) == .success
    }

    private static func isSecureTextField(_ element: AXUIElement) -> Bool {
        guard let subrole = copyAttributeValue(kAXSubroleAttribute as CFString, from: element) as? String else {
            return false
        }
        return subrole == kAXSecureTextFieldSubrole
    }

    private static func isGenuinelyEditable(_ element: AXUIElement) -> Bool {
        guard isAttributeSettable(kAXSelectedTextAttribute as CFString, on: element) else {
            return false
        }
        if let enabled = copyAttributeValue(kAXEnabledAttribute as CFString, from: element) as? Bool,
           !enabled {
            return false
        }
        if let role = copyAttributeValue(kAXRoleAttribute as CFString, from: element) as? String,
           editableInputRoles.contains(role) {
            return isAttributeSettable(kAXValueAttribute as CFString, on: element)
                || hasEditableAncestor(element)
        }
        return hasEditableAncestor(element)
    }

    private static func hasEditableAncestor(_ element: AXUIElement) -> Bool {
        copyAttributeValue(editableAncestorAttribute as CFString, from: element) != nil
    }

    private static func isAttributeSettable(_ attribute: CFString, on element: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, attribute, &settable) == .success && settable.boolValue
    }

    private static func textMarkerSelectionBounds(in element: AXUIElement) -> CGRect? {
        guard let markerRange = copyAttributeValue(selectedTextMarkerRangeAttribute as CFString, from: element) else {
            return nil
        }
        return boundsForTextMarkerRange(markerRange, in: element)
    }

    private static func boundsForTextMarkerRange(
        _ markerRange: CFTypeRef,
        in element: AXUIElement
    ) -> CGRect? {
        guard let rawBounds = copyParameterizedAttributeValue(
            boundsForTextMarkerRangeAttribute as CFString,
            parameter: markerRange,
            from: element
        ) else {
            return nil
        }
        return cgRect(from: rawBounds)
    }

    private static func probeRangeBounds(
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
        guard let rawRange = copyAttributeValue(kAXSelectedTextRangeAttribute as CFString, from: element),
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
        return AccessibilityTextRange(location: selectedRange.location, length: selectedRange.length)
    }

    private static func rangeBounds(for range: CFRange, in element: AXUIElement) -> CGRect? {
        var range = range
        guard let rangeValue = AXValueCreate(.cfRange, &range),
              let rawBounds = copyParameterizedAttributeValue(
                kAXBoundsForRangeParameterizedAttribute as CFString,
                parameter: rangeValue,
                from: element
              ) else {
            return nil
        }
        return cgRect(from: rawBounds)
    }

    private static func cgRect(from rawValue: CFTypeRef) -> CGRect? {
        guard CFGetTypeID(rawValue) == AXValueGetTypeID() else { return nil }
        // The type-ID check establishes that this AX value can be safely downcast.
        let boundsValue = unsafeDowncast(rawValue, to: AXValue.self)
        var bounds = CGRect.zero
        guard AXValueGetValue(boundsValue, .cgRect, &bounds),
              TextSelectionPlacementResolver.isUsableRect(bounds) else {
            return nil
        }
        return bounds
    }

    private static func elementAtPosition(
        _ point: CGPoint,
        in applicationElement: AXUIElement
    ) -> AXUIElement? {
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(
            applicationElement,
            Float(point.x),
            Float(point.y),
            &element
        ) == .success else {
            return nil
        }
        return element
    }

    private static func copyElementAttribute(_ attribute: CFString, from element: AXUIElement) -> AXUIElement? {
        guard let rawValue = copyAttributeValue(attribute, from: element),
              CFGetTypeID(rawValue) == AXUIElementGetTypeID() else {
            return nil
        }
        // The type-ID check establishes that this value is an AXUIElement reference.
        return unsafeDowncast(rawValue, to: AXUIElement.self)
    }

    private static func copyAttributeValue(_ attribute: CFString, from element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else {
            return nil
        }
        return value
    }

    private static func copyParameterizedAttributeValue(
        _ attribute: CFString,
        parameter: CFTypeRef,
        from element: AXUIElement
    ) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            attribute,
            parameter,
            &value
        ) == .success else {
            return nil
        }
        return value
    }
}

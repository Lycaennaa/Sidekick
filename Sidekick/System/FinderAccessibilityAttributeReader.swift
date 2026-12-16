import ApplicationServices
import CoreFoundation

nonisolated enum FinderAccessibilityAttributeReader {
    static func copyElement(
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
        // The type-ID check validates this opaque Core Foundation reference.
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    static func copyElements(
        from element: AXUIElement,
        attribute: CFString,
        maximumCount: Int,
        budget: inout FinderAccessibilityMessageBudget
    ) -> [AXUIElement]? {
        guard maximumCount > 0,
              budget.beginRequest(on: element) else {
            return nil
        }
        var valueCount: CFIndex = 0
        guard AXUIElementGetAttributeValueCount(
            element,
            attribute,
            &valueCount
        ) == .success,
              valueCount >= 0 else {
            return nil
        }
        let count = min(valueCount, CFIndex(maximumCount))
        guard count > 0 else { return [] }
        guard budget.beginRequest(on: element) else { return nil }
        var values: CFArray?
        guard AXUIElementCopyAttributeValues(
            element,
            attribute,
            0,
            count,
            &values
        ) == .success,
              let values,
              let elements = values as? [AXUIElement],
              elements.count == count else {
            return nil
        }
        return elements
    }

    static func copyString(
        from element: AXUIElement,
        attribute: CFString,
        budget: inout FinderAccessibilityMessageBudget
    ) -> String? {
        guard budget.beginRequest(on: element) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else {
            return nil
        }
        return value as? String
    }

    static func copyFileURL(
        from element: AXUIElement,
        budget: inout FinderAccessibilityMessageBudget
    ) -> URL? {
        guard budget.beginRequest(on: element) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            kAXURLAttribute as CFString,
            &value
        ) == .success,
              let value,
              CFGetTypeID(value) == CFURLGetTypeID(),
              let url = value as? URL,
              url.isFileURL else {
            return nil
        }
        return url.standardizedFileURL
    }
}

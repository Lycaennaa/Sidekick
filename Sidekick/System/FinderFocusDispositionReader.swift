import ApplicationServices
import Foundation

@MainActor
enum FinderFocusDispositionReader {
    private static let textEntryRoles: Set<String> = [
        kAXTextFieldRole as String,
        kAXTextAreaRole as String,
        kAXComboBoxRole as String,
        "AXSearchField",
        "AXTextEntryArea"
    ]

    static func read(
        for processIdentifier: pid_t?,
        budget: inout FinderAccessibilityMessageBudget
    ) -> FinderCutPasteShortcutPolicy.FocusDisposition {
        guard let processIdentifier else { return .unknown }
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
            return .unknown
        }
        let focusedElement = unsafeDowncast(focusedValue, to: AXUIElement.self)

        var roleValue: CFTypeRef?
        guard budget.beginRequest(on: focusedElement),
              AXUIElementCopyAttributeValue(
                focusedElement,
                kAXRoleAttribute as CFString,
                &roleValue
              ) == .success,
              let role = roleValue as? String else {
            return .unknown
        }
        if textEntryRoles.contains(role) { return .textEntry }

        guard budget.beginRequest(on: focusedElement) else { return .unknown }
        var selectedTextRange: CFTypeRef?
        let selectedTextRangeStatus = AXUIElementCopyAttributeValue(
            focusedElement,
            kAXSelectedTextRangeAttribute as CFString,
            &selectedTextRange
        )
        if selectedTextRangeStatus == .success { return .textEntry }
        if selectedTextRangeStatus == .attributeUnsupported || selectedTextRangeStatus == .noValue {
            return .other
        }
        return .unknown
    }
}

@MainActor
enum FinderCutPasteDestinationContextReader {
    static func read(
        for processIdentifier: pid_t?,
        budget: inout FinderAccessibilityMessageBudget
    ) -> FinderCutPasteDestinationContext? {
        guard let processIdentifier, AXIsProcessTrusted() else { return nil }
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
            return nil
        }
        let focusedElement = unsafeDowncast(focusedValue, to: AXUIElement.self)

        var windowValue: CFTypeRef?
        guard budget.beginRequest(on: focusedElement),
              AXUIElementCopyAttributeValue(
                focusedElement,
                kAXWindowAttribute as CFString,
                &windowValue
              ) == .success,
              let windowValue,
              CFGetTypeID(windowValue) == AXUIElementGetTypeID() else {
            return nil
        }
        let window = unsafeDowncast(windowValue, to: AXUIElement.self)

        guard budget.beginRequest(on: window) else { return nil }
        var documentValue: CFTypeRef?
        let documentStatus = AXUIElementCopyAttributeValue(
            window,
            kAXDocumentAttribute as CFString,
            &documentValue
        )
        let documentURL: URL?
        if documentStatus == .success, let documentValue {
            documentURL = fileURL(from: documentValue)
        } else {
            documentURL = nil
        }
        let locationURL = documentURL ?? desktopURL(for: window, budget: &budget)
        guard let locationURL else { return nil }

        guard budget.beginRequest(on: focusedElement) else { return nil }
        var focusedItemValue: CFTypeRef?
        let focusedItemStatus = AXUIElementCopyAttributeValue(
            focusedElement,
            kAXURLAttribute as CFString,
            &focusedItemValue
        )
        let focusedItemURL: URL?
        if focusedItemStatus == .success, let focusedItemValue {
            guard let url = fileURL(from: focusedItemValue) else { return nil }
            focusedItemURL = url
        } else if focusedItemStatus == .attributeUnsupported || focusedItemStatus == .noValue {
            focusedItemURL = nil
        } else {
            return nil
        }

        return FinderCutPasteDestinationContext(
            windowURL: locationURL,
            focusedItemURL: focusedItemURL
        )
    }

    private static func desktopURL(
        for window: AXUIElement,
        budget: inout FinderAccessibilityMessageBudget
    ) -> URL? {
        guard budget.beginRequest(on: window) else { return nil }
        var titleValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            window,
            kAXTitleAttribute as CFString,
            &titleValue
        ) == .success,
        let title = titleValue as? String,
        let desktopURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first else {
            return nil
        }
        let localizedDesktopTitle = FileManager.default.displayName(atPath: desktopURL.path)
        guard title == localizedDesktopTitle || title == "Desktop" else { return nil }
        return desktopURL.standardizedFileURL
    }

    private static func fileURL(from value: CFTypeRef) -> URL? {
        if CFGetTypeID(value) == CFURLGetTypeID(), let url = value as? URL, url.isFileURL {
            return url.standardizedFileURL
        }
        guard let string = value as? String else { return nil }
        if let url = URL(string: string), url.isFileURL { return url.standardizedFileURL }
        guard string.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: string).standardizedFileURL
    }
}

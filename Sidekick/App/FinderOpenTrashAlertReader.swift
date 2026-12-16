import AppKit
import ApplicationServices
import Foundation

@MainActor
enum FinderOpenTrashAlertReader {
    private struct DialogInformation {
        let text: String
        let okButton: AXUIElement
    }

    static func hasFocusedDialog(in processIdentifier: pid_t) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        var budget = FinderAccessibilityMessageBudget(maximumRequests: 3)
        let application = AXUIElementCreateApplication(processIdentifier)
        guard let focusedWindow = copyElement(
            from: application,
            attribute: kAXFocusedWindowAttribute as CFString,
            budget: &budget
        ) else {
            return false
        }
        return FinderOpenTrashAlertMatcher.isDialog(
            role: copyString(
                from: focusedWindow,
                attribute: kAXRoleAttribute as CFString,
                budget: &budget
            ),
            subrole: copyString(
                from: focusedWindow,
                attribute: kAXSubroleAttribute as CFString,
                budget: &budget
            )
        )
    }

    static func dismissOpenAppTrashAlert(
        in processIdentifier: pid_t,
        selectedApplicationURL: URL?
    ) -> URL? {
        guard AXIsProcessTrusted() else {
            return nil
        }
        for _ in 1...3 {
            var budget = FinderAccessibilityMessageBudget()
            let finder = AXUIElementCreateApplication(processIdentifier)
            guard let dialogRoot = dialogRoot(in: finder, budget: &budget) else {
                return nil
            }
            guard let dialog = dialogInformation(for: dialogRoot, budget: &budget) else {
                return nil
            }
            guard let target = Self.targetApplication(
                matching: dialog.text,
                selectedApplicationURL: selectedApplicationURL
            ) else {
                return nil
            }
            let pressResult = AXUIElementPerformAction(
                dialog.okButton,
                kAXPressAction as CFString
            )
            guard pressResult == .success else {
                continue
            }
            return target.url
        }
        return nil
    }
    private static func targetApplication(
        matching dialogText: String,
        selectedApplicationURL: URL?
    ) -> (url: URL, application: NSRunningApplication)? {
        if let selectedApplicationURL {
            guard selectedApplicationURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame,
                  FinderRunningApplicationLookup.isApplicationBundle(selectedApplicationURL),
                  let application = FinderRunningApplicationLookup
                    .applications(at: selectedApplicationURL).first,
                  alertMatches(
                    dialogText: dialogText,
                    applicationURL: selectedApplicationURL,
                    runningApplication: application
                  ) else {
                return nil
            }
            return (selectedApplicationURL.standardizedFileURL, application)
        }

        var matchingApplications: [String: (url: URL, application: NSRunningApplication)] = [:]
        for application in NSWorkspace.shared.runningApplications {
            guard !application.isTerminated,
                  let applicationURL = application.bundleURL,
                  FinderRunningApplicationLookup.isApplicationBundle(applicationURL),
                  alertMatches(
                    dialogText: dialogText,
                    applicationURL: applicationURL,
                    runningApplication: application
                  ) else {
                continue
            }
            let standardizedURL = applicationURL.standardizedFileURL
            let path = FinderRunningApplicationLookup.normalizedPath(standardizedURL)
            matchingApplications[path] = (standardizedURL, application)
        }

        guard matchingApplications.count == 1,
              let match = matchingApplications.values.first else {
            return nil
        }
        return match
    }

    private static func alertMatches(
        dialogText: String,
        applicationURL: URL,
        runningApplication: NSRunningApplication
    ) -> Bool {
        let names = [
            runningApplication.localizedName,
            applicationURL.deletingPathExtension().lastPathComponent,
            applicationURL.lastPathComponent
        ].compactMap { $0 }
        return FinderOpenTrashAlertMatcher.matches(
            dialogText: dialogText,
            applicationNames: names
        )
    }

    private static func dialogRoot(
        in application: AXUIElement,
        budget: inout FinderAccessibilityMessageBudget
    ) -> AXUIElement? {
        if let focusedElement = copyElement(
            from: application,
            attribute: kAXFocusedUIElementAttribute as CFString,
            budget: &budget
        ) {
            var currentElement: AXUIElement? = focusedElement
            for _ in 0..<8 {
                guard let element = currentElement else { break }
                if isDialog(element, budget: &budget) {
                    return element
                }
                currentElement = copyElement(
                    from: element,
                    attribute: kAXParentAttribute as CFString,
                    budget: &budget
                )
            }
        }

        var fallbackWindow: AXUIElement?
        if let focusedWindow = copyElement(
            from: application,
            attribute: kAXFocusedWindowAttribute as CFString,
            budget: &budget
        ) {
            if isDialog(focusedWindow, budget: &budget) {
                return focusedWindow
            }
            fallbackWindow = focusedWindow
            if let children = copyElements(
                from: focusedWindow,
                attribute: kAXChildrenAttribute as CFString,
                maximumCount: 24,
                budget: &budget
            ) {
                for child in children where isDialog(child, budget: &budget) {
                    return child
                }
            }
        }

        guard let windows = copyElements(
            from: application,
            attribute: kAXWindowsAttribute as CFString,
            maximumCount: 8,
            budget: &budget
        ) else {
            return fallbackWindow
        }
        for window in windows {
            if isDialog(window, budget: &budget) {
                return window
            }
            if fallbackWindow == nil {
                fallbackWindow = window
            }
            guard let children = copyElements(
                from: window,
                attribute: kAXChildrenAttribute as CFString,
                maximumCount: 24,
                budget: &budget
            ) else {
                continue
            }
            for child in children where isDialog(child, budget: &budget) {
                return child
            }
        }
        return fallbackWindow
    }

    private static func isDialog(
        _ element: AXUIElement,
        budget: inout FinderAccessibilityMessageBudget
    ) -> Bool {
        let role = copyString(
            from: element,
            attribute: kAXRoleAttribute as CFString,
            budget: &budget
        )
        let subrole = copyString(
            from: element,
            attribute: kAXSubroleAttribute as CFString,
            budget: &budget
        )
        return FinderOpenTrashAlertMatcher.isDialog(role: role, subrole: subrole)
    }

    private static func dialogInformation(
        for root: AXUIElement,
        budget: inout FinderAccessibilityMessageBudget
    ) -> DialogInformation? {
        var pendingElements = [root]
        var index = 0
        var textValues: [String] = []
        var okButton: AXUIElement?
        let maximumInspectedElements = 24

        while index < pendingElements.count, index < maximumInspectedElements {
            let element = pendingElements[index]
            let isRoot = index == 0
            index += 1
            guard let role = copyString(
                from: element,
                attribute: kAXRoleAttribute as CFString,
                budget: &budget
            ) else {
                continue
            }

            if let title = copyString(
                from: element,
                attribute: kAXTitleAttribute as CFString,
                budget: &budget
            ) {
                if role == (kAXButtonRole as String),
                   title.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare("OK") == .orderedSame {
                    okButton = element
                } else if isRoot {
                    textValues.append(title)
                }
            }
            if role == (kAXStaticTextRole as String) {
                let value = copyString(
                    from: element,
                    attribute: kAXValueAttribute as CFString,
                    budget: &budget
                ) ?? copyString(
                    from: element,
                    attribute: kAXDescriptionAttribute as CFString,
                    budget: &budget
                )
                if let value { textValues.append(value) }
            }

            guard let children = copyElements(
                from: element,
                attribute: kAXChildrenAttribute as CFString,
                maximumCount: maximumInspectedElements,
                budget: &budget
            ) else {
                continue
            }
            for child in children
                where pendingElements.count < maximumInspectedElements {
                pendingElements.append(child)
            }
        }

        guard let okButton else { return nil }
        return DialogInformation(
            text: textValues.joined(separator: " "),
            okButton: okButton
        )
    }

    private static func copyString(
        from element: AXUIElement,
        attribute: CFString,
        budget: inout FinderAccessibilityMessageBudget
    ) -> String? {
        guard budget.beginRequest(on: element) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            attribute,
            &value
        ) == .success else {
            return nil
        }
        return value as? String
    }

    private static func copyElement(
        from element: AXUIElement,
        attribute: CFString,
        budget: inout FinderAccessibilityMessageBudget
    ) -> AXUIElement? {
        guard budget.beginRequest(on: element) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            attribute,
            &value
        ) == .success else {
            return nil
        }
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        // The type-ID check validates this opaque Core Foundation reference.
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private static func copyElements(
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
}
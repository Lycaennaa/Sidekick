import ApplicationServices
import Foundation

@MainActor
enum FinderAccessibilityDialogReader {
    struct Information {
        let text: String
        let applicationURLs: [URL]
        let okButton: AXUIElement?
        let doneButton: AXUIElement?
    }

    static func hasFocusedDialog(in processIdentifier: pid_t) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        var budget = FinderAccessibilityMessageBudget(maximumRequests: 3)
        let application = AXUIElementCreateApplication(processIdentifier)
        guard let focusedWindow = FinderAccessibilityAttributeReader.copyElement(
            from: application,
            attribute: kAXFocusedWindowAttribute as CFString,
            budget: &budget
        ) else {
            return false
        }
        return FinderOpenTrashAlertMatcher.isDialog(
            role: FinderAccessibilityAttributeReader.copyString(
                from: focusedWindow,
                attribute: kAXRoleAttribute as CFString,
                budget: &budget
            ),
            subrole: FinderAccessibilityAttributeReader.copyString(
                from: focusedWindow,
                attribute: kAXSubroleAttribute as CFString,
                budget: &budget
            )
        )
    }

    static func dialog(
        in processIdentifier: pid_t,
        budget: inout FinderAccessibilityMessageBudget
    ) -> Information? {
        let application = AXUIElementCreateApplication(processIdentifier)
        guard let root = dialogRoot(in: application, budget: &budget) else { return nil }
        return information(for: root, budget: &budget)
    }

    private static func dialogRoot(
        in application: AXUIElement,
        budget: inout FinderAccessibilityMessageBudget
    ) -> AXUIElement? {
        if let focusedWindow = FinderAccessibilityAttributeReader.copyElement(
            from: application,
            attribute: kAXFocusedWindowAttribute as CFString,
            budget: &budget
        ) {
            return focusedWindow
        }

        if let focusedElement = FinderAccessibilityAttributeReader.copyElement(
            from: application,
            attribute: kAXFocusedUIElementAttribute as CFString,
            budget: &budget
        ) {
            var currentElement: AXUIElement? = focusedElement
            for _ in 0..<6 {
                guard let element = currentElement else { break }
                if isDialog(element, budget: &budget) {
                    return element
                }
                currentElement = FinderAccessibilityAttributeReader.copyElement(
                    from: element,
                    attribute: kAXParentAttribute as CFString,
                    budget: &budget
                )
            }
            return currentElement ?? focusedElement
        }

        return FinderAccessibilityAttributeReader.copyElements(
            from: application,
            attribute: kAXWindowsAttribute as CFString,
            maximumCount: 4,
            budget: &budget
        )?.first
    }

    private static func isDialog(
        _ element: AXUIElement,
        budget: inout FinderAccessibilityMessageBudget
    ) -> Bool {
        let role = FinderAccessibilityAttributeReader.copyString(
            from: element,
            attribute: kAXRoleAttribute as CFString,
            budget: &budget
        )
        let subrole = FinderAccessibilityAttributeReader.copyString(
            from: element,
            attribute: kAXSubroleAttribute as CFString,
            budget: &budget
        )
        return FinderOpenTrashAlertMatcher.isDialog(role: role, subrole: subrole)
    }

    private static func information(
        for root: AXUIElement,
        budget: inout FinderAccessibilityMessageBudget
    ) -> Information? {
        var pendingElements = [root]
        var index = 0
        var textValues: [String] = []
        var applicationURLs: [URL] = []
        var inspectedURLAttributeCount = 0
        var okButton: AXUIElement?
        var doneButton: AXUIElement?
        let maximumInspectedElements = 24
        let maximumURLAttributeChecks = 8

        while index < pendingElements.count, index < maximumInspectedElements {
            let element = pendingElements[index]
            let isRoot = index == 0
            index += 1
            guard let role = FinderAccessibilityAttributeReader.copyString(
                from: element,
                attribute: kAXRoleAttribute as CFString,
                budget: &budget
            ) else {
                continue
            }

            if inspectedURLAttributeCount < maximumURLAttributeChecks {
                inspectedURLAttributeCount += 1
                if let applicationURL = FinderAccessibilityAttributeReader.copyFileURL(
                    from: element,
                    budget: &budget
                ) {
                    applicationURLs.append(applicationURL)
                }
            }

            let title = FinderAccessibilityAttributeReader.copyString(
                from: element,
                attribute: kAXTitleAttribute as CFString,
                budget: &budget
            )
            if role == (kAXButtonRole as String) {
                let buttonTitle = title
                    ?? FinderAccessibilityAttributeReader.copyString(
                        from: element,
                        attribute: kAXDescriptionAttribute as CFString,
                        budget: &budget
                    )
                    ?? FinderAccessibilityAttributeReader.copyString(
                        from: element,
                        attribute: kAXValueAttribute as CFString,
                        budget: &budget
                    )
                if let buttonTitle {
                    textValues.append(buttonTitle)
                    switch buttonTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                    case "ok":
                        okButton = element
                    case "done":
                        doneButton = element
                    default:
                        break
                    }
                }
            } else {
                if let title { textValues.append(title) }
                if isRoot || role == (kAXStaticTextRole as String)
                    || role == (kAXTextFieldRole as String) {
                    let value = FinderAccessibilityAttributeReader.copyString(
                        from: element,
                        attribute: kAXValueAttribute as CFString,
                        budget: &budget
                    ) ?? FinderAccessibilityAttributeReader.copyString(
                        from: element,
                        attribute: kAXDescriptionAttribute as CFString,
                        budget: &budget
                    )
                    if let value, value != title { textValues.append(value) }
                }
            }

            guard let children = FinderAccessibilityAttributeReader.copyElements(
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

        guard okButton != nil || doneButton != nil else { return nil }
        return Information(
            text: textValues.joined(separator: " "),
            applicationURLs: applicationURLs,
            okButton: okButton,
            doneButton: doneButton
        )
    }
}

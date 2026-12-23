import AppKit
import XCTest

@MainActor
final class ClipboardExcludedApplicationsViewTests: XCTestCase {
    func testExclusionListIsCollapsedByDefault() throws {
        let suiteName = "ClipboardExcludedApplicationsViewTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let view = ClipboardExcludedApplicationsView(settings: AppSettings(defaults: defaults))
        let rowsStack = try XCTUnwrap(findExclusionRowsStack(in: view))
        XCTAssertTrue(rowsStack.isHidden, "exclusion rows should be hidden until expanded")
        XCTAssertNotNil(findTextField(
            "Hide the toast when the app that caused the copy is one of these.",
            in: view
        ))
    }

    private func findExclusionRowsStack(in view: NSView) -> NSStackView? {
        // The rows stack is the last arranged subview of the root stack,
        // alongside the header that holds the disclosure button.
        if let stack = view as? NSStackView,
           stack.arrangedSubviews.count == 2,
           let header = stack.arrangedSubviews.first as? NSStackView,
           header.arrangedSubviews.first is NSButton,
           let rows = stack.arrangedSubviews.last as? NSStackView {
            return rows
        }
        for subview in view.subviews {
            if let found = findExclusionRowsStack(in: subview) { return found }
        }
        return nil
    }

    private func findStack(withAccessibilityLabel label: String, in view: NSView) -> NSStackView? {
        if let button = view as? NSButton, button.accessibilityLabel() == label,
           let stack = view.superview as? NSStackView {
            return stack
        }
        for subview in view.subviews {
            if let found = findStack(withAccessibilityLabel: label, in: subview) { return found }
        }
        return nil
    }

    private func findTextField(_ value: String, in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.stringValue == value { return field }
        for subview in view.subviews {
            if let field = findTextField(value, in: subview) { return field }
        }
        return nil
    }
}

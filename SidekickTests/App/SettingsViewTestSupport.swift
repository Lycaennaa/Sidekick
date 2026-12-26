import AppKit

/// Shared view-tree searches for settings-page tests. `find` is the
/// single recursive walk; the typed helpers below are thin predicates
@MainActor
enum SettingsViewTestSupport {
    static func find<View: NSView>(in root: NSView, predicate matches: (View) -> Bool) -> View? {
        if let view = root as? View, matches(view) { return view }
        return root.subviews.compactMap { find(in: $0, predicate: matches) }.first
    }

    static func findButton(_ title: String, in root: NSView) -> NSButton? {
        find(in: root) { $0.title == title }
    }

    static func findTextField(_ value: String, in root: NSView) -> NSTextField? {
        find(in: root) { $0.stringValue == value }
    }

    static func findTextField(in root: NSView, placeholder: String) -> NSTextField? {
        find(in: root) { $0.placeholderString == placeholder }
    }

    static func findSwitch(_ identifier: String, in root: NSView) -> NSSwitch? {
        find(in: root) { $0.identifier?.rawValue == identifier }
    }

    static func findSwitch(withAccessibilityLabel label: String, in root: NSView) -> NSSwitch? {
        find(in: root) { $0.accessibilityLabel() == label }
    }

    static func findPopup(withTitles titles: [String], in root: NSView) -> NSPopUpButton? {
        find(in: root) { $0.itemTitles == titles }
    }

    static func find<View: NSView>(_ type: View.Type, in root: NSView) -> View? {
        find(in: root, predicate: { _ in true })
    }

    static func find<View: NSView>(
        _ type: View.Type,
        identifier: NSUserInterfaceItemIdentifier,
        in root: NSView
    ) -> View? {
        find(in: root) { $0.identifier == identifier }
    }

    static func find<View: NSView>(
        _ type: View.Type,
        identifier: String,
        in root: NSView
    ) -> View? {
        find(in: root) { $0.identifier?.rawValue == identifier }
    }

    static func findComboBox(withIdentifier identifier: String, in root: NSView) -> NSComboBox? {
        find(in: root) { $0.identifier?.rawValue == identifier }
    }
}

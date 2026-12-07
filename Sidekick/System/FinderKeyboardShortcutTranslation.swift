import AppKit
import CoreGraphics
import Foundation

nonisolated enum FinderKeyboardShortcutTranslation {
    static func shortcutKey(for event: CGEvent) -> FinderCutPasteShortcutPolicy.ShortcutKey {
        switch NSEvent(cgEvent: event)?.characters(byApplyingModifiers: [])?.lowercased() {
        case "c": .copy
        case "x": .cut
        case "v": .paste
        default: .other
        }
    }

    static func keyCode(for character: String) -> Int64? {
        for rawKeyCode in 0...127 {
            guard let event = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: character,
                charactersIgnoringModifiers: character,
                isARepeat: false,
                keyCode: UInt16(rawKeyCode)
            ),
            event.characters(byApplyingModifiers: [])?.lowercased() == character else {
                continue
            }
            return Int64(rawKeyCode)
        }
        return nil
    }
}

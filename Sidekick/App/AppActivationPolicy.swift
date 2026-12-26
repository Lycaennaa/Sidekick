import AppKit

/// Shared activation-policy restore for transient modal flows that
/// temporarily switch to `.regular` and should return to `.accessory`
/// only when no window is visible.
@MainActor
enum AppActivationPolicy {
    static func restoreAccessoryPolicyIfPossible() {
        if !NSApp.windows.contains(where: \.isVisible) {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}

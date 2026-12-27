import AppKit
import Foundation

/// Whether the process is running under XCTest.
///
/// The test schemes set `SIDEKICK_TEST_MODE=1` in the test host's
/// environment (see `project.yml`), exactly like
/// `SIDEKICK_DISABLE_KEYCHAIN_UI`. The host runs the real app, so this
/// gate keeps `AppDelegate` from starting every feature — pasteboard
/// polling, selection popups, global hotkeys, and toasts — and keeps
/// test-presented panels ordered without painting them on the user's
/// screen. Read at the point of use, not cached: an injected value is
/// stable for the process, and a fresh read keeps the gate honest if a
/// test ever flips it.
enum SidekickTestMode {
    static var isActive: Bool {
        ProcessInfo.processInfo.environment["SIDEKICK_TEST_MODE"] == "1"
    }
}

extension NSWindow {
    /// Orders the window front for tests without painting it.
    ///
    /// In test mode the window is ordered with `alphaValue == 0`, so it
    /// stays in `NSApp.windows`, becomes key when requested, and still
    /// receives `sendEvent` delivery — tests can find and drive it —
    /// but nothing is drawn on the user's screen. Production ordering
    /// is unchanged. Callers that hide the window afterwards reset
    /// `alphaValue` to 1 on the same path they already use.
    ///
    /// `NSApp.activate` is deliberately left to the caller: it is a
    /// separate, one-time decision per presentation site, and some
    /// windows (the screenshot overlays) need it to become key at all.
    @MainActor
    func orderFrontInvisibleInTests(makeKey: Bool = false) {
        if SidekickTestMode.isActive {
            alphaValue = 0
        } else {
            alphaValue = 1
        }
        if makeKey {
            makeKeyAndOrderFront(nil)
        } else {
            orderFrontRegardless()
        }
    }
}

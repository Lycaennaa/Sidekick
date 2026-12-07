import AppKit

@MainActor
private final class MusicLaunchFixtureDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard ProcessInfo.processInfo.arguments.contains("--cancel-termination") else {
            return .terminateNow
        }
        DistributedNotificationCenter.default().post(
            name: Notification.Name("com.sidekick.tests.MusicLaunchFixture.terminationCancelled"),
            object: nil
        )
        return .terminateCancel
    }
}

@main
@MainActor
enum MusicLaunchFixture {
    static func main() {
        let application = NSApplication.shared
        let delegate = MusicLaunchFixtureDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}
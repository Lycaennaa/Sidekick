import AppKit

@MainActor
protocol AppLauncherApplicationOpening {
    func open(_ application: AppLauncherApplication) async throws
}

@MainActor
struct WorkspaceAppLauncherApplicationOpener: AppLauncherApplicationOpening {
    func open(_ application: AppLauncherApplication) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSWorkspace.shared.openApplication(
                at: application.url,
                configuration: NSWorkspace.OpenConfiguration()
            ) { _, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }
}

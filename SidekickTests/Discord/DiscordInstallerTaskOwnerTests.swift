import XCTest

private actor InstallerOperationGate {
    private var releaseContinuation: CheckedContinuation<Void, Never>?
    private var startContinuation: CheckedContinuation<Void, Never>?
    private var hasStarted = false
    private var isOpen = false

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            releaseContinuation = continuation
            hasStarted = true
            startContinuation?.resume()
            startContinuation = nil
        }
    }

    func waitUntilStarted() async {
        guard !hasStarted else { return }
        await withCheckedContinuation { startContinuation = $0 }
    }

    func open() {
        isOpen = true
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}

@MainActor
final class DiscordInstallerTaskOwnerTests: XCTestCase {
    func testTerminationWaitsForAutomaticDevRebuildToFinish() async throws {
        let owner = DiscordInstallerTaskOwner()
        let gate = InstallerOperationGate()
        let installTask = owner.start(terminationBehavior: .finish) {
            await gate.wait()
            return nil
        }
        await gate.waitUntilStarted()

        let termination = try XCTUnwrap(owner.prepareForTermination())
        XCTAssertFalse(termination.shouldCancelCoordinatorOperation)
        XCTAssertFalse(installTask.isCancelled)
        XCTAssertTrue(owner.isBusy)

        await gate.open()
        let error = await termination.task.value
        XCTAssertNil(error)
        XCTAssertFalse(owner.isBusy)
    }
    func testTerminationWaitsForTrackedUserPluginRemovalToFinish() async throws {
        let owner = DiscordInstallerTaskOwner()
        let gate = InstallerOperationGate()
        let lifecycle = DiscordInstallerUserPluginLifecycle(
            taskOwner: owner,
            isShuttingDown: { false },
            selectedTarget: { nil },
            canReinstallDevelopment: { _ in false },
            onStatus: { _ in },
            clearCompletionStatus: {},
            onError: { _ in },
            performDevelopmentInstall: { _ in nil }
        )
        let plugin = EquicordUserPlugin(name: "RemovingPlugin", isEnabled: true)
        let removalTask = Task {
            try await lifecycle.runTrackedRemoval(of: plugin) {
                await gate.wait()
            }
        }
        await gate.waitUntilStarted()

        let termination = try XCTUnwrap(owner.prepareForTermination())
        XCTAssertFalse(termination.shouldCancelCoordinatorOperation)
        XCTAssertFalse(removalTask.isCancelled)
        XCTAssertTrue(owner.isBusy)

        await gate.open()
        try await removalTask.value
        XCTAssertFalse(owner.isBusy)
    }
}
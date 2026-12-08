import Foundation
import XCTest

private actor PluginRebuildGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen = false

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
final class DiscordUserPluginDiscoveryControllerTests: XCTestCase {
    func testShutdownDuringUserPluginSyncWaitsThroughDevRebuild() async throws {
        let root = try makeTestRoot(named: "UserPluginShutdownDuringSyncTests")
        defer { try? FileManager.default.removeItem(at: root) }

        let coordinator = DiscordInstallerCoordinator(
            sourceBuilder: EquicordSourceBuilder(
                supportDirectory: root.appendingPathComponent("Support", isDirectory: true)
            )
        )
        let initialPlugin = try makePlugin(
            named: "SamplePlugin",
            contents: "export const version = \"managed\";",
            in: root.appendingPathComponent("Initial", isDirectory: true)
        )
        let managedPlugin = try await coordinator.importUserPlugin(from: initialPlugin)
        let managedPluginURL = try coordinator.userPluginFolderURL(for: managedPlugin)
        let watchedPlugin = try makePlugin(
            named: "SamplePlugin",
            contents: "export const version = \"watched\";",
            in: root.appendingPathComponent("Watched", isDirectory: true)
        )

        let taskOwner = DiscordInstallerTaskOwner()
        let syncGate = PluginRebuildGate()
        let rebuildGate = PluginRebuildGate()
        let syncStarted = expectation(description: "The sync lifecycle is tracked before plugin sync begins")
        let rebuildStarted = expectation(description: "Dev rebuild begins after the sync commits")
        let rebuildCompleted = expectation(description: "The tracked lifecycle remains open through Dev rebuild")
        let syncLifecycleCompleted = expectation(description: "The discovery controller handles the completed rebuild")
        let controller = EquicordUserPluginDiscoveryController(
            coordinator: coordinator,
            onAutomaticDevReinstall: {
                rebuildStarted.fulfill()
                let managedContents = try String(
                    contentsOf: managedPluginURL.appendingPathComponent("index.tsx"),
                    encoding: .utf8
                )
                XCTAssertEqual(managedContents, "export const version = \"watched\";")
                await rebuildGate.wait()
                XCTAssertFalse(Task.isCancelled, "Shutdown must not cancel a committed sync before its rebuild.")
                rebuildCompleted.fulfill()
                return true
            },
            runTrackedSynchronization: { operation in
                try await taskOwner.run(terminationBehavior: .finish) {
                    syncStarted.fulfill()
                    await syncGate.wait()
                    return try await operation.run()
                }
            }
        )
        controller.onStateChange = { state in
            if state.statusMessage.contains("Dev build updated.") {
                syncLifecycleCompleted.fulfill()
            }
        }

        controller.refresh(roots: [watchedPlugin.deletingLastPathComponent()], managedPlugins: [managedPlugin])
        await fulfillment(of: [syncStarted], timeout: 10)
        controller.stop()
        let termination = try XCTUnwrap(taskOwner.prepareForTermination())
        XCTAssertFalse(termination.shouldCancelCoordinatorOperation)
        XCTAssertFalse(termination.task.isCancelled)
        XCTAssertTrue(taskOwner.isBusy)

        await syncGate.open()
        await fulfillment(of: [rebuildStarted], timeout: 10)
        XCTAssertTrue(taskOwner.isBusy)
        await rebuildGate.open()

        let operationError = await termination.task.value
        XCTAssertNil(operationError)
        XCTAssertFalse(taskOwner.isBusy)
        await fulfillment(of: [rebuildCompleted, syncLifecycleCompleted], timeout: 10)
    }

    private func makeTestRoot(named name: String) throws -> URL {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let root = projectRoot.appendingPathComponent(
            "build/TestArtifacts/\(name)-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func makePlugin(named name: String, contents: String, in parent: URL) throws -> URL {
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let plugin = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
        try contents.write(
            to: plugin.appendingPathComponent("index.tsx"),
            atomically: true,
            encoding: .utf8
        )
        return plugin
    }
}

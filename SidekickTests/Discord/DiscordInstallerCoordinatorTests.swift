import Foundation
import XCTest

private actor EquicordDownloadGate {
    private var downloadContinuation: CheckedContinuation<EquicordReleaseArtifact, Error>?
    private var startContinuation: CheckedContinuation<Void, Never>?
    private var started = false

    func download() async throws -> EquicordReleaseArtifact {
        started = true
        startContinuation?.resume()
        startContinuation = nil
        return try await withCheckedThrowingContinuation { continuation in
            downloadContinuation = continuation
        }
    }

    func waitUntilStarted() async {
        guard !started else { return }
        await withCheckedContinuation { continuation in
            startContinuation = continuation
        }
    }

    func release(_ artifact: EquicordReleaseArtifact) {
        downloadContinuation?.resume(returning: artifact)
        downloadContinuation = nil
    }
}

// Immutable semaphores own cross-thread state; each test releases the worker before the gate leaves scope.
private final class PatchExecutionGate: @unchecked Sendable {
    private let started = DispatchSemaphore(value: 0)
    private let resume = DispatchSemaphore(value: 0)

    func pause() {
        started.signal()
        resume.wait()
    }

    func waitUntilStarted() async -> Bool {
        await withCheckedContinuation { continuation in
            let semaphore = started
            DispatchQueue.global().async {
                let didStart = semaphore.wait(timeout: .now() + .seconds(5))
                continuation.resume(returning: didStart == .success)
            }
        }
    }

    func release() {
        resume.signal()
    }
}

private actor DiscordOperationCounter {
    private var value = 0

    func increment() {
        value += 1
    }

    func count() -> Int { value }
}

@MainActor
final class DiscordInstallerCoordinatorTests: XCTestCase {
    func testNewerOperationOwnershipPreventsPostDownloadMutation() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let originalArchive = try EquicordAsarArchive.makeArchive(files: [
            "index.js": Data("module.exports = 'stock';".utf8)
        ])
        let target = try DiscordTestFixture.makeApplication(at: root, originalArchive: originalArchive)
        let artifact = try DiscordTestFixture.makeArtifact(in: root)
        let gate = EquicordDownloadGate()
        let coordinator = DiscordInstallerCoordinator(downloadLatest: {
            try await gate.download()
        })

        let operation = Task {
            try await coordinator.install(target: target)
        }
        await gate.waitUntilStarted()
        coordinator.cancelActiveOperation()
        await gate.release(artifact)

        do {
            _ = try await operation.value
            XCTFail("A superseded install must not modify Discord.")
        } catch is CancellationError {
        }

        XCTAssertEqual(try Data(contentsOf: target.appArchiveURL), originalArchive)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.backupURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.payloadURL.path))
    }
    func testCancellationWhilePatchRunsOffMainActorLeavesDiscordUntouched() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let originalArchive = try EquicordAsarArchive.makeArchive(files: [
            "index.js": Data("module.exports = 'stock';".utf8)
        ])
        let target = try DiscordTestFixture.makeApplication(at: root, originalArchive: originalArchive)
        let artifact = try DiscordTestFixture.makeArtifact(in: root)
        let gate = PatchExecutionGate()
        let coordinator = DiscordInstallerCoordinator(
            downloadLatest: { artifact },
            applyPatch: { target, artifact, operation in
                gate.pause()
                try operation.admitCommit()
                try DiscordAppPatcher.install(target: target, artifact: artifact, operation: operation)
            }
        )

        let operation = Task { try await coordinator.install(target: target) }
        guard await gate.waitUntilStarted() else {
            gate.release()
            XCTFail("The detached patch operation did not start.")
            return
        }
        coordinator.cancelActiveOperation()
        gate.release()

        do {
            _ = try await operation.value
            XCTFail("A cancelled patch operation must not modify Discord.")
        } catch is CancellationError {
        }

        XCTAssertEqual(try Data(contentsOf: target.appArchiveURL), originalArchive)
        XCTAssertEqual(DiscordAppPatcher.state(for: target), .ready)
        XCTAssertFalse(FileManager.default.fileExists(atPath: artifact.fileURL.path))
    }

    func testCancellationAfterCommitAdmissionLetsPatchFinish() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let originalArchive = try EquicordAsarArchive.makeArchive(files: [
            "index.js": Data("module.exports = 'stock';".utf8)
        ])
        let target = try DiscordTestFixture.makeApplication(at: root, originalArchive: originalArchive)
        let fixtureArtifact = try DiscordTestFixture.makeArtifact(in: root)
        let releasePublishedAt = Date(timeIntervalSince1970: 1_782_000_000)
        let expectedDigest = String(repeating: "b", count: 64)
        let artifact = try EquicordReleaseArtifact(
            fileURL: fixtureArtifact.fileURL,
            version: fixtureArtifact.version,
            lifetime: fixtureArtifact.lifetime,
            releasePublishedAt: releasePublishedAt,
            verifiedSHA256: expectedDigest,
            attestationStatus: .verified
        )
        let gate = PatchExecutionGate()
        let suiteName = "DiscordInstallerCoordinatorTests.\(UUID().uuidString)"
        let userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let coordinator = DiscordInstallerCoordinator(
            downloadLatest: { artifact },
            applyPatch: { target, artifact, operation in
                try operation.admitCommit()
                gate.pause()
                try DiscordAppPatcher.install(target: target, artifact: artifact, operation: operation)
            },
            userDefaults: userDefaults
        )

        let install = Task { try await coordinator.install(target: target) }
        guard await gate.waitUntilStarted() else {
            gate.release()
            XCTFail("The commit-admitted patch did not start.")
            return
        }
        coordinator.cancelActiveOperation()
        gate.release()

        let installedVersion = try await install.value
        XCTAssertEqual(installedVersion, artifact.version)
        XCTAssertEqual(DiscordAppPatcher.state(for: target), .installed)
        XCTAssertNotEqual(try Data(contentsOf: target.appArchiveURL), originalArchive)
        let record = try XCTUnwrap(coordinator.installationRecord(for: target))
        XCTAssertEqual(record.channel, .release)
        XCTAssertEqual(record.version, artifact.version)
        XCTAssertNotNil(record.installedAt)
        XCTAssertEqual(record.releasePublishedAt, releasePublishedAt)
        XCTAssertEqual(record.verifiedSHA256, expectedDigest)
        XCTAssertEqual(record.attestationStatus, .verified)
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.installationMetadataURL.path))
        userDefaults.removePersistentDomain(forName: suiteName)
        let recoveredRecord = try XCTUnwrap(coordinator.installationRecord(for: target))
        XCTAssertEqual(recoveredRecord.channel, .release)
        XCTAssertEqual(recoveredRecord.version, artifact.version)
    }

    func testRemovedCustomTargetBeforeRefreshStartsNoDownloadOrBuild() async throws {
        let root = try DiscordTestFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = try DiscordTestFixture.makeCustomApplication(at: root)
        var discovered = [target]
        let picker = DiscordTargetPickerView(discoverTargets: { discovered })

        try FileManager.default.removeItem(at: target.applicationURL)
        discovered = []
        picker.refresh()
        XCTAssertNil(picker.selectedTarget)

        let downloadCounter = DiscordOperationCounter()
        let commandCounter = DiscordOperationCounter()
        let artifact = try DiscordTestFixture.makeArtifact(in: root)
        let sourceBuilder = EquicordSourceBuilder(
            supportDirectory: root.appendingPathComponent("Application Support", isDirectory: true),
            tools: EquicordSourceTools(
                git: URL(fileURLWithPath: "/fake/git"),
                node: URL(fileURLWithPath: "/fake/node"),
                pnpm: URL(fileURLWithPath: "/fake/pnpm")
            ),
            runCommand: { _, _, _, _ in
                await commandCounter.increment()
                return EquicordSourceCommandResult(status: 1, output: "fake failure")
            }
        )
        let coordinator = DiscordInstallerCoordinator(
            downloadLatest: {
                await downloadCounter.increment()
                return artifact
            },
            sourceBuilder: sourceBuilder
        )

        do {
            _ = try await coordinator.install(target: target)
            XCTFail("A missing custom app must be rejected before download.")
        } catch DiscordAppPatcherError.applicationChanged {
        } catch {
            XCTFail("Unexpected install error: \(error)")
        }

        do {
            _ = try await coordinator.install(target: target, channel: .development) { _ in }
            XCTFail("A missing custom app must be rejected before source build.")
        } catch DiscordAppPatcherError.applicationChanged {
        } catch {
            XCTFail("Unexpected source-build error: \(error)")
        }

        let downloads = await downloadCounter.count()
        let sourceCommands = await commandCounter.count()
        XCTAssertEqual(downloads, 0)
        XCTAssertEqual(sourceCommands, 0)
    }

    func testWatchedUserPluginRootLimitIsAppliedWhenLoadingAndAdding() throws {
        let root = try makeLocalTestRoot(named: "WatchedUserPluginRootLimitTests")
        defer { try? FileManager.default.removeItem(at: root) }

        let watchedFolders = try (0...EquicordUserPluginScanner.maximumWatchedRoots).map { index in
            let folder = root.appendingPathComponent("Watch-\(String(format: "%02d", index))", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        let additionalFolder = try XCTUnwrap(watchedFolders.last)
        let suiteName = "EquicordWatchFolders-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(watchedFolders.map(\.path), forKey: DiscordInstallerCoordinator.userPluginWatchFoldersKey)
        let coordinator = DiscordInstallerCoordinator(
            sourceBuilder: EquicordSourceBuilder(supportDirectory: root.appendingPathComponent("Support")),
            userDefaults: defaults
        )

        XCTAssertEqual(
            coordinator.watchedUserPluginFolders().count,
            EquicordUserPluginScanner.maximumWatchedRoots
        )
        XCTAssertThrowsError(try coordinator.addWatchedUserPluginFolder(additionalFolder)) { error in
            guard let coordinatorError = error as? DiscordInstallerCoordinatorError,
                  case let .watchedFolderLimitReached(limit) = coordinatorError else {
                XCTFail("Adding a folder at the limit should report the folder limit.")
                return
            }
            XCTAssertEqual(limit, EquicordUserPluginScanner.maximumWatchedRoots)
        }

        coordinator.removeWatchedUserPluginFolder(watchedFolders[0])
        try coordinator.addWatchedUserPluginFolder(additionalFolder)
        let paths = coordinator.watchedUserPluginFolders().map(\.path)
        XCTAssertEqual(paths.count, EquicordUserPluginScanner.maximumWatchedRoots)
        XCTAssertTrue(paths.contains(additionalFolder.path))
        XCTAssertFalse(paths.contains(watchedFolders[0].path))
    }

    private func makeLocalTestRoot(named name: String) throws -> URL {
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

}

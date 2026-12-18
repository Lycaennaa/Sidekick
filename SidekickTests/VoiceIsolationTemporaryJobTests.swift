import Darwin
import Dispatch
import Foundation
import XCTest

private final class EjectingFileManager: FileManager {
    var jobDirectoryURL: URL?
    private let temporaryRootURL: URL
    private let availabilityProbeURL: URL
    var simulatesUnavailableVolume: Bool
    private let ejectsDuringDirectoryCheck: Bool
    private let unavailableVolumeURL: URL
    private(set) var didMoveVolume = false

    init(
        jobDirectoryURL: URL?,
        temporaryRootURL: URL,
        unavailableVolumeURL: URL,
        availabilityProbeURL: URL,
        simulatesUnavailableVolume: Bool = false,
        ejectsDuringDirectoryCheck: Bool = false
    ) {
        self.jobDirectoryURL = jobDirectoryURL
        self.temporaryRootURL = temporaryRootURL
        self.unavailableVolumeURL = unavailableVolumeURL
        self.availabilityProbeURL = availabilityProbeURL
        self.simulatesUnavailableVolume = simulatesUnavailableVolume
        self.ejectsDuringDirectoryCheck = ejectsDuringDirectoryCheck
        super.init()
    }

    override func url(
        for directory: FileManager.SearchPathDirectory,
        in domain: FileManager.SearchPathDomainMask,
        appropriateFor url: URL?,
        create shouldCreate: Bool
    ) throws -> URL {
        guard directory == .itemReplacementDirectory else {
            return try super.url(
                for: directory,
                in: domain,
                appropriateFor: url,
                create: shouldCreate
            )
        }
        try super.createDirectory(at: temporaryRootURL, withIntermediateDirectories: true)
        return temporaryRootURL
    }

    override func fileExists(atPath path: String) -> Bool {
        if simulatesUnavailableVolume,
           path == availabilityProbeURL.path ||
                path == temporaryRootURL.path ||
                path.hasPrefix(temporaryRootURL.path + "/") {
            return false
        }
        if ejectsDuringDirectoryCheck, let jobDirectoryURL, path == jobDirectoryURL.path, !didMoveVolume {
            do {
                try super.moveItem(at: temporaryRootURL, to: unavailableVolumeURL)
                didMoveVolume = true
                return false
            } catch {
                return super.fileExists(atPath: path)
            }
        }
        if path == availabilityProbeURL.path, didMoveVolume { return false }
        return super.fileExists(atPath: path)
    }
}

final class VoiceIsolationTemporaryJobTests: XCTestCase {
    private var projectTempDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("build/test-tmp", isDirectory: true)
    }
    func testOwnedRootIsRemovedWhenRegistrySetupFails() throws {
        let fileManager = FileManager.default
        let root = projectTempDirectory.appendingPathComponent(
            "voice-isolation-init-rollback-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let sourceURL = root.appendingPathComponent("source.mov")
        try Data().write(to: sourceURL)
        let temporaryRootURL = root.appendingPathComponent("replacement", isDirectory: true)
        let unavailableVolumeURL = root.appendingPathComponent("unavailable", isDirectory: true)
        let registryFileURL = root.appendingPathComponent("registry-file")
        let registryContents = Data("not a directory".utf8)
        try registryContents.write(to: registryFileURL)
        let controlledFileManager = EjectingFileManager(
            jobDirectoryURL: nil,
            temporaryRootURL: temporaryRootURL,
            unavailableVolumeURL: unavailableVolumeURL,
            availabilityProbeURL: root
        )

        XCTAssertThrowsError(
            try VoiceIsolationTemporaryJob(
                sourceURL: sourceURL,
                registryRoot: registryFileURL,
                fileManager: controlledFileManager
            )
        )
        XCTAssertFalse(fileManager.fileExists(atPath: temporaryRootURL.path))
        XCTAssertEqual(try Data(contentsOf: registryFileURL), registryContents)
    }

    func testStartupCleanupPreservesLiveJobAndRemovesInterruptedJob() throws {
        let fileManager = FileManager.default
        let root = projectTempDirectory.appendingPathComponent(
            "voice-isolation-recovery-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let registryRoot = root.appendingPathComponent("registry", isDirectory: true)
        let temporaryRoot = root.appendingPathComponent("temporary", isDirectory: true)
        var job: VoiceIsolationTemporaryJob? = try VoiceIsolationTemporaryJob(
            sourceURL: root.appendingPathComponent("source.mov"),
            registryRoot: registryRoot,
            temporaryDirectoryURL: temporaryRoot
        )
        let jobDirectory = try XCTUnwrap(job).directoryURL
        let partialOutputURL = jobDirectory.appendingPathComponent("partial-audio.wav")
        try Data("partial output".utf8).write(to: partialOutputURL)

        let unmanagedDirectory = temporaryRoot.appendingPathComponent("unmanaged", isDirectory: true)
        try fileManager.createDirectory(at: unmanagedDirectory, withIntermediateDirectories: true)
        let unmanagedFile = unmanagedDirectory.appendingPathComponent("keep.txt")
        try Data("preserve".utf8).write(to: unmanagedFile)

        try VoiceIsolationTemporaryJob.cleanupInterruptedJobs(in: registryRoot)

        XCTAssertTrue(fileManager.fileExists(atPath: jobDirectory.path))
        XCTAssertTrue(fileManager.fileExists(atPath: partialOutputURL.path))
        XCTAssertEqual(try jobArtifactCount(in: registryRoot), 2)

        job = nil
        try VoiceIsolationTemporaryJob.cleanupInterruptedJobs(in: registryRoot)

        XCTAssertFalse(fileManager.fileExists(atPath: jobDirectory.path))
        XCTAssertFalse(fileManager.fileExists(atPath: partialOutputURL.path))
        XCTAssertTrue(fileManager.fileExists(atPath: unmanagedFile.path))
        XCTAssertEqual(try Data(contentsOf: unmanagedFile), Data("preserve".utf8))
        XCTAssertEqual(try jobArtifactCount(in: registryRoot), 0)
    }

    func testInterruptedJobCleanupKeepsRecordUntilTemporaryVolumeReturns() throws {
        let fileManager = FileManager.default
        let root = projectTempDirectory.appendingPathComponent(
            "voice-isolation-volume-recovery-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let registryRoot = root.appendingPathComponent("registry", isDirectory: true)
        let temporaryRoot = root.appendingPathComponent("temporary-volume", isDirectory: true)
        let unavailableVolumeRoot = root.appendingPathComponent("unavailable-volume", isDirectory: true)
        let unavailableFileManager = EjectingFileManager(
            jobDirectoryURL: nil,
            temporaryRootURL: temporaryRoot,
            unavailableVolumeURL: unavailableVolumeRoot,
            availabilityProbeURL: root
        )
        var job: VoiceIsolationTemporaryJob? = try VoiceIsolationTemporaryJob(
            sourceURL: root.appendingPathComponent("external-source.mov"),
            registryRoot: registryRoot,
            fileManager: unavailableFileManager
        )
        let jobDirectory = try XCTUnwrap(job).directoryURL
        unavailableFileManager.jobDirectoryURL = jobDirectory
        let partialOutputURL = jobDirectory.appendingPathComponent("partial-video.mov")
        try Data("partial video".utf8).write(to: partialOutputURL)
        job = nil
        unavailableFileManager.simulatesUnavailableVolume = true

        try VoiceIsolationTemporaryJob.cleanupInterruptedJobs(
            in: registryRoot,
            fileManager: unavailableFileManager
        )
        XCTAssertTrue(fileManager.fileExists(atPath: partialOutputURL.path))
        XCTAssertEqual(try jobArtifactCount(in: registryRoot), 2)

        try VoiceIsolationTemporaryJob.cleanupInterruptedJobs(in: registryRoot)
        XCTAssertFalse(fileManager.fileExists(atPath: jobDirectory.path))
        XCTAssertFalse(fileManager.fileExists(atPath: partialOutputURL.path))
        XCTAssertEqual(try jobArtifactCount(in: registryRoot), 0)
    }
    func testRegistryLockSerializesConcurrentOperations() throws {
        let root = projectTempDirectory.appendingPathComponent(
            "voice-isolation-registry-lock-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let firstOperationEntered = DispatchSemaphore(value: 0)
        let releaseFirstOperation = DispatchSemaphore(value: 0)
        let secondOperationStarted = DispatchSemaphore(value: 0)
        let secondOperationEntered = DispatchSemaphore(value: 0)
        defer { releaseFirstOperation.signal() }
        let queue = DispatchQueue(label: "VoiceIsolationTemporaryJobTests.registry", attributes: .concurrent)

        queue.async {
            _ = try? VoiceIsolationTemporaryJob.withRegistryLock(in: root, fileManager: .default) {
                firstOperationEntered.signal()
                _ = releaseFirstOperation.wait(timeout: .now() + .seconds(5))
            }
        }
        XCTAssertEqual(firstOperationEntered.wait(timeout: .now() + .seconds(5)), .success)

        queue.async {
            secondOperationStarted.signal()
            _ = try? VoiceIsolationTemporaryJob.withRegistryLock(in: root, fileManager: .default) {
                secondOperationEntered.signal()
            }
        }
        XCTAssertEqual(secondOperationStarted.wait(timeout: .now() + .seconds(5)), .success)
        XCTAssertEqual(secondOperationEntered.wait(timeout: .now() + .milliseconds(100)), .timedOut)

        releaseFirstOperation.signal()
        XCTAssertEqual(secondOperationEntered.wait(timeout: .now() + .seconds(5)), .success)
    }

    func testInterruptedCleanupKeepsManifestWhenVolumeDisappearsDuringRemoval() throws {
        let fileManager = FileManager.default
        let root = projectTempDirectory.appendingPathComponent(
            "voice-isolation-volume-eject-race-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let registryRoot = root.appendingPathComponent("registry", isDirectory: true)
        let temporaryRoot = root.appendingPathComponent("temporary-volume", isDirectory: true)
        let unavailableVolumeRoot = root.appendingPathComponent("unavailable-volume", isDirectory: true)
        let ejectingFileManager = EjectingFileManager(
            jobDirectoryURL: nil,
            temporaryRootURL: temporaryRoot,
            unavailableVolumeURL: unavailableVolumeRoot,
            availabilityProbeURL: root,
            ejectsDuringDirectoryCheck: true
        )
        var job: VoiceIsolationTemporaryJob? = try VoiceIsolationTemporaryJob(
            sourceURL: root.appendingPathComponent("external-source.mov"),
            registryRoot: registryRoot,
            fileManager: ejectingFileManager
        )
        let jobDirectory = try XCTUnwrap(job).directoryURL
        ejectingFileManager.jobDirectoryURL = jobDirectory
        job = nil

        try VoiceIsolationTemporaryJob.cleanupInterruptedJobs(
            in: registryRoot,
            fileManager: ejectingFileManager
        )
        XCTAssertTrue(ejectingFileManager.didMoveVolume)
        XCTAssertEqual(try jobArtifactCount(in: registryRoot), 2)
        try fileManager.moveItem(at: unavailableVolumeRoot, to: temporaryRoot)
        try VoiceIsolationTemporaryJob.cleanupInterruptedJobs(in: registryRoot)
        XCTAssertFalse(fileManager.fileExists(atPath: jobDirectory.path))
        XCTAssertEqual(try jobArtifactCount(in: registryRoot), 0)
    }

    func testNormalCleanupRemovesEmptyOwnedItemReplacementRoot() throws {
        let fileManager = FileManager.default
        let root = projectTempDirectory.appendingPathComponent(
            "voice-isolation-default-root-cleanup-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }
        let sourceURL = root.appendingPathComponent("source.mov")
        try Data().write(to: sourceURL)
        let registryRoot = root.appendingPathComponent("registry", isDirectory: true)
        let job = try VoiceIsolationTemporaryJob(sourceURL: sourceURL, registryRoot: registryRoot)
        let replacementRoot = job.directoryURL.deletingLastPathComponent()

        XCTAssertTrue(fileManager.fileExists(atPath: replacementRoot.path))
        try job.cleanup()

        XCTAssertFalse(fileManager.fileExists(atPath: replacementRoot.path))
        XCTAssertEqual(try jobArtifactCount(in: registryRoot), 0)
    }
    func testCleanupRemovesOwnedRootWhenSourceParentIsGone() throws {
        let fileManager = FileManager.default
        let root = projectTempDirectory.appendingPathComponent(
            "voice-isolation-source-parent-removed-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let sourceParentURL = root.appendingPathComponent("source-parent", isDirectory: true)
        try fileManager.createDirectory(at: sourceParentURL, withIntermediateDirectories: true)
        let sourceURL = sourceParentURL.appendingPathComponent("source.mov")
        try Data().write(to: sourceURL)
        let registryRoot = root.appendingPathComponent("registry", isDirectory: true)
        let replacementRoot = root.appendingPathComponent("replacement", isDirectory: true)
        let controlledFileManager = EjectingFileManager(
            jobDirectoryURL: nil,
            temporaryRootURL: replacementRoot,
            unavailableVolumeURL: root.appendingPathComponent("unavailable", isDirectory: true),
            availabilityProbeURL: root
        )
        let job = try VoiceIsolationTemporaryJob(
            sourceURL: sourceURL,
            registryRoot: registryRoot,
            fileManager: controlledFileManager
        )
        try fileManager.removeItem(at: sourceParentURL)

        try job.cleanup()

        XCTAssertFalse(fileManager.fileExists(atPath: replacementRoot.path))
        XCTAssertEqual(try jobArtifactCount(in: registryRoot), 0)
    }

    func testInterruptedCleanupRemovesEmptyOwnedItemReplacementRoot() throws {
        let fileManager = FileManager.default
        let root = projectTempDirectory.appendingPathComponent(
            "voice-isolation-default-root-recovery-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }
        let sourceURL = root.appendingPathComponent("source.mov")
        try Data().write(to: sourceURL)
        let registryRoot = root.appendingPathComponent("registry", isDirectory: true)
        var job: VoiceIsolationTemporaryJob? = try VoiceIsolationTemporaryJob(
            sourceURL: sourceURL,
            registryRoot: registryRoot
        )
        let replacementRoot = try XCTUnwrap(job).directoryURL.deletingLastPathComponent()
        job = nil

        try VoiceIsolationTemporaryJob.cleanupInterruptedJobs(in: registryRoot)

        XCTAssertFalse(fileManager.fileExists(atPath: replacementRoot.path))
        XCTAssertEqual(try jobArtifactCount(in: registryRoot), 0)
    }
    func testRecoveryRemovesManifestAfterOwnedRootWasAlreadyRemoved() throws {
        let fileManager = FileManager.default
        let root = projectTempDirectory.appendingPathComponent(
            "voice-isolation-removed-root-recovery-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let sourceParentURL = root.appendingPathComponent("source-parent", isDirectory: true)
        try fileManager.createDirectory(at: sourceParentURL, withIntermediateDirectories: true)
        let sourceURL = sourceParentURL.appendingPathComponent("source.mov")
        try Data().write(to: sourceURL)
        let registryRoot = root.appendingPathComponent("registry", isDirectory: true)
        let replacementRoot = root.appendingPathComponent("replacement", isDirectory: true)
        let controlledFileManager = EjectingFileManager(
            jobDirectoryURL: nil,
            temporaryRootURL: replacementRoot,
            unavailableVolumeURL: root.appendingPathComponent("unavailable", isDirectory: true),
            availabilityProbeURL: root
        )
        var job: VoiceIsolationTemporaryJob? = try VoiceIsolationTemporaryJob(
            sourceURL: sourceURL,
            registryRoot: registryRoot,
            fileManager: controlledFileManager
        )
        let jobDirectory = try XCTUnwrap(job).directoryURL
        job = nil

        try fileManager.removeItem(at: jobDirectory)
        XCTAssertEqual(Darwin.rmdir(replacementRoot.path), 0)
        try fileManager.removeItem(at: sourceParentURL)
        try VoiceIsolationTemporaryJob.cleanupInterruptedJobs(
            in: registryRoot,
            fileManager: controlledFileManager
        )

        XCTAssertFalse(fileManager.fileExists(atPath: replacementRoot.path))
        XCTAssertEqual(try jobArtifactCount(in: registryRoot), 0)
    }

    private func jobArtifactCount(in registryRoot: URL) throws -> Int {
        try FileManager.default.contentsOfDirectory(
            at: registryRoot,
            includingPropertiesForKeys: nil
        ).filter { url in
            url.pathExtension == "plist" ||
                (url.pathExtension == "lock" && UUID(
                    uuidString: url.deletingPathExtension().lastPathComponent
                ) != nil)
        }.count
    }

}

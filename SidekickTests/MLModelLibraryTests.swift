import BEN3Kit
import XCTest

@MainActor
final class MLModelLibraryTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults?
    private var settings: AppSettings?

    override func setUp() {
        super.setUp()
        suiteName = "MLModelLibraryTests.\(UUID().uuidString)"
        guard let suiteDefaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Could not create test UserDefaults suite")
            return
        }
        defaults = suiteDefaults
        settings = AppSettings(defaults: suiteDefaults)
    }

    override func tearDown() {
        if let defaults {
            defaults.removePersistentDomain(forName: suiteName)
        }
        super.tearDown()
    }

    func testLibraryDefaultsToDisabled() throws {
        let settings = try XCTUnwrap(settings)
        XCTAssertFalse(settings.mlModelLibraryEnabled)
        let library = MLModelLibrary(settings: settings, directoryURL: try makeProjectTemporaryDirectory())
        XCTAssertFalse(library.isEnabled)
        XCTAssertNil(library.automaticBEN3ModelURL)
        XCTAssertNil(library.automaticVoiceIsolationModelURL)
    }

    func testAutomaticBEN3ReturnsCachedFileWhenPresent() throws {
        let settings = try XCTUnwrap(settings)
        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let modelURL = directory.appendingPathComponent("ben3-fp16.ben3")
        try Data("model".utf8).write(to: modelURL)
        let library = MLModelLibrary(
            settings: settings,
            download: .init(
                ben3: { _, _, _ in XCTFail("Should not download when a cached model exists"); throw URLError(.cancelled) },
                voiceIsolation: { _, _ in XCTFail("Should not download voice isolation here"); throw URLError(.cancelled) }
            ),
            directoryURL: directory,
            usualBEN3DirectoryURL: try makeProjectTemporaryDirectory()
        )
        settings.mlModelLibraryEnabled = true
        let cached = try XCTUnwrap(library.automaticBEN3ModelURL)
        XCTAssertEqual(cached, modelURL)
    }

    func testAutomaticBEN3DownloadsIntoLibraryDirectoryWhenMissing() async throws {
        let settings = try XCTUnwrap(settings)
        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let receivedDestination = DestinationRecorder()
        let library = MLModelLibrary(
            settings: settings,
            download: .init(
                ben3: { destinationURL, _, _ in
                    receivedDestination.record(destinationURL)
                    return destinationURL
                },
                voiceIsolation: { _, _ in XCTFail("Should not download voice isolation here"); throw URLError(.cancelled) }
            ),
            directoryURL: directory,
            usualBEN3DirectoryURL: try makeProjectTemporaryDirectory()
        )
        settings.mlModelLibraryEnabled = true
        let resolved = try await library.automaticBEN3ModelURL()
        // The downloader receives the injected usual-cache directory.
        XCTAssertEqual(receivedDestination.value?.lastPathComponent, "ben3-fp16.ben3")
        XCTAssertEqual(resolved, receivedDestination.value)
    }

    func testAutomaticBEN3DoesNotDownloadWhenDisabled() async throws {
        let settings = try XCTUnwrap(settings)
        let library = MLModelLibrary(
            settings: settings,
            download: .init(
                ben3: { _, _, _ in XCTFail("Must not download while the library is disabled"); throw URLError(.cancelled) },
                voiceIsolation: { _, _ in XCTFail("Must not download while the library is disabled"); throw URLError(.cancelled) }
            ),
            directoryURL: try makeProjectTemporaryDirectory()
        )
        let ben3URL = try await library.automaticBEN3ModelURL()
        let voiceIsolationURL = try await library.automaticVoiceIsolationModelURL()
        XCTAssertNil(ben3URL)
        XCTAssertNil(voiceIsolationURL)
    }

    func testAutomaticVoiceIsolationDownloadsWhenMissing() async throws {
        let settings = try XCTUnwrap(settings)
        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let downloaded = FlagRecorder()
        let library = MLModelLibrary(
            settings: settings,
            download: .init(
                ben3: { _, _, _ in XCTFail("Should not download BEN3 here"); throw URLError(.cancelled) },
                voiceIsolation: { _, _ in
                    downloaded.set(true)
                    return directory.appendingPathComponent(VoiceIsolationQuant.q8.wviFilename)
                }
            ),
            directoryURL: directory
        )
        settings.mlModelLibraryEnabled = true
        let resolved = try await library.automaticVoiceIsolationModelURL()
        XCTAssertTrue(downloaded.value)
        XCTAssertEqual(resolved?.lastPathComponent, VoiceIsolationQuant.q8.wviFilename)
    }


    func testDefaultDirectoryLivesUnderApplicationSupport() {
        XCTAssertEqual(
            MLModelLibrary.directoryURL.lastPathComponent,
            MLModelLibrary.directoryName
        )
        XCTAssertTrue(
            MLModelLibrary.directoryURL.path.contains("Library/Application Support"),
            "Expected an Application Support location, got \(MLModelLibrary.directoryURL.path)"
        )
        XCTAssertEqual(
            MLModelLibrary.displayPath,
            "~/Library/Application Support/\(MLModelLibrary.directoryName)"
        )
    }

    func testBEN3ModelIsSymlinkedFromUsualCacheIntoLycaennaaMLFolder() throws {
        let settings = try XCTUnwrap(settings)
        let usual = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: usual) }
        let libraryFolder = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: libraryFolder) }
        let usualModel = usual.appendingPathComponent("ben3-fp16.ben3")
        try Data("usual".utf8).write(to: usualModel)
        let library = MLModelLibrary(
            settings: settings,
            directoryURL: libraryFolder,
            usualBEN3DirectoryURL: usual
        )
        settings.mlModelLibraryEnabled = true

        try library.linkUsualBEN3Model()

        let linked = libraryFolder.appendingPathComponent("ben3-fp16.ben3")
        XCTAssertEqual(
            try linked.resourceValues(forKeys: [.fileResourceTypeKey]).fileResourceType,
            .symbolicLink
        )
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: linked.path),
            usualModel.path
        )
        // Resolution follows the link back to the usual cache file.
        XCTAssertEqual(library.automaticBEN3ModelURL, linked)
        XCTAssertEqual(library.usualBEN3ModelURL, usualModel)
    }

    func testAutomaticBEN3ResolvesFileAlreadyInLycaennaaMLFolder() throws {
        let settings = try XCTUnwrap(settings)
        let usual = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: usual) }
        let libraryFolder = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: libraryFolder) }
        let libraryModel = libraryFolder.appendingPathComponent("ben3-fp16.ben3")
        try Data("library".utf8).write(to: libraryModel)
        let library = MLModelLibrary(
            settings: settings,
            download: .init(
                ben3: { _, _, _ in XCTFail("Should not download when the LycaennaaML folder has a model"); throw URLError(.cancelled) },
                voiceIsolation: { _, _ in XCTFail("Should not download voice isolation here"); throw URLError(.cancelled) }
            ),
            directoryURL: libraryFolder,
            usualBEN3DirectoryURL: usual
        )
        settings.mlModelLibraryEnabled = true
        XCTAssertEqual(library.automaticBEN3ModelURL, libraryModel)
        XCTAssertNil(library.usualBEN3ModelURL)
    }

    func testAutomaticBEN3ResolvesUsualCacheWhenLinkMissing() async throws {
        let settings = try XCTUnwrap(settings)
        let usual = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: usual) }
        let libraryFolder = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: libraryFolder) }
        let usualModel = usual.appendingPathComponent("ben3-fp16.ben3")
        try Data("usual".utf8).write(to: usualModel)
        let library = MLModelLibrary(
            settings: settings,
            download: .init(
                ben3: { _, _, _ in XCTFail("Should not download when the usual cache has a model"); throw URLError(.cancelled) },
                voiceIsolation: { _, _ in XCTFail("Should not download voice isolation here"); throw URLError(.cancelled) }
            ),
            directoryURL: libraryFolder,
            usualBEN3DirectoryURL: usual
        )
        settings.mlModelLibraryEnabled = true
        // The usual-cache file counts as present even before the link
        // into the opt-in folder exists.
        XCTAssertEqual(library.automaticBEN3ModelURL, usualModel)
        XCTAssertEqual(library.usualBEN3ModelURL, usualModel)

        // Downloading through the entry point links it without fetching.
        let resolved = try await library.automaticBEN3ModelURL()
        XCTAssertEqual(resolved, usualModel)
        let linked = libraryFolder.appendingPathComponent("ben3-fp16.ben3")
        XCTAssertEqual(
            try linked.resourceValues(forKeys: [.fileResourceTypeKey]).fileResourceType,
            .symbolicLink
        )
        XCTAssertEqual(library.automaticBEN3ModelURL, linked)
    }

    func testAutomaticBEN3DownloadsOnlyAfterBothLocationsMiss() async throws {
        let settings = try XCTUnwrap(settings)
        let usual = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: usual) }
        let libraryFolder = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: libraryFolder) }
        let receivedDestination = DestinationRecorder()
        let library = MLModelLibrary(
            settings: settings,
            download: .init(
                ben3: { destinationURL, _, _ in
                    receivedDestination.record(destinationURL)
                    return destinationURL
                },
                voiceIsolation: { _, _ in XCTFail("Should not download voice isolation here"); throw URLError(.cancelled) }
            ),
            directoryURL: libraryFolder,
            usualBEN3DirectoryURL: usual
        )
        settings.mlModelLibraryEnabled = true
        let resolved = try await library.automaticBEN3ModelURL()
        // Downloads go to BEN3Kit's usual cache, not the opt-in folder.
        XCTAssertEqual(receivedDestination.value, usual.appendingPathComponent("ben3-fp16.ben3"))
        XCTAssertEqual(resolved, receivedDestination.value)
    }

    func testBEN3QuantDefaultsToFP16AndPersistsInt8() throws {
        let settings = try XCTUnwrap(settings)
        XCTAssertEqual(settings.ben3Quant, .fp16)
        settings.ben3Quant = .int8
        XCTAssertEqual(settings.ben3Quant, .int8)
    }

    func testVoiceIsolationQuantDefaultsToQ8AndPersistsQ4() throws {
        let settings = try XCTUnwrap(settings)
        XCTAssertEqual(settings.voiceIsolationQuant, .q8)
        settings.voiceIsolationQuant = .q4
        XCTAssertEqual(settings.voiceIsolationQuant, .q4)
    }

    func testAutomaticBEN3ResolvesSelectedInt8Quant() async throws {
        let settings = try XCTUnwrap(settings)
        let usual = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: usual) }
        let libraryFolder = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: libraryFolder) }
        let usualModel = usual.appendingPathComponent("ben3-int8.ben3")
        try Data("int8".utf8).write(to: usualModel)
        let library = MLModelLibrary(
            settings: settings,
            download: .init(
                ben3: { _, _, _ in XCTFail("Should not download when the int8 model exists"); throw URLError(.cancelled) },
                voiceIsolation: { _, _ in XCTFail("Should not download voice isolation here"); throw URLError(.cancelled) }
            ),
            directoryURL: libraryFolder,
            usualBEN3DirectoryURL: usual
        )
        settings.mlModelLibraryEnabled = true
        settings.ben3Quant = .int8
        XCTAssertEqual(library.automaticBEN3ModelURL, usualModel)
    }

    func testAutomaticVoiceIsolationResolvesSelectedQuantFilename() throws {
        let settings = try XCTUnwrap(settings)
        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("wvi".utf8).write(to: directory.appendingPathComponent("voice-isolator-q4.wvi"))
        let library = MLModelLibrary(settings: settings, directoryURL: directory)
        settings.mlModelLibraryEnabled = true
        settings.voiceIsolationQuant = .q4
        XCTAssertEqual(library.automaticVoiceIsolationModelURL?.lastPathComponent, "voice-isolator-q4.wvi")
    }

    func testCleanupInterruptedDownloadsRemovesStagingAndPartialGGUF() throws {
        let libraryFolder = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: libraryFolder) }
        let ben3Folder = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: ben3Folder) }

        let ben3Staging = ben3Folder.appendingPathComponent(".ben3-download-AAAA.tmp")
        try Data("partial".utf8).write(to: ben3Staging)
        let srcStaging = ben3Folder.appendingPathComponent(".ben3-src-BBBB.pth.tmp")
        try Data("partial".utf8).write(to: srcStaging)
        let wviTemp = libraryFolder.appendingPathComponent(".voice-isolator-q8.wvi.CCCC.tmp")
        try Data("partial".utf8).write(to: wviTemp)
        let partialGGUF = libraryFolder.appendingPathComponent(VoiceIsolationModelLibrary.ggufFilename)
        try Data(Data(repeating: 0, count: 1024)).write(to: partialGGUF)
        let finishedWVI = libraryFolder.appendingPathComponent(VoiceIsolationQuant.q8.wviFilename)
        try Data("finished".utf8).write(to: finishedWVI)
        let unrelated = libraryFolder.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: unrelated)

        MLModelLibrary.cleanupInterruptedDownloads(
            libraryDirectory: libraryFolder,
            ben3Directory: ben3Folder
        )

        XCTAssertFalse(FileManager.default.fileExists(atPath: ben3Staging.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: srcStaging.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: wviTemp.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: partialGGUF.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: finishedWVI.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
    }

    func testCompleteGGUFOnlyMatchesExactByteCount() throws {
        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(VoiceIsolationModelLibrary.ggufFilename)
        try Data(Data(repeating: 0, count: 1024)).write(to: url)
        XCTAssertNil(VoiceIsolationModelLibrary.completeGGUF(at: url))
        try Data(Data(repeating: 0, count: Int(VoiceIsolationModelLibrary.ggufByteCount)))
            .write(to: url)
        XCTAssertEqual(VoiceIsolationModelLibrary.completeGGUF(at: url), url)
    }

    /// Gated real-dependency success test: resolves the locally
    /// downloaded BEN3 model through the live `MLModelLibrary`
    /// (default dependencies, no injected downloader) and asserts the
    /// resolved URL is the upstream default filename and the quant
    /// matches the settings selection. Skips when no model is present,
    /// mirroring the BEN3 integration-test gate.
    func testAutomaticBEN3ResolvesRealUpstreamModelWhenPresent() async throws {
        guard ProcessInfo.processInfo.environment["SIDEKICK_RUN_BEN3_INTEGRATION_TESTS"] == "1" else {
            throw XCTSkip("Set SIDEKICK_RUN_BEN3_INTEGRATION_TESTS=1 to resolve a real BEN3 model.")
        }
        guard BEN3ModelStore.findExistingModelURL(precision: .fp16) != nil else {
            throw XCTSkip("A locally available BEN3 model is required; this test avoids downloading one.")
        }
        let settings = try XCTUnwrap(settings)
        let library = MLModelLibrary(settings: settings)
        settings.mlModelLibraryEnabled = true
        settings.ben3Quant = .fp16
        let resolved = try await library.automaticBEN3Model()
        XCTAssertNotNil(resolved)
        if let resolved {
            XCTAssertEqual(resolved.quant, .fp16)
            XCTAssertEqual(resolved.url.lastPathComponent, BEN3PackFormat.fp16.defaultFilename)
        }
    }

    func testVoiceIsolationGGUFConstantsMatchUpstreamCheckpoint() {
        XCTAssertEqual(VoiceIsolationModelLibrary.ggufFilename, "voice-isolator-realtime-f32.gguf")
        XCTAssertEqual(VoiceIsolationQuant.q8.wviFilename, "voice-isolator-q8.wvi")
        XCTAssertEqual(VoiceIsolationModelLibrary.ggufByteCount, 232_808_896)
        XCTAssertTrue(VoiceIsolationModelLibrary.ggufURLString.hasPrefix("https://huggingface.co/Etherll/voice-isolator-GGUF/"))
    }

    func testBEN3QuantMappingsAreExhaustive() {
        XCTAssertEqual(BEN3Quant.fp16.packFormat, .fp16)
        XCTAssertEqual(BEN3Quant.fp16.modelFormat, .fp16)
        XCTAssertEqual(BEN3Quant.fp16.enginePrecision, .fp16)
        XCTAssertEqual(BEN3Quant.int8.packFormat, .int8)
        XCTAssertEqual(BEN3Quant.int8.modelFormat, .int8)
        XCTAssertEqual(BEN3Quant.int8.enginePrecision, .fp16)
        XCTAssertEqual(BEN3Quant.int8.packFormat.defaultFilename, "ben3-int8.ben3")
    }

    func testVoiceIsolationQuantMappingsAreExhaustive() {
        XCTAssertEqual(VoiceIsolationQuant.fp16.precision, .fp16)
        XCTAssertEqual(VoiceIsolationQuant.q8.precision, .q8)
        XCTAssertEqual(VoiceIsolationQuant.q4.precision, .q4)
        XCTAssertEqual(VoiceIsolationQuant.mixed.precision, .mixed)
        XCTAssertEqual(VoiceIsolationQuant.fp16.wviFilename, "voice-isolator-fp16.wvi")
        XCTAssertEqual(VoiceIsolationQuant.q8.wviFilename, "voice-isolator-q8.wvi")
        XCTAssertEqual(VoiceIsolationQuant.q4.wviFilename, "voice-isolator-q4.wvi")
        XCTAssertEqual(VoiceIsolationQuant.mixed.wviFilename, "voice-isolator-mixed.wvi")
    }

    func testDownloadBEN3ReportsStoppedAfterStop() async throws {
        // Real ModelDownloadControl + the real library path with a fake
        // downloader that completes after the stop: the post-await
        // revalidation must throw instead of reporting success.
        let settings = try XCTUnwrap(settings)
        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let control = ModelDownloadControl()
        let library = MLModelLibrary(
            settings: settings,
            download: .init(
                ben3: { destinationURL, _, _ in
                    // Stop flips the actor state synchronously when
                    // awaited; the post-await check in
                    // automaticBEN3Model must observe it.
                    await control.stop()
                    return destinationURL
                },
                voiceIsolation: { _, _ in XCTFail("Should not download voice isolation here"); throw URLError(.cancelled) }
            ),
            directoryURL: directory,
            usualBEN3DirectoryURL: try makeProjectTemporaryDirectory()
        )
        settings.mlModelLibraryEnabled = true
        do {
            _ = try await library.automaticBEN3ModelURL(control: control)
            XCTFail("Stopped download should throw")
        } catch ModelDownloadError.stopped {
            // Expected: stop is honored after the await.
        }
    }

    func testAutomaticBEN3ModelCarriesQuant() async throws {
        let settings = try XCTUnwrap(settings)
        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = MLModelLibrary(
            settings: settings,
            download: .init(
                ben3: { destinationURL, _, _ in destinationURL },
                voiceIsolation: { _, _ in XCTFail("Should not download voice isolation here"); throw URLError(.cancelled) }
            ),
            directoryURL: directory,
            usualBEN3DirectoryURL: try makeProjectTemporaryDirectory()
        )
        settings.mlModelLibraryEnabled = true
        settings.ben3Quant = .int8
        let resolved = try await library.automaticBEN3Model()
        XCTAssertNotNil(resolved)
        if let resolved {
            XCTAssertEqual(resolved.quant, .int8)
            XCTAssertEqual(resolved.url.lastPathComponent, "ben3-int8.ben3")
        }
    }

    private func makeProjectTemporaryDirectory() throws -> URL {
        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let testRoot = repositoryRoot.appendingPathComponent("build/test-tmp", isDirectory: true)
        let directory = testRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}

private final class DestinationRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: URL?
    var value: URL? {
        lock.withLock { recorded }
    }
    func record(_ url: URL) {
        lock.withLock { recorded = url }
    }
}

private final class FlagRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool {
        lock.withLock { flag }
    }
    func set(_ newValue: Bool) {
        lock.withLock { flag = newValue }
    }
}

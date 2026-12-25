import AppKit
import BEN3Kit
import Foundation
import XCTest

final class FinderImageBackgroundRemovalTests: XCTestCase {
    func testRequestURLRoundTripsMultipleImages() throws {
        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let requestDirectoryURL = directory.appendingPathComponent("requests", isDirectory: true)
        let imageURL = directory.appendingPathComponent("portrait sample.png")
        let secondImageURL = directory.appendingPathComponent("second image.jpg")
        try Data("image".utf8).write(to: imageURL)
        try Data("image".utf8).write(to: secondImageURL)

        let requestURL = try XCTUnwrap(FinderImageBackgroundRemovalRequestURL.make(
            for: [imageURL, secondImageURL],
            requestDirectoryURL: requestDirectoryURL
        ))
        XCTAssertFalse(requestURL.absoluteString.contains(imageURL.path))
        XCTAssertFalse(requestURL.absoluteString.contains(secondImageURL.path))
        let request = try XCTUnwrap(FinderImageBackgroundRemovalRequestURL.request(
            from: requestURL,
            requestDirectoryURL: requestDirectoryURL
        ))
        XCTAssertEqual(request.imageURLs, [imageURL.standardizedFileURL, secondImageURL.standardizedFileURL])
        XCTAssertNil(FinderImageBackgroundRemovalRequestURL.request(
            from: requestURL,
            requestDirectoryURL: requestDirectoryURL
        ))

        XCTAssertNil(FinderImageBackgroundRemovalRequestURL.make(
            for: [imageURL, imageURL],
            requestDirectoryURL: requestDirectoryURL
        ))
        var components = try XCTUnwrap(URLComponents(url: requestURL, resolvingAgainstBaseURL: false))
        components.queryItems?.append(URLQueryItem(name: "extra", value: "1"))
        XCTAssertNil(FinderImageBackgroundRemovalRequestURL.request(
            from: try XCTUnwrap(components.url),
            requestDirectoryURL: requestDirectoryURL
        ))
        XCTAssertNil(FinderImageBackgroundRemovalRequestURL.request(
            from: URL(string: "sidekick-remove-background://remove-background?image=%2Ftmp%2Fphoto.png")!,
            requestDirectoryURL: requestDirectoryURL
        ))
    }

    func testImageRequestPreflightRejectsCountAndEncodedByteLimits() throws {
        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let requestDirectoryURL = directory.appendingPathComponent("requests", isDirectory: true)
        let tooManyImages = (0...FinderRequestRecordStore.maximumImageCount).map {
            URL(fileURLWithPath: "/images/image-\($0).png")
        }
        XCTAssertFalse(FinderRequestRecordStore.canCreateRequest(
            for: tooManyImages,
            requestDirectoryURL: requestDirectoryURL
        ))

        let longPathComponent = String(repeating: "a", count: 600)
        let oversizedPaths = (0..<FinderRequestRecordStore.maximumImageCount).map {
            URL(fileURLWithPath: "/\(longPathComponent)/image-\($0).png")
        }
        XCTAssertFalse(FinderRequestRecordStore.canCreateRequest(
            for: oversizedPaths,
            requestDirectoryURL: requestDirectoryURL
        ))
    }

    func testCleanupRemovesExpiredRequestRecordsAndKeepsFreshOnes() throws {
        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let requestDirectoryURL = directory.appendingPathComponent("requests", isDirectory: true)
        let imageURL = directory.appendingPathComponent("portrait.png")
        try Data("image".utf8).write(to: imageURL)

        let staleRequestURL = try XCTUnwrap(FinderImageBackgroundRemovalRequestURL.make(
            for: imageURL,
            requestDirectoryURL: requestDirectoryURL
        ))
        let freshRequestURL = try XCTUnwrap(FinderImageBackgroundRemovalRequestURL.make(
            for: imageURL,
            requestDirectoryURL: requestDirectoryURL
        ))
        let staleRequestID = try XCTUnwrap(
            URLComponents(url: staleRequestURL, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "request" })?.value
        )
        let staleRecordURL = requestDirectoryURL
            .appendingPathComponent(staleRequestID)
            .appendingPathExtension("json")
        let expiredDate = Date().addingTimeInterval(-FinderRequestRecordStore.maximumPendingRequestAge - 1)
        try FileManager.default.setAttributes(
            [.modificationDate: expiredDate],
            ofItemAtPath: staleRecordURL.path
        )

        FinderRequestRecordStore.cleanupStaleRequests(requestDirectoryURL: requestDirectoryURL)

        XCTAssertNil(FinderImageBackgroundRemovalRequestURL.request(
            from: staleRequestURL,
            requestDirectoryURL: requestDirectoryURL
        ))
        XCTAssertNotNil(FinderImageBackgroundRemovalRequestURL.request(
            from: freshRequestURL,
            requestDirectoryURL: requestDirectoryURL
        ))
    }

    @MainActor
    func testDisabledHandlerDiscardsRecordsThroughHandle() throws {
        // The handler's integrationEnabled: false branch must consume the
        // one-shot record via handle(), not just via the discard helper.
        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let requestDirectoryURL = directory.appendingPathComponent("requests", isDirectory: true)
        let imageURL = directory.appendingPathComponent("portrait.png")
        try Data("image".utf8).write(to: imageURL)
        let requestURL = try XCTUnwrap(FinderImageBackgroundRemovalRequestURL.make(
            for: imageURL,
            requestDirectoryURL: requestDirectoryURL
        ))

        let handler = FinderImageBackgroundRemovalRequestHandler(
            toastPresenter: { _, _, _, _ in nil },
            modelURLProvider: { nil },
            requestDirectoryURL: requestDirectoryURL
        )
        handler.handle([requestURL], integrationEnabled: false, modelEnabled: false)

        XCTAssertNil(FinderImageBackgroundRemovalRequestURL.request(
            from: requestURL,
            requestDirectoryURL: requestDirectoryURL
        ))
        XCTAssertNil(handler.taskForTermination)
    }

    @MainActor
    func testDisabledModelDiscardsRecordsThroughHandle() throws {
        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let requestDirectoryURL = directory.appendingPathComponent("requests", isDirectory: true)
        let imageURL = directory.appendingPathComponent("portrait.png")
        try Data("image".utf8).write(to: imageURL)
        let requestURL = try XCTUnwrap(FinderImageBackgroundRemovalRequestURL.make(
            for: imageURL,
            requestDirectoryURL: requestDirectoryURL
        ))

        let handler = FinderImageBackgroundRemovalRequestHandler(
            toastPresenter: { _, _, _, _ in nil },
            modelURLProvider: { nil },
            requestDirectoryURL: requestDirectoryURL
        )
        handler.handle([requestURL], integrationEnabled: true, modelEnabled: false)

        XCTAssertNil(FinderImageBackgroundRemovalRequestURL.request(
            from: requestURL,
            requestDirectoryURL: requestDirectoryURL
        ))
        XCTAssertNil(handler.taskForTermination)
    }

    @MainActor
    func testVoiceRequestDiscardConsumesOneShotRecord() throws {
        let fixtureDirectory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: fixtureDirectory) }
        let requestDirectoryURL = fixtureDirectory.appendingPathComponent("requests", isDirectory: true)
        let sourceURL = fixtureDirectory.appendingPathComponent("recording.wav")
        try Data().write(to: sourceURL)
        let disabledRequestURL = try XCTUnwrap(FinderVoiceIsolationRequestURL.make(
            action: .cleanAudio,
            for: sourceURL,
            requestDirectoryURL: requestDirectoryURL
        ))

        // Discarding (the path AppDelegate takes when integration is
        // disabled or termination is pending) consumes the one-shot
        // record, so it can no longer be read back.
        FinderVoiceIsolationRequestURL.discard(
            disabledRequestURL,
            requestDirectoryURL: requestDirectoryURL
        )

        XCTAssertNil(FinderVoiceIsolationRequestURL.request(
            from: disabledRequestURL,
            requestDirectoryURL: requestDirectoryURL
        ))
    }

    func testHostAndFinderExtensionUseTheSameAppGroupIdentifier() throws {
        let hostGroupIdentifier = try XCTUnwrap(
            Bundle.main.object(
                forInfoDictionaryKey: FinderRequestRecordStore.appGroupIdentifierInfoKey
            ) as? String
        )
        let extensionBundleURL = Bundle.main.bundleURL.appendingPathComponent(
            "Contents/PlugIns/sidekickFinderSyncExtension.appex",
            isDirectory: true
        )
        let extensionBundle = try XCTUnwrap(Bundle(url: extensionBundleURL))
        let extensionGroupIdentifier = try XCTUnwrap(
            extensionBundle.object(
                forInfoDictionaryKey: FinderRequestRecordStore.appGroupIdentifierInfoKey
            ) as? String
        )

        XCTAssertEqual(hostGroupIdentifier, extensionGroupIdentifier)
        let sharedContainerURL = try XCTUnwrap(
            FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: hostGroupIdentifier
            )
        )
        XCTAssertEqual(
            FinderRequestRecordStore.defaultDirectoryURL,
            FinderRequestRecordStore.resolvedRequestDirectoryURL(in: sharedContainerURL)
        )
    }

    func testRequestStoreRoundTripsInExplicitDirectory() throws {
        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let requestDirectoryURL = directory.appendingPathComponent("requests", isDirectory: true)
        let imageURL = directory.appendingPathComponent("portrait.png")
        try Data("image".utf8).write(to: imageURL)

        let requestURL = try XCTUnwrap(FinderImageBackgroundRemovalRequestURL.make(
            for: imageURL,
            requestDirectoryURL: requestDirectoryURL
        ))
        let request = try XCTUnwrap(FinderImageBackgroundRemovalRequestURL.request(
            from: requestURL,
            requestDirectoryURL: requestDirectoryURL
        ))

        XCTAssertEqual(request.imageURLs, [imageURL.standardizedFileURL])
        XCTAssertNil(FinderImageBackgroundRemovalRequestURL.request(
            from: requestURL,
            requestDirectoryURL: requestDirectoryURL
        ))
    }

    @MainActor
    func testFinderMenuHidesImageBatchesOverTheRequestLimit() throws {
        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let imageURLs = (0...FinderRequestRecordStore.maximumImageCount).map {
            directory.appendingPathComponent("image-\($0).png")
        }
        for imageURL in imageURLs {
            try Data("image".utf8).write(to: imageURL)
        }

        let finderExtension = FinderSyncExtension()
        finderExtension.finderIntegrationSettingsDidChange(Notification(
            name: FinderIntegrationSettings.didChangeNotification,
            object: nil,
            userInfo: [FinderIntegrationSettings.enabledNotificationKey: true,
                FinderIntegrationSettings.enabledForKeyNotificationKey: FinderIntegrationSettings.enabledKey]
        ))
        let menu = finderExtension.menu(
            for: .contextualMenuForItems,
            targetedURL: imageURLs[0],
            selectedItemURLs: imageURLs
        )
        XCTAssertNil(menu)
    }

    @MainActor
    func testFinderMenuOffersActionsForSingleAndMultipleRegularImages() throws {
        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let imageURL = directory.appendingPathComponent("portrait.png")
        let secondImageURL = directory.appendingPathComponent("second.jpg")
        let textURL = directory.appendingPathComponent("notes.txt")
        try Data("image".utf8).write(to: imageURL)
        try Data("image".utf8).write(to: secondImageURL)
        try Data("text".utf8).write(to: textURL)

        let finderExtension = FinderSyncExtension()
        finderExtension.finderIntegrationSettingsDidChange(Notification(
            name: FinderIntegrationSettings.didChangeNotification,
            object: nil,
            userInfo: [FinderIntegrationSettings.enabledNotificationKey: true,
                FinderIntegrationSettings.enabledForKeyNotificationKey: FinderIntegrationSettings.enabledKey]
        ))

        let expectedTitles = ["Remove Background"]
        let imageMenu = try XCTUnwrap(finderExtension.menu(
            for: .contextualMenuForItems,
            targetedURL: imageURL,
            selectedItemURLs: [imageURL]
        ))
        XCTAssertEqual(imageMenu.items.map(\.title), expectedTitles)
        XCTAssertEqual(imageMenu.items.first?.representedObject as? [URL], [imageURL])
        let repeatedImageMenu = try XCTUnwrap(finderExtension.menu(
            for: .contextualMenuForItems,
            targetedURL: imageURL,
            selectedItemURLs: [imageURL]
        ))
        XCTAssertEqual(repeatedImageMenu.items.map(\.title), expectedTitles)

        let multipleImageMenu = try XCTUnwrap(finderExtension.menu(
            for: .contextualMenuForItems,
            targetedURL: imageURL,
            selectedItemURLs: [imageURL, secondImageURL]
        ))
        XCTAssertEqual(multipleImageMenu.items.map(\.title), expectedTitles)
        XCTAssertEqual(
            multipleImageMenu.items.first?.representedObject as? [URL],
            [imageURL, secondImageURL]
        )

        XCTAssertNil(finderExtension.menu(
            for: .contextualMenuForItems,
            targetedURL: textURL,
            selectedItemURLs: [textURL]
        ))
        XCTAssertNil(finderExtension.menu(
            for: .contextualMenuForItems,
            targetedURL: imageURL,
            selectedItemURLs: [imageURL, textURL]
        ))
    }

    @MainActor
    func testActiveImageRemovalExposesTaskForTerminationAndDiscardsArrivingRequests() async throws {
        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let requestDirectoryURL = directory.appendingPathComponent("requests", isDirectory: true)
        let imageURL = directory.appendingPathComponent("portrait.png")
        let arrivingImageURL = directory.appendingPathComponent("later-portrait.png")
        try Data("image".utf8).write(to: imageURL)
        try Data("image".utf8).write(to: arrivingImageURL)
        let requestURL = try XCTUnwrap(FinderImageBackgroundRemovalRequestURL.make(
            for: imageURL,
            requestDirectoryURL: requestDirectoryURL
        ))
        let arrivingRequestURL = try XCTUnwrap(FinderImageBackgroundRemovalRequestURL.make(
            for: arrivingImageURL,
            requestDirectoryURL: requestDirectoryURL
        ))
        let processor = BackgroundRemovalProcessorGate()
        let feedback = BackgroundRemovalFeedbackProbe()
        let handler = FinderImageBackgroundRemovalRequestHandler(
            toastPresenter: { message, _, _, _ in
                feedback.record(message)
                return nil
            },
            modelURLProvider: { nil },
            processor: { _, _, _, _ in try await processor.process() },
            requestDirectoryURL: requestDirectoryURL
        )
        handler.handle([requestURL], integrationEnabled: true, modelEnabled: true)
        await processor.waitUntilStarted()

        // AppDelegate.applicationShouldTerminate defers on this task, so
        // the handler must expose the in-flight batch until it finishes.
        XCTAssertNotNil(handler.taskForTermination)
        XCTAssertEqual(feedback.messages, ["Starting background removal"])

        // A second request while a batch is running is rejected by the
        // controller (it reports "already running" and starts no new
        // batch), so the in-flight task and feedback stay unchanged.
        handler.handle([arrivingRequestURL], integrationEnabled: true, modelEnabled: true)
        XCTAssertEqual(feedback.messages, ["Starting background removal", "Background removal is already running"])
        XCTAssertNotNil(handler.taskForTermination)

        await processor.finish()
        await handler.taskForTermination?.value
        XCTAssertNil(handler.taskForTermination)
    }
    func testOutputCommitPreservesExistingFileAndChoosesNextPNGName() throws {
        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let inputURL = directory.appendingPathComponent("portrait.jpg")
        let firstOutputURL = FinderImageBackgroundRemovalOutput.url(for: inputURL)
        try Data("keep".utf8).write(to: firstOutputURL)

        let temporaryURL = directory.appendingPathComponent(".staged-cutout.png")
        try Data("processed image".utf8).write(to: temporaryURL)
        let committedURL = try FinderImageBackgroundRemovalOutput.commitTemporaryOutput(
            at: temporaryURL,
            for: inputURL
        )

        XCTAssertEqual(committedURL.lastPathComponent, "portrait-background-removed 2.png")
        XCTAssertEqual(try Data(contentsOf: firstOutputURL), Data("keep".utf8))
        XCTAssertEqual(try Data(contentsOf: committedURL), Data("processed image".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporaryURL.path))
    }

    func testProcessorAcceptsOnlyRegularImageFiles() throws {
        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let imageURL = directory.appendingPathComponent("portrait.png")
        let textURL = directory.appendingPathComponent("notes.txt")
        let imageNamedDirectory = directory.appendingPathComponent("folder.png", isDirectory: true)
        try Data("image".utf8).write(to: imageURL)
        try Data("text".utf8).write(to: textURL)
        try FileManager.default.createDirectory(
            at: imageNamedDirectory,
            withIntermediateDirectories: false
        )
        let modelURL = directory.appendingPathComponent("existing-model.ben3")
        let modelNamedDirectory = directory.appendingPathComponent("folder.ben3", isDirectory: true)
        try Data("model".utf8).write(to: modelURL)
        try FileManager.default.createDirectory(
            at: modelNamedDirectory,
            withIntermediateDirectories: false
        )

        XCTAssertTrue(FinderImageBackgroundRemovalProcessor.isRegularBEN3ModelFile(modelURL))
        XCTAssertFalse(FinderImageBackgroundRemovalProcessor.isRegularBEN3ModelFile(textURL))
        XCTAssertFalse(FinderImageBackgroundRemovalProcessor.isRegularBEN3ModelFile(modelNamedDirectory))

        XCTAssertTrue(FinderImageBackgroundRemovalOutput.isRegularImageFile(imageURL))
        XCTAssertFalse(FinderImageBackgroundRemovalOutput.isRegularImageFile(textURL))
        XCTAssertFalse(FinderImageBackgroundRemovalOutput.isRegularImageFile(imageNamedDirectory))
    }

    @MainActor
    func testDefaultProcessorRunsRealInferenceAndSavesPNG() async throws {
        guard ProcessInfo.processInfo.environment["SIDEKICK_RUN_BEN3_INTEGRATION_TESTS"] == "1" else {
            throw XCTSkip("Set SIDEKICK_RUN_BEN3_INTEGRATION_TESTS=1 to run real BEN3 inference.")
        }
        guard BEN3ModelStore.findExistingModelURL(precision: .fp16) != nil else {
            throw XCTSkip("A locally available BEN3 model is required; this test avoids downloading one.")
        }

        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let imageURL = directory.appendingPathComponent("portrait.png")
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 64,
            pixelsHigh: 64,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bitmapFormat: [],
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let foregroundColor = NSColor(red: 0.85, green: 0.25, blue: 0.2, alpha: 1)
        for pixelRow in 0..<64 {
            for pixelColumn in 0..<64 {
                bitmap.setColor(foregroundColor, atX: pixelColumn, y: pixelRow)
            }
        }
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: imageURL)

        let modelURL = try XCTUnwrap(BEN3ModelStore.findExistingModelURL(precision: .fp16))
        let result = try await FinderImageBackgroundRemovalProcessor.process(
            [imageURL],
            nil,
            progressHandler: { _ in },
            automaticModelProvider: {
                MLModelLibrary.ResolvedBEN3Model(url: modelURL, quant: .fp16)
            }
        )
        let outputURL = FinderImageBackgroundRemovalOutput.url(for: imageURL)

        XCTAssertEqual(result.succeededCount, 1)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertTrue(FinderImageBackgroundRemovalOutput.isRegularImageFile(outputURL))
        XCTAssertNotNil(NSImage(contentsOf: outputURL))
    }

    func testProcessorThrowsDisabledWhenEnablementProbeIsFalse() async throws {
        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let imageURL = directory.appendingPathComponent("portrait.png")
        try Data("image".utf8).write(to: imageURL)
        do {
            _ = try await FinderImageBackgroundRemovalProcessor.process(
                [imageURL],
                nil,
                progressHandler: { _ in },
                isEnabled: { false }
            )
            XCTFail("Disabled processor should throw")
        } catch FinderImageBackgroundRemovalProcessor.ProcessingError.disabled {
            // Expected: the probe stops the batch before inference.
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

private actor BackgroundRemovalProcessorGate {
    typealias ResultContinuation = CheckedContinuation<
        FinderImageBackgroundRemovalBatchResult,
        Error
    >
    private var hasStarted = false
    private var startedContinuation: CheckedContinuation<Void, Never>?
    private var resultContinuation: CheckedContinuation<FinderImageBackgroundRemovalBatchResult, Error>?

    func process() async throws -> FinderImageBackgroundRemovalBatchResult {
        try await withCheckedThrowingContinuation { (continuation: ResultContinuation) in
            resultContinuation = continuation
            hasStarted = true
            startedContinuation?.resume()
            startedContinuation = nil
        }
    }

    func waitUntilStarted() async {
        guard !hasStarted else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            startedContinuation = continuation
        }
    }

    func finish() {
        resultContinuation?.resume(
            returning: FinderImageBackgroundRemovalBatchResult(succeededCount: 1, failedCount: 0)
        )
        resultContinuation = nil
    }
}

@MainActor
private final class BackgroundRemovalFeedbackProbe {
    private(set) var messages: [String] = []

    func record(_ message: String) {
        messages.append(message)
    }
}

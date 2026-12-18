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

    func testHostAndFinderExtensionUseTheSameAppGroupIdentifier() throws {
        let hostGroupIdentifier = try XCTUnwrap(
            Bundle.main.object(
                forInfoDictionaryKey: FinderImageBackgroundRemovalRequestStore.appGroupIdentifierInfoKey
            ) as? String
        )
        let extensionBundleURL = Bundle.main.bundleURL.appendingPathComponent(
            "Contents/PlugIns/sidekickFinderSyncExtension.appex",
            isDirectory: true
        )
        let extensionBundle = try XCTUnwrap(Bundle(url: extensionBundleURL))
        let extensionGroupIdentifier = try XCTUnwrap(
            extensionBundle.object(
                forInfoDictionaryKey: FinderImageBackgroundRemovalRequestStore.appGroupIdentifierInfoKey
            ) as? String
        )

        XCTAssertEqual(hostGroupIdentifier, extensionGroupIdentifier)
        let sharedContainerURL = try XCTUnwrap(
            FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: hostGroupIdentifier
            )
        )
        XCTAssertEqual(
            FinderImageBackgroundRemovalRequestStore.defaultDirectoryURL,
            FinderImageBackgroundRemovalRequestStore.resolvedRequestDirectoryURL(in: sharedContainerURL)
        )
    }

    func testDefaultAppGroupRequestStoreRoundTrips() throws {
        let directory = try makeProjectTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let imageURL = directory.appendingPathComponent("portrait.png")
        try Data("image".utf8).write(to: imageURL)

        let requestURL = try XCTUnwrap(FinderImageBackgroundRemovalRequestURL.make(for: imageURL))
        let request = try XCTUnwrap(FinderImageBackgroundRemovalRequestURL.request(from: requestURL))

        XCTAssertEqual(request.imageURLs, [imageURL.standardizedFileURL])
        XCTAssertNil(FinderImageBackgroundRemovalRequestURL.request(from: requestURL))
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
            userInfo: [FinderIntegrationSettings.enabledNotificationKey: true]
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

        let result = try await FinderImageBackgroundRemovalProcessor.process(
            [imageURL],
            nil,
            progressHandler: { _ in }
        )
        let outputURL = FinderImageBackgroundRemovalOutput.url(for: imageURL)

        XCTAssertEqual(result.succeededCount, 1)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertTrue(FinderImageBackgroundRemovalOutput.isRegularImageFile(outputURL))
        XCTAssertNotNil(NSImage(contentsOf: outputURL))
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

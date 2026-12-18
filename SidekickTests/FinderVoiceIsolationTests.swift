import AppKit
import FinderSync
import Foundation
import XCTest

final class FinderVoiceIsolationTests: XCTestCase {
    private var projectTempDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("build/test-tmp", isDirectory: true)
    }

    func testRequestURLsUseOneShotRecordsAndRejectForgedPaths() throws {
        let fixtureDirectory = projectTempDirectory
            .appendingPathComponent("voice-request-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixtureDirectory) }
        let audioURL = fixtureDirectory.appendingPathComponent("voice note.wav")
        try Data().write(to: audioURL)
        let audioRequestURL = try XCTUnwrap(
            FinderVoiceIsolationRequestURL.make(action: .cleanAudio, for: audioURL)
        )
        XCTAssertFalse(audioRequestURL.absoluteString.contains(audioURL.path))
        let audioRequest = try XCTUnwrap(FinderVoiceIsolationRequestURL.request(from: audioRequestURL))
        XCTAssertEqual(audioRequest.action, .cleanAudio)
        XCTAssertEqual(audioRequest.sourceURL, audioURL.standardizedFileURL)
        XCTAssertNil(FinderVoiceIsolationRequestURL.request(from: audioRequestURL))
        XCTAssertNil(FinderVoiceIsolationRequestURL.make(action: .cleanAudioInVideo, for: audioURL))

        var forgedTokenComponents = URLComponents()
        forgedTokenComponents.scheme = FinderVoiceIsolationRequestURL.scheme
        forgedTokenComponents.host = "process"
        forgedTokenComponents.queryItems = [
            URLQueryItem(name: "request", value: UUID().uuidString)
        ]
        XCTAssertNil(FinderVoiceIsolationRequestURL.request(from: try XCTUnwrap(forgedTokenComponents.url)))

        var forgedPathComponents = URLComponents()
        forgedPathComponents.scheme = FinderVoiceIsolationRequestURL.scheme
        forgedPathComponents.host = "process"
        forgedPathComponents.queryItems = [
            URLQueryItem(name: "action", value: FinderVoiceIsolationRequestURL.Action.cleanAudio.rawValue),
            URLQueryItem(name: "file", value: audioURL.path)
        ]
        XCTAssertNil(FinderVoiceIsolationRequestURL.request(from: try XCTUnwrap(forgedPathComponents.url)))

        let videoURL = fixtureDirectory.appendingPathComponent("interview.mov")
        try Data().write(to: videoURL)
        let videoRequestURL = try XCTUnwrap(
            FinderVoiceIsolationRequestURL.make(action: .cleanAudioInVideo, for: videoURL)
        )
        let videoRequest = try XCTUnwrap(FinderVoiceIsolationRequestURL.request(from: videoRequestURL))
        XCTAssertEqual(videoRequest.action, .cleanAudioInVideo)
        XCTAssertEqual(videoRequest.sourceURL, videoURL.standardizedFileURL)
        let webURL = try XCTUnwrap(URL(string: "https://example.com"))
        XCTAssertNil(FinderVoiceIsolationRequestURL.request(from: webURL))
    }

    func testRequestParserRejectsUnexpectedQueryItemsWithoutConsumingValidRequest() throws {
        let fixtureDirectory = projectTempDirectory
            .appendingPathComponent("voice-parser-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixtureDirectory) }
        let videoURL = fixtureDirectory.appendingPathComponent("interview.mov")
        try Data().write(to: videoURL)
        let validURL = try XCTUnwrap(
            FinderVoiceIsolationRequestURL.make(action: .extractAndCleanAudio, for: videoURL)
        )
        var components = try XCTUnwrap(URLComponents(url: validURL, resolvingAgainstBaseURL: false))
        components.queryItems?.append(URLQueryItem(name: "unexpected", value: "1"))
        XCTAssertNil(FinderVoiceIsolationRequestURL.request(from: try XCTUnwrap(components.url)))
        XCTAssertEqual(
            try XCTUnwrap(FinderVoiceIsolationRequestURL.request(from: validURL)).action,
            .extractAndCleanAudio
        )
        XCTAssertNil(FinderVoiceIsolationRequestURL.request(from: validURL))
    }

    func testRequestCreationRejectsDirectoryWithSupportedMediaExtension() throws {
        let mediaDirectory = projectTempDirectory
            .appendingPathComponent("recording.wav", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: mediaDirectory) }

        XCTAssertEqual(mediaDirectory.pathExtension, "wav")
        XCTAssertNil(FinderVoiceIsolationRequestURL.mediaKind(for: mediaDirectory))
        XCTAssertNil(FinderVoiceIsolationRequestURL.make(action: .cleanAudio, for: mediaDirectory))
    }

    @MainActor
    func testFinderMenuHidesDirectoryWithSupportedMediaExtension() throws {
        guard FinderVoiceIsolationCapability.isAvailable else {
            throw XCTSkip("Finder voice isolation actions require Metal tier-2 support.")
        }
        let directory = projectTempDirectory
            .appendingPathComponent("finder-media-directory-\(UUID().uuidString)", isDirectory: true)
        let mediaDirectory = directory.appendingPathComponent("recording.wav", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let finderExtension = FinderSyncExtension()
        finderExtension.finderIntegrationSettingsDidChange(Notification(
            name: FinderIntegrationSettings.didChangeNotification,
            object: nil,
            userInfo: [FinderIntegrationSettings.enabledNotificationKey: true]
        ))

        XCTAssertNil(finderExtension.menu(
            for: .contextualMenuForItems,
            targetedURL: mediaDirectory,
            selectedItemURLs: [mediaDirectory]
        ))
    }

    @MainActor
    func testFinderMenuOffersAudioAndVideoActionsForOneSelectedFile() throws {
        guard FinderVoiceIsolationCapability.isAvailable else {
            throw XCTSkip("Finder voice isolation actions require Metal tier-2 support.")
        }
        let directory = projectTempDirectory
            .appendingPathComponent("finder-voice-isolation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let audioURL = directory.appendingPathComponent("recording.wav")
        let videoURL = directory.appendingPathComponent("interview.mov")
        try Data().write(to: audioURL)
        try Data().write(to: videoURL)

        let finderExtension = FinderSyncExtension()
        finderExtension.finderIntegrationSettingsDidChange(Notification(
            name: FinderIntegrationSettings.didChangeNotification,
            object: nil,
            userInfo: [FinderIntegrationSettings.enabledNotificationKey: true]
        ))

        let audioMenu = try XCTUnwrap(finderExtension.menu(
            for: .contextualMenuForItems,
            targetedURL: audioURL,
            selectedItemURLs: [audioURL]
        ))
        let audioActions = try XCTUnwrap(audioMenu.items.first?.submenu?.items)
        XCTAssertEqual(audioMenu.items.first?.title, "Voice Isolation")
        XCTAssertEqual(audioActions.map(\.title), ["Clean Audio"])
        let audioMenuItem = try XCTUnwrap(audioActions.first)
        XCTAssertEqual(
            FinderVoiceIsolationRequestURL.Action(finderMenuTag: audioMenuItem.tag),
            .cleanAudio
        )
        let audioRequestURL = try XCTUnwrap(FinderVoiceIsolationRequestURL.make(
            finderMenuTag: audioMenuItem.tag,
            forSelectedItemURLs: [audioURL]
        ))
        let audioRequest = try XCTUnwrap(FinderVoiceIsolationRequestURL.request(from: audioRequestURL))
        XCTAssertEqual(audioRequest.action, .cleanAudio)
        XCTAssertEqual(audioRequest.sourceURL, audioURL.standardizedFileURL)

        let videoMenu = try XCTUnwrap(finderExtension.menu(
            for: .contextualMenuForItems,
            targetedURL: videoURL,
            selectedItemURLs: [videoURL]
        ))
        let videoActions = try XCTUnwrap(videoMenu.items.first?.submenu?.items)
        XCTAssertEqual(videoActions.map(\.title), ["Extract and Clean Audio", "Clean Audio in Video"])
        let firstVideoMenuItem = try XCTUnwrap(videoActions.first)
        try assertVideoRequests(from: videoActions, for: videoURL)
        XCTAssertNil(FinderVoiceIsolationRequestURL.make(
            finderMenuTag: firstVideoMenuItem.tag,
            forSelectedItemURLs: [audioURL, videoURL]
        ))
        XCTAssertNil(FinderVoiceIsolationRequestURL.make(
            finderMenuTag: Int.max,
            forSelectedItemURLs: [videoURL]
        ))
        XCTAssertNil(finderExtension.menu(
            for: .contextualMenuForItems,
            targetedURL: audioURL,
            selectedItemURLs: [audioURL, videoURL]
        ))
    }

    func testVoiceIsolationCapabilityRejectsMissingMetalDevice() {
        XCTAssertFalse(FinderVoiceIsolationCapability.supports(device: nil))
    }

    @MainActor
    func testFinderMenuGatesVoiceActionsOnActualMetalAvailability() throws {
        let directory = projectTempDirectory
            .appendingPathComponent("finder-voice-isolation-capability-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("recording.wav")
        try Data().write(to: audioURL)

        let finderExtension = FinderSyncExtension()
        finderExtension.finderIntegrationSettingsDidChange(Notification(
            name: FinderIntegrationSettings.didChangeNotification,
            object: nil,
            userInfo: [FinderIntegrationSettings.enabledNotificationKey: true]
        ))
        let menu = finderExtension.menu(
            for: .contextualMenuForItems,
            targetedURL: audioURL,
            selectedItemURLs: [audioURL]
        )

        let hasVoiceIsolationMenu = menu?.items.contains { $0.title == "Voice Isolation" } ?? false
        XCTAssertEqual(hasVoiceIsolationMenu, FinderVoiceIsolationCapability.isAvailable)
    }

    @MainActor
    func testControllerRetainsProcessingTaskForTerminationWait() async throws {
        let controller = FinderVoiceIsolationActionController()
        var didFinish = false
        controller.activeProcessingTask = Task {
            try? await Task.sleep(for: .milliseconds(20))
            didFinish = true
        }

        let taskForTermination = try XCTUnwrap(controller.taskForTermination)
        await taskForTermination.value

        XCTAssertTrue(didFinish)
    }

    private func assertVideoRequests(from menuItems: [NSMenuItem], for sourceURL: URL) throws {
        let requests = try menuItems.map { menuItem in
            let requestURL = try XCTUnwrap(FinderVoiceIsolationRequestURL.make(
                finderMenuTag: menuItem.tag,
                forSelectedItemURLs: [sourceURL]
            ))
            return try XCTUnwrap(FinderVoiceIsolationRequestURL.request(from: requestURL))
        }
        XCTAssertEqual(requests.map(\.action), [.extractAndCleanAudio, .cleanAudioInVideo])
        XCTAssertTrue(requests.allSatisfy { $0.sourceURL == sourceURL.standardizedFileURL })
    }
}

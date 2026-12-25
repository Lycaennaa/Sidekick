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
        let requestDirectoryURL = fixtureDirectory.appendingPathComponent("requests", isDirectory: true)
        let audioURL = fixtureDirectory.appendingPathComponent("voice note.wav")
        try Data().write(to: audioURL)
        let audioRequestURL = try XCTUnwrap(
            FinderVoiceIsolationRequestURL.make(
                action: .cleanAudio, for: audioURL, requestDirectoryURL: requestDirectoryURL
            )
        )
        XCTAssertFalse(audioRequestURL.absoluteString.contains(audioURL.path))
        let audioRequest = try XCTUnwrap(
            FinderVoiceIsolationRequestURL.request(from: audioRequestURL, requestDirectoryURL: requestDirectoryURL)
        )
        XCTAssertEqual(audioRequest.action, .cleanAudio)
        XCTAssertEqual(audioRequest.sourceURL, audioURL.standardizedFileURL)
        XCTAssertNil(
            FinderVoiceIsolationRequestURL.request(from: audioRequestURL, requestDirectoryURL: requestDirectoryURL)
        )
        XCTAssertNil(FinderVoiceIsolationRequestURL.make(
            action: .cleanAudioInVideo, for: audioURL, requestDirectoryURL: requestDirectoryURL
        ))
        var forgedTokenComponents = URLComponents()
        forgedTokenComponents.scheme = FinderVoiceIsolationRequestURL.scheme
        forgedTokenComponents.host = "process"
        forgedTokenComponents.queryItems = [
            URLQueryItem(name: "request", value: UUID().uuidString)
        ]
        XCTAssertNil(FinderVoiceIsolationRequestURL.request(from: try XCTUnwrap(forgedTokenComponents.url), requestDirectoryURL: requestDirectoryURL))

        var forgedPathComponents = URLComponents()
        forgedPathComponents.scheme = FinderVoiceIsolationRequestURL.scheme
        forgedPathComponents.host = "process"
        forgedPathComponents.queryItems = [
            URLQueryItem(name: "action", value: FinderVoiceIsolationRequestURL.Action.cleanAudio.rawValue),
            URLQueryItem(name: "file", value: audioURL.path)
        ]
        XCTAssertNil(FinderVoiceIsolationRequestURL.request(from: try XCTUnwrap(forgedPathComponents.url), requestDirectoryURL: requestDirectoryURL))

        let videoURL = fixtureDirectory.appendingPathComponent("interview.mov")
        try Data().write(to: videoURL)
        let videoRequestURL = try XCTUnwrap(
            FinderVoiceIsolationRequestURL.make(
                action: .cleanAudioInVideo, for: videoURL, requestDirectoryURL: requestDirectoryURL
            )
        )
        let videoRequest = try XCTUnwrap(
            FinderVoiceIsolationRequestURL.request(from: videoRequestURL, requestDirectoryURL: requestDirectoryURL)
        )
        XCTAssertEqual(videoRequest.action, .cleanAudioInVideo)
        XCTAssertEqual(videoRequest.sourceURL, videoURL.standardizedFileURL)
        let webURL = try XCTUnwrap(URL(string: "https://example.com"))
        XCTAssertNil(FinderVoiceIsolationRequestURL.request(from: webURL, requestDirectoryURL: requestDirectoryURL))
    }

    func testRequestParserRejectsUnexpectedQueryItemsWithoutConsumingValidRequest() throws {
        let fixtureDirectory = projectTempDirectory
            .appendingPathComponent("voice-parser-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixtureDirectory) }
        let requestDirectoryURL = fixtureDirectory.appendingPathComponent("requests", isDirectory: true)
        let videoURL = fixtureDirectory.appendingPathComponent("interview.mov")
        try Data().write(to: videoURL)
        let validURL = try XCTUnwrap(
            FinderVoiceIsolationRequestURL.make(
                action: .extractAndCleanAudio, for: videoURL, requestDirectoryURL: requestDirectoryURL
            )
        )
        var components = try XCTUnwrap(URLComponents(url: validURL, resolvingAgainstBaseURL: false))
        components.queryItems?.append(URLQueryItem(name: "unexpected", value: "1"))
        XCTAssertNil(FinderVoiceIsolationRequestURL.request(from: try XCTUnwrap(components.url), requestDirectoryURL: requestDirectoryURL))
        XCTAssertEqual(
            try XCTUnwrap(FinderVoiceIsolationRequestURL.request(from: validURL, requestDirectoryURL: requestDirectoryURL)).action,
            .extractAndCleanAudio
        )
        XCTAssertNil(FinderVoiceIsolationRequestURL.request(from: validURL, requestDirectoryURL: requestDirectoryURL))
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
            userInfo: [FinderIntegrationSettings.enabledNotificationKey: true,
                FinderIntegrationSettings.enabledForKeyNotificationKey: FinderIntegrationSettings.enabledKey]
        ))

        // A directory named like media must not surface the voice actions.
        // The generic "New File" menu is expected for directories, so assert
        // on the absence of a voice item rather than a nil menu.
        let menu = finderExtension.menu(
            for: .contextualMenuForItems,
            targetedURL: mediaDirectory,
            selectedItemURLs: [mediaDirectory]
        )
        let hasVoiceIsolationMenu = menu?.items.contains { $0.title == "Voice Isolation" } ?? false
        XCTAssertFalse(hasVoiceIsolationMenu)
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
        let requestDirectoryURL = directory.appendingPathComponent("requests", isDirectory: true)

        let finderExtension = FinderSyncExtension()
        finderExtension.finderIntegrationSettingsDidChange(Notification(
            name: FinderIntegrationSettings.didChangeNotification,
            object: nil,
            userInfo: [FinderIntegrationSettings.enabledNotificationKey: true,
                FinderIntegrationSettings.enabledForKeyNotificationKey: FinderIntegrationSettings.enabledKey]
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
            forSelectedItemURLs: [audioURL],
            requestDirectoryURL: requestDirectoryURL
        ))
        let audioRequest = try XCTUnwrap(
            FinderVoiceIsolationRequestURL.request(from: audioRequestURL, requestDirectoryURL: requestDirectoryURL)
        )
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
        try assertVideoRequests(from: videoActions, for: videoURL, requestDirectoryURL: requestDirectoryURL)
        XCTAssertNil(FinderVoiceIsolationRequestURL.make(
            finderMenuTag: firstVideoMenuItem.tag,
            forSelectedItemURLs: [audioURL, videoURL],
            requestDirectoryURL: requestDirectoryURL
        ))
        XCTAssertNil(FinderVoiceIsolationRequestURL.make(
            finderMenuTag: Int.max,
            forSelectedItemURLs: [videoURL],
            requestDirectoryURL: requestDirectoryURL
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
            userInfo: [FinderIntegrationSettings.enabledNotificationKey: true,
                FinderIntegrationSettings.enabledForKeyNotificationKey: FinderIntegrationSettings.enabledKey]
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
        let suiteName = "FinderVoiceIsolationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let controller = FinderVoiceIsolationActionController(settings: AppSettings(defaults: defaults))
        var didFinish = false
        controller.activeProcessingTask = Task {
            try? await Task.sleep(for: .milliseconds(20))
            didFinish = true
        }

        let taskForTermination = try XCTUnwrap(controller.taskForTermination)
        await taskForTermination.value

        XCTAssertTrue(didFinish)
    }

    private func assertVideoRequests(
        from menuItems: [NSMenuItem],
        for sourceURL: URL,
        requestDirectoryURL: URL
    ) throws {
        let requests = try menuItems.map { menuItem in
            let requestURL = try XCTUnwrap(FinderVoiceIsolationRequestURL.make(
                finderMenuTag: menuItem.tag,
                forSelectedItemURLs: [sourceURL],
                requestDirectoryURL: requestDirectoryURL
            ))
            return try XCTUnwrap(
                FinderVoiceIsolationRequestURL.request(from: requestURL, requestDirectoryURL: requestDirectoryURL)
            )
        }
        XCTAssertEqual(requests.map(\.action), [.extractAndCleanAudio, .cleanAudioInVideo])
        XCTAssertTrue(requests.allSatisfy { $0.sourceURL == sourceURL.standardizedFileURL })
    }
}

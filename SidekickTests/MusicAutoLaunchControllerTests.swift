import AppKit
import MediaPlayer
import XCTest

@MainActor
final class MusicAutoLaunchControllerTests: XCTestCase {
    private static let fixtureBundleIdentifier = "com.sidekick.tests.MusicLaunchFixture"

    func testBlockingDefaultsOffAndReplacementURLIsValidatedAndPersisted() throws {
        let fixture = try makeSettings()
        let settings = fixture.settings
        let defaults = fixture.defaults
        defer { fixture.remove() }

        XCTAssertFalse(settings.musicAutoLaunchBlockingEnabled)
        settings.musicAutoLaunchBlockingEnabled = true
        settings.musicAutoLaunchReplacementURL = URL(string: "https://music.youtube.com/")

        let restoredSettings = AppSettings(defaults: defaults)
        XCTAssertTrue(restoredSettings.musicAutoLaunchBlockingEnabled)
        XCTAssertEqual(
            restoredSettings.musicAutoLaunchReplacementURL?.absoluteString,
            "https://music.youtube.com/"
        )

        settings.musicAutoLaunchReplacementURL = URL(string: "javascript:alert(1)")
        XCTAssertEqual(
            settings.musicAutoLaunchReplacementURL?.absoluteString,
            "https://music.youtube.com/"
        )
        XCTAssertNil(AppSettings.validMusicAutoLaunchReplacementURL("https://user:pass@example.com"))
    }

    func testEnabledBlockerClosesMatchingApplicationLaunchedByWorkspace() async throws {
        let fixtureURL = Bundle(for: Self.self).bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent("musicLaunchFixture.app", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixtureURL.path))

        let fixture = try makeSettings()
        let settings = fixture.settings
        let replacementURL = try XCTUnwrap(URL(string: "https://music.youtube.com/"))
        settings.musicAutoLaunchBlockingEnabled = true
        settings.musicAutoLaunchReplacementURL = replacementURL
        defer { fixture.remove() }

        let workspace = NSWorkspace.shared
        let replacementOpened = expectation(description: "Replacement opens after the blocked app terminates")
        var openedReplacementURLs: [URL] = []
        let blocker = MusicAutoLaunchController(
            settings: settings,
            blockedBundleIdentifiers: [Self.fixtureBundleIdentifier],
            replacementOpener: { url in
                openedReplacementURLs.append(url)
                replacementOpened.fulfill()
                return true
            }
        )
        blocker.applySettings()

        var launchedApplication: NSRunningApplication?
        defer {
            blocker.stop()
            if let launchedApplication, !launchedApplication.isTerminated {
                _ = launchedApplication.forceTerminate()
            }
        }

        guard let application = await openMusicFixture(at: fixtureURL) else { return }
        launchedApplication = application
        XCTAssertEqual(application.bundleIdentifier, Self.fixtureBundleIdentifier)

        let terminated = expectation(description: "The matching launched application terminates")
        let observation = application.observe(\.isTerminated, options: [.new]) { _, change in
            if change.newValue == true {
                terminated.fulfill()
            }
        }
        defer { observation.invalidate() }

        if application.isTerminated {
            terminated.fulfill()
        } else {
            workspace.notificationCenter.post(
                name: NSWorkspace.didLaunchApplicationNotification,
                object: nil,
                userInfo: [NSWorkspace.applicationUserInfoKey: application]
            )
        }

        await fulfillment(of: [terminated], timeout: 5)
        await fulfillment(of: [replacementOpened], timeout: 5)
        XCTAssertTrue(application.isTerminated)
        XCTAssertEqual(openedReplacementURLs, [replacementURL])
    }

    func testReplacementIsNotOpenedWhenApplicationCancelsTermination() async throws {
        let fixtureURL = Bundle(for: Self.self).bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent("musicLaunchFixture.app", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixtureURL.path))

        let fixture = try makeSettings()
        let settings = fixture.settings
        settings.musicAutoLaunchBlockingEnabled = true
        settings.musicAutoLaunchReplacementURL = URL(string: "https://music.youtube.com/")
        defer { fixture.remove() }

        let workspace = NSWorkspace.shared
        let terminationCancelled = expectation(description: "Fixture cancels the termination request")
        let cancellationNotification = Notification.Name(
            "com.sidekick.tests.MusicLaunchFixture.terminationCancelled"
        )
        let cancellationObserver = DistributedNotificationCenter.default().addObserver(
            forName: cancellationNotification,
            object: nil,
            queue: .main
        ) { _ in
            terminationCancelled.fulfill()
        }
        defer { DistributedNotificationCenter.default().removeObserver(cancellationObserver) }

        let terminationRequestReturned = expectation(description: "Termination request returned")
        var openedReplacementURLs: [URL] = []
        let blocker = MusicAutoLaunchController(
            settings: settings,
            blockedBundleIdentifiers: [Self.fixtureBundleIdentifier],
            terminationRequester: { application in
                let wasRequested = application.terminate()
                terminationRequestReturned.fulfill()
                return wasRequested
            },
            replacementOpener: { url in
                openedReplacementURLs.append(url)
                return true
            }
        )
        blocker.applySettings()

        var launchedApplication: NSRunningApplication?
        defer {
            blocker.stop()
            if let launchedApplication, !launchedApplication.isTerminated {
                _ = launchedApplication.forceTerminate()
            }
        }

        guard let application = await openMusicFixture(
            at: fixtureURL,
            arguments: ["--cancel-termination"]
        ) else { return }
        launchedApplication = application
        XCTAssertEqual(application.bundleIdentifier, Self.fixtureBundleIdentifier)

        if !application.isTerminated {
            workspace.notificationCenter.post(
                name: NSWorkspace.didLaunchApplicationNotification,
                object: nil,
                userInfo: [NSWorkspace.applicationUserInfoKey: application]
            )
        }

        await fulfillment(of: [terminationCancelled, terminationRequestReturned], timeout: 5)
        XCTAssertFalse(application.isTerminated)
        XCTAssertTrue(openedReplacementURLs.isEmpty)
    }

    func testDefaultMediaKeyGuardRegistersWithMediaRemoteAndRestoresCommands() {
        let commandCenter = MPRemoteCommandCenter.shared()
        let commands = [
            commandCenter.playCommand,
            commandCenter.pauseCommand,
            commandCenter.togglePlayPauseCommand,
            commandCenter.stopCommand,
            commandCenter.nextTrackCommand,
            commandCenter.previousTrackCommand,
            commandCenter.skipForwardCommand,
            commandCenter.skipBackwardCommand
        ]
        let originalStates = commands.map(\.isEnabled)
        let guardController = MusicMediaKeyLaunchGuard()

        guard guardController.start() else {
            XCTFail("MediaRemote registration is unavailable.")
            return
        }
        defer { guardController.stop() }

        XCTAssertTrue(commands.allSatisfy(\.isEnabled))
        XCTAssertEqual(MusicMediaKeyLaunchGuard.consumeRemoteCommand(), .success)

        guardController.stop()
        XCTAssertEqual(commands.map(\.isEnabled), originalStates)
    }

    func testMediaKeyGuardRestoresCommandsWhenPrivateRegistrationIsUnavailable() {
        let commandCenter = MPRemoteCommandCenter.shared()
        let commands = [
            commandCenter.playCommand,
            commandCenter.pauseCommand,
            commandCenter.togglePlayPauseCommand
        ]
        let originalStates = commands.map(\.isEnabled)
        let guardController = MusicMediaKeyLaunchGuard(
            commandCenter: commandCenter,
            setEligibility: { _ in false }
        )

        XCTAssertFalse(guardController.start())
        XCTAssertEqual(commands.map(\.isEnabled), originalStates)
    }

    private func openMusicFixture(
        at url: URL,
        arguments: [String] = []
    ) async -> NSRunningApplication? {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        configuration.arguments = arguments
        do {
            return try await NSWorkspace.shared.openApplication(
                at: url,
                configuration: configuration
            )
        } catch {
            XCTFail("Could not launch Music fixture: \(error)")
            return nil
        }
    }

    private struct SettingsFixture {
        let settings: AppSettings
        let defaults: UserDefaults
        let suiteName: String

        func remove() {
            defaults.removePersistentDomain(forName: suiteName)
        }
    }

    private func makeSettings() throws -> SettingsFixture {
        let suiteName = "MusicAutoLaunchControllerTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        return SettingsFixture(
            settings: AppSettings(defaults: defaults),
            defaults: defaults,
            suiteName: suiteName
        )
    }
}

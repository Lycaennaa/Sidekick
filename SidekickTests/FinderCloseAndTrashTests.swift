import AppKit
import FinderSync
import XCTest

@MainActor
final class FinderCloseAndTrashTests: XCTestCase {
    func testMenuAppearsForRunningAppAndClosesItBeforeMovingItToTrash() async throws {
        let testDirectory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: testDirectory) }

        let applicationURL = testDirectory.appendingPathComponent("RunningFixture.app", isDirectory: true)
        try FileManager.default.copyItem(at: fixtureApplicationURL(), to: applicationURL)

        let workspace = NSWorkspace.shared
        let application = try await openApplication(at: applicationURL, workspace: workspace)
        XCTAssertTrue(
            FinderRunningApplicationLookup.applications(at: applicationURL)
                .contains { $0.processIdentifier == application.processIdentifier }
        )
        let alertMonitor = FinderOpenTrashAlertMonitor(
            onOpenTrashAlert: { _ in
                XCTFail("The monitor should only seed the selected app in this test.")
            },
            onGatekeeperWarning: { _ in
                XCTFail("No Gatekeeper warning should be handled in this test.")
            }
        )
        alertMonitor.start()
        defer { alertMonitor.stop() }
        alertMonitor.cacheSelectedApplication(at: applicationURL)
        XCTAssertEqual(alertMonitor.cachedApplicationURL, applicationURL.standardizedFileURL)
        defer {
            if !application.isTerminated {
                _ = application.forceTerminate()
            }
        }

        let finderSyncExtension = FinderSyncExtension()
        finderSyncExtension.integrationEnabledForTesting = true
        let menu = finderSyncExtension.menu(
            for: .contextualMenuForItems,
            targetedURL: applicationURL
        )
        XCTAssertEqual(
            menu?.items.map(\.title),
            ["Close and Move to Trash", "Force Quit and Move to Trash"]
        )
        XCTAssertTrue(menu?.items.allSatisfy { $0.target === finderSyncExtension } ?? false)

        let selectedItemExtension = FinderSyncExtension()
        selectedItemExtension.integrationEnabledForTesting = true
        let selectedItemMenu = selectedItemExtension.menu(
            for: .contextualMenuForItems,
            targetedURL: testDirectory,
            selectedItemURLs: [applicationURL]
        )
        XCTAssertEqual(
            FinderSyncExtension.selectedApplicationURL(
                targetedURL: testDirectory,
                selectedItemURLs: [applicationURL]
            ),
            applicationURL
        )
        XCTAssertEqual(
            selectedItemMenu?.items.map(\.title),
            ["Close and Move to Trash", "Force Quit and Move to Trash"]
        )
        XCTAssertTrue(selectedItemMenu?.items.allSatisfy { $0.target === selectedItemExtension } ?? false)

        let operationCompleted = expectation(description: "app moved to Trash after it quit")
        var operationResult: Result<URL, Error>?
        let controller = FinderCloseAndTrashController(
            workspace: workspace,
            confirmation: { context, completion in
                guard case .runningApplication(let applicationName, .closeNormally) = context else {
                    XCTFail("Expected a running app with a normal-close confirmation.")
                    return
                }
                XCTAssertFalse(applicationName.isEmpty)
                completion(true)
            },
            completion: { result in
                operationResult = result
                operationCompleted.fulfill()
            }
        )
        let requestURL = try XCTUnwrap(FinderCloseAndTrashRequestURL.make(for: applicationURL))
        controller.handle([requestURL])

        await fulfillment(of: [operationCompleted], timeout: 10)
        XCTAssertTrue(application.isTerminated)
        XCTAssertFalse(FileManager.default.fileExists(atPath: applicationURL.path))

        guard case .success(let trashedURL)? = operationResult else {
            XCTFail("The app was not moved to Trash: \(String(describing: operationResult))")
            return
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: trashedURL.path))
        try FileManager.default.removeItem(at: trashedURL)
    }

    func testForceQuitMovesRunningAppToTrash() async throws {
        let testDirectory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: testDirectory) }

        let applicationURL = testDirectory.appendingPathComponent("RunningFixture.app", isDirectory: true)
        try FileManager.default.copyItem(at: fixtureApplicationURL(), to: applicationURL)
        let workspace = NSWorkspace.shared
        let application = try await openApplication(at: applicationURL, workspace: workspace)
        var trashedURL: URL?
        defer {
            if !application.isTerminated {
                _ = application.forceTerminate()
            }
            if let trashedURL {
                try? FileManager.default.removeItem(at: trashedURL)
            }
        }

        let operationCompleted = expectation(description: "force quit app moved to Trash")
        var operationResult: Result<URL, Error>?
        let controller = FinderCloseAndTrashController(
            workspace: workspace,
            confirmation: { context, completion in
                guard case .runningApplication(let applicationName, .forceQuit) = context else {
                    XCTFail("Expected a running app with a force-quit confirmation.")
                    return
                }
                XCTAssertFalse(applicationName.isEmpty)
                completion(true)
            },
            completion: { result in
                operationResult = result
                operationCompleted.fulfill()
            }
        )
        let requestURL = try XCTUnwrap(
            FinderCloseAndTrashRequestURL.make(for: applicationURL, forceQuit: true)
        )
        controller.handle([requestURL])

        await fulfillment(of: [operationCompleted], timeout: 10)
        XCTAssertTrue(application.isTerminated)
        XCTAssertFalse(FileManager.default.fileExists(atPath: applicationURL.path))
        guard case .success(let recycledURL)? = operationResult else {
            XCTFail("The force-quit app was not moved to the Trash: \(String(describing: operationResult))")
            return
        }
        trashedURL = recycledURL
        XCTAssertTrue(FileManager.default.fileExists(atPath: recycledURL.path))
    }

    func testCurrentApplicationMovesToTrashBeforeItQuits() async throws {
        let testDirectory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: testDirectory) }

        let applicationURL = testDirectory.appendingPathComponent("RunningFixture.app", isDirectory: true)
        try FileManager.default.copyItem(at: fixtureApplicationURL(), to: applicationURL)
        let workspace = NSWorkspace.shared
        let application = try await openApplication(at: applicationURL, workspace: workspace)
        var trashedURL: URL?
        defer {
            if !application.isTerminated {
                _ = application.forceTerminate()
            }
            if let trashedURL {
                try? FileManager.default.removeItem(at: trashedURL)
            }
        }

        let operationCompleted = expectation(description: "current app moved to Trash")
        let terminationCompleted = expectation(description: "current app quit after the move")
        let observation = application.observe(\.isTerminated, options: [.new]) { application, _ in
            guard application.isTerminated else { return }
            Task { @MainActor in
                terminationCompleted.fulfill()
            }
        }
        var operationResult: Result<URL, Error>?
        var requestedTerminationAfterMove = false
        let controller = FinderCloseAndTrashController(
            workspace: workspace,
            confirmation: { context, completion in
                guard case .currentApplication(action: .closeNormally) = context else {
                    XCTFail("Expected a normal-close confirmation for Sidekick.")
                    return
                }
                completion(true)
            },
            completion: { result in
                operationResult = result
                operationCompleted.fulfill()
            },
            currentProcessIdentifier: application.processIdentifier,
            terminateCurrentApplication: { forceQuit in
                XCTAssertFalse(forceQuit)
                XCTAssertFalse(application.isTerminated)
                XCTAssertFalse(FileManager.default.fileExists(atPath: applicationURL.path))
                requestedTerminationAfterMove = true
                _ = application.terminate()
            }
        )
        let requestURL = try XCTUnwrap(FinderCloseAndTrashRequestURL.make(for: applicationURL))
        controller.handle([requestURL])

        await fulfillment(of: [operationCompleted, terminationCompleted], timeout: 10)
        withExtendedLifetime(observation) {}
        XCTAssertTrue(requestedTerminationAfterMove)
        XCTAssertTrue(application.isTerminated)
        XCTAssertFalse(FileManager.default.fileExists(atPath: applicationURL.path))

        guard case .success(let recycledURL)? = operationResult else {
            XCTFail("The current app was not moved to Trash: \(String(describing: operationResult))")
            return
        }
        trashedURL = recycledURL
        XCTAssertTrue(FileManager.default.fileExists(atPath: recycledURL.path))
    }

    func testMenuOmitsClosedApp() throws {
        let testDirectory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: testDirectory) }

        let applicationURL = testDirectory.appendingPathComponent("ClosedFixture.app", isDirectory: true)
        try FileManager.default.copyItem(at: fixtureApplicationURL(), to: applicationURL)
        XCTAssertTrue(FinderRunningApplicationLookup.isApplicationBundle(applicationURL))
        XCTAssertTrue(FinderRunningApplicationLookup.applications(at: applicationURL).isEmpty)

        let menu = FinderSyncExtension().menu(
            for: .contextualMenuForItems,
            targetedURL: applicationURL
        )
        XCTAssertNil(menu)
    }

    func testOnlyApplicationsExtensionBundleIsAuthoritative() throws {
        let installedExtensionURL = URL(
            fileURLWithPath: "/Applications/Sidekick.app/Contents/PlugIns/sidekickFinderSyncExtension.appex",
            isDirectory: true
        )
        XCTAssertTrue(
            FinderSyncExtension.isAuthoritativeInstallation(
                extensionBundleURL: installedExtensionURL
            )
        )

        let developmentExtensionURL = try fixtureApplicationURL()
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("PlugIns", isDirectory: true)
            .appendingPathComponent("sidekickFinderSyncExtension.appex", isDirectory: true)
        XCTAssertFalse(
            FinderSyncExtension.isAuthoritativeInstallation(
                extensionBundleURL: developmentExtensionURL
            )
        )
    }

    func testHostApplicationURLResolvesFromFinderSyncExtensionBundleLocation() throws {
        let hostApplicationURL = try fixtureApplicationURL()
        let extensionBundleURL = hostApplicationURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("PlugIns", isDirectory: true)
            .appendingPathComponent("sidekickFinderSyncExtension.appex", isDirectory: true)

        XCTAssertEqual(
            FinderSyncExtension.hostApplicationURL(from: extensionBundleURL),
            hostApplicationURL.standardizedFileURL
        )
    }

    func testHostApplicationURLResolutionDoesNotReadContainingBundleMetadata() {
        let extensionBundleURL = URL(
            fileURLWithPath: "/Applications/UnavailableMetadata.app/Contents/PlugIns/extension.appex",
            isDirectory: true
        )
        XCTAssertEqual(
            FinderSyncExtension.hostApplicationURL(from: extensionBundleURL)?.path,
            "/Applications/UnavailableMetadata.app"
        )
    }

    func testRequestURLCreationDefersBundleValidationToSidekick() throws {
        let selectedApplicationURL = URL(
            fileURLWithPath: "/SidekickMetadataUnavailable.app",
            isDirectory: true
        )
        let requestURL = try XCTUnwrap(FinderCloseAndTrashRequestURL.make(for: selectedApplicationURL))
        XCTAssertNil(FinderCloseAndTrashRequestURL.request(from: requestURL))
    }

    func testRequestURLRoundTripsAppBundleAndForceQuitModeAndRejectsExtraParameters() throws {
        let applicationURL = try fixtureApplicationURL()
        let requestURL = try XCTUnwrap(FinderCloseAndTrashRequestURL.make(for: applicationURL))
        let request = try XCTUnwrap(FinderCloseAndTrashRequestURL.request(from: requestURL))
        XCTAssertEqual(request.applicationURL, applicationURL.standardizedFileURL)
        XCTAssertFalse(request.forceQuit)

        let forceQuitURL = try XCTUnwrap(
            FinderCloseAndTrashRequestURL.make(for: applicationURL, forceQuit: true)
        )
        let forceQuitRequest = try XCTUnwrap(FinderCloseAndTrashRequestURL.request(from: forceQuitURL))
        XCTAssertEqual(forceQuitRequest.applicationURL, applicationURL.standardizedFileURL)
        XCTAssertTrue(forceQuitRequest.forceQuit)

        var components = try XCTUnwrap(URLComponents(url: requestURL, resolvingAgainstBaseURL: false))
        components.queryItems?.append(URLQueryItem(name: "unexpected", value: "value"))
        XCTAssertNil(FinderCloseAndTrashRequestURL.request(from: try XCTUnwrap(components.url)))
    }

    func testSelectionCacheRequestURLRoundTripsValidatedAppBundle() throws {
        let applicationURL = try fixtureApplicationURL()
        let requestURL = try XCTUnwrap(FinderSelectionCacheRequestURL.make(for: applicationURL))

        XCTAssertEqual(
            FinderSelectionCacheRequestURL.applicationURL(from: requestURL),
            applicationURL.standardizedFileURL
        )

        var components = try XCTUnwrap(URLComponents(url: requestURL, resolvingAgainstBaseURL: false))
        components.queryItems?.append(URLQueryItem(name: "unexpected", value: "value"))
        XCTAssertNil(
            FinderSelectionCacheRequestURL.applicationURL(from: try XCTUnwrap(components.url))
        )
    }

    private func fixtureApplicationURL() throws -> URL {
        let url = Bundle(for: Self.self).bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent("musicLaunchFixture.app", isDirectory: true)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: url.path])
        }
        return url
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Finder Close and Trash Tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func openApplication(
        at url: URL,
        workspace: NSWorkspace
    ) async throws -> NSRunningApplication {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        return try await workspace.openApplication(at: url, configuration: configuration)
    }
}

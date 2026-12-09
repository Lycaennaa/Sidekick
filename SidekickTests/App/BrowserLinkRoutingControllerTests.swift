import AppKit
import XCTest

@MainActor
final class BrowserLinkRoutingControllerTests: XCTestCase {
    func testNewerDefaultChosenDuringConsentIsNotReplaced() throws {
        let setup = try makeSettings()
        defer { setup.defaults.removePersistentDomain(forName: setup.suiteName) }
        let settings = setup.settings
        let workspace = FakeLinkRoutingWorkspace()
        let previousBrowser = URL(fileURLWithPath: "/Applications/Previous Browser.app", isDirectory: true)
        let newerBrowser = URL(fileURLWithPath: "/Applications/Newer Browser.app", isDirectory: true)
        workspace.defaultApplications = ["http": previousBrowser, "https": previousBrowser]

        let controller = BrowserLinkRoutingController(
            settings: settings,
            cleaner: try makeCleaner(),
            workspace: workspace
        )
        controller.setEnabled(true)

        XCTAssertTrue(controller.isChanging)
        XCTAssertEqual(workspace.pendingChanges.count, 1)

        workspace.defaultApplications["http"] = newerBrowser
        workspace.completeNextChange(applyRequestedApplication: false)

        XCTAssertFalse(settings.linkRoutingEnabled)
        XCTAssertEqual(workspace.defaultApplications["http"], newerBrowser)
        XCTAssertEqual(workspace.defaultApplications["https"], previousBrowser)
        XCTAssertNil(settings.linkRoutingPreviousHTTPApplicationPath)
        XCTAssertNil(settings.linkRoutingPreviousHTTPSApplicationPath)
    }

    func testNewerHTTPSDefaultChosenWhileHTTPConsentIsPendingIsPreserved() throws {
        let setup = try makeSettings()
        defer { setup.defaults.removePersistentDomain(forName: setup.suiteName) }
        let previousBrowser = URL(fileURLWithPath: "/Applications/Previous Browser.app", isDirectory: true)
        let newerBrowser = URL(fileURLWithPath: "/Applications/Newer Browser.app", isDirectory: true)
        let workspace = FakeLinkRoutingWorkspace()
        workspace.defaultApplications = ["http": previousBrowser, "https": previousBrowser]
        let controller = BrowserLinkRoutingController(
            settings: setup.settings,
            cleaner: try makeCleaner(),
            workspace: workspace
        )

        controller.setEnabled(true)
        XCTAssertEqual(workspace.pendingChanges.first?.scheme, "http")
        workspace.defaultApplications["https"] = newerBrowser
        workspace.completeNextChange()

        XCTAssertFalse(setup.settings.linkRoutingEnabled)
        XCTAssertEqual(workspace.pendingChanges.map(\.scheme), ["http"])
        workspace.completeNextChange()

        XCTAssertFalse(setup.settings.linkRoutingEnabled)
        XCTAssertEqual(workspace.defaultApplications["http"], previousBrowser)
        XCTAssertEqual(workspace.defaultApplications["https"], newerBrowser)
        XCTAssertNil(setup.settings.linkRoutingPreviousHTTPApplicationPath)
        XCTAssertNil(setup.settings.linkRoutingPreviousHTTPSApplicationPath)
    }

    func testEnableRollbackRestoresOnlySchemesChangedByEnable() throws {
        let setup = try makeSettings()
        defer { setup.defaults.removePersistentDomain(forName: setup.suiteName) }
        let savedBrowser = URL(fileURLWithPath: "/Applications/Saved Browser.app", isDirectory: true)
        let previousHTTPSBrowser = URL(fileURLWithPath: "/Applications/HTTPS Browser.app", isDirectory: true)
        let workspace = FakeLinkRoutingWorkspace()
        workspace.defaultApplications = [
            "http": workspace.sidekickApplicationURL,
            "https": previousHTTPSBrowser
        ]
        setup.settings.setLinkRouting(
            enabled: false,
            previousHTTPPath: savedBrowser.path,
            previousHTTPSPath: nil
        )
        let controller = BrowserLinkRoutingController(
            settings: setup.settings,
            cleaner: try makeCleaner(),
            workspace: workspace
        )

        controller.setEnabled(true)
        XCTAssertEqual(workspace.pendingChanges.first?.scheme, "https")
        workspace.completeNextChange(
            error: NSError(domain: "LinkRoutingControllerTests", code: 2),
            applyRequestedApplication: false
        )

        XCTAssertFalse(setup.settings.linkRoutingEnabled)
        XCTAssertEqual(workspace.defaultApplications["http"], workspace.sidekickApplicationURL)
        XCTAssertEqual(workspace.defaultApplications["https"], previousHTTPSBrowser)
        XCTAssertEqual(setup.settings.linkRoutingPreviousHTTPApplicationPath, savedBrowser.path)
        XCTAssertNil(setup.settings.linkRoutingPreviousHTTPSApplicationPath)
        XCTAssertTrue(workspace.pendingChanges.isEmpty)
    }

    func testNewerDefaultChosenWhileRestoringIsPreserved() throws {
        let setup = try makeSettings()
        defer { setup.defaults.removePersistentDomain(forName: setup.suiteName) }
        let settings = setup.settings
        let workspace = FakeLinkRoutingWorkspace()
        let previousBrowser = URL(fileURLWithPath: "/Applications/Previous Browser.app", isDirectory: true)
        let newerBrowser = URL(fileURLWithPath: "/Applications/Newer Browser.app", isDirectory: true)
        workspace.defaultApplications = [
            "http": workspace.sidekickApplicationURL,
            "https": workspace.sidekickApplicationURL
        ]
        settings.setLinkRouting(
            enabled: true,
            previousHTTPPath: previousBrowser.path,
            previousHTTPSPath: previousBrowser.path
        )

        let controller = BrowserLinkRoutingController(
            settings: settings,
            cleaner: try makeCleaner(),
            workspace: workspace
        )
        controller.setEnabled(false)

        workspace.defaultApplications["http"] = newerBrowser
        workspace.completeNextChange(applyRequestedApplication: false)
        XCTAssertEqual(workspace.pendingChanges.count, 1)
        workspace.completeNextChange()

        XCTAssertFalse(settings.linkRoutingEnabled)
        XCTAssertEqual(workspace.defaultApplications["http"], newerBrowser)
        XCTAssertEqual(workspace.defaultApplications["https"], previousBrowser)
        XCTAssertNil(settings.linkRoutingPreviousHTTPApplicationPath)
        XCTAssertNil(settings.linkRoutingPreviousHTTPSApplicationPath)
    }

    func testDeniedRestoreKeepsSidekickDefaultAndForwardsWithoutPicker() throws {
        let setup = try makeSettings()
        defer { setup.defaults.removePersistentDomain(forName: setup.suiteName) }
        let settings = setup.settings
        let workspace = FakeLinkRoutingWorkspace()
        let previousBrowser = URL(fileURLWithPath: "/Applications/Previous Browser.app", isDirectory: true)
        workspace.defaultApplications = [
            "http": workspace.sidekickApplicationURL,
            "https": workspace.sidekickApplicationURL
        ]
        settings.setLinkRouting(
            enabled: true,
            previousHTTPPath: previousBrowser.path,
            previousHTTPSPath: previousBrowser.path
        )

        let controller = BrowserLinkRoutingController(
            settings: settings,
            cleaner: try makeCleaner(),
            workspace: workspace
        )
        controller.setEnabled(false)
        let denied = NSError(domain: "LinkRoutingControllerTests", code: 1)
        workspace.completeNextChange(error: denied, applyRequestedApplication: false)
        workspace.completeNextChange(error: denied, applyRequestedApplication: false)

        XCTAssertFalse(settings.linkRoutingEnabled)
        XCTAssertEqual(workspace.defaultApplications["https"], workspace.sidekickApplicationURL)
        XCTAssertEqual(
            settings.linkRoutingPreviousHTTPSApplicationPath,
            previousBrowser.path
        )

        let link = try XCTUnwrap(URL(string: "https://example.com/page?utm_source=mail"))
        controller.handleIncoming([link])

        XCTAssertEqual(workspace.opened.count, 1)
        XCTAssertEqual(workspace.opened[0].applicationURL, previousBrowser)
        XCTAssertEqual(workspace.opened[0].urls.first?.absoluteString, "https://example.com/page")
    }

    func testUnregisteredDebugCopyExplainsHowToRetry() throws {
        let setup = try makeSettings()
        defer { setup.defaults.removePersistentDomain(forName: setup.suiteName) }
        let workspace = FakeLinkRoutingWorkspace()
        workspace.registeredApplicationURLs = ["http": [], "https": []]
        let controller = BrowserLinkRoutingController(
            settings: setup.settings,
            cleaner: try makeCleaner(),
            workspace: workspace
        )

        controller.setEnabled(true)

        XCTAssertFalse(controller.isChanging)
        XCTAssertFalse(setup.settings.linkRoutingEnabled)
        XCTAssertTrue(workspace.pendingChanges.isEmpty)
        XCTAssertTrue(controller.statusDescription.contains("does not list this Sidekick copy"))
        XCTAssertTrue(controller.statusDescription.contains(workspace.sidekickApplicationURL.path))
        XCTAssertTrue(controller.statusDescription.contains("Move Sidekick.app to /Applications"))
    }

    func testSameBundleIdentifierAtOtherPathShowsResolvedSidekickCopy() throws {
        let setup = try makeSettings()
        defer { setup.defaults.removePersistentDomain(forName: setup.suiteName) }
        let workspace = FakeLinkRoutingWorkspace()
        let previousBrowser = URL(fileURLWithPath: "/Applications/Previous Browser.app", isDirectory: true)
        let otherSidekickCopy = URL(fileURLWithPath: "/Applications/Sidekick Other Copy.app", isDirectory: true)
        workspace.defaultApplications = ["http": previousBrowser, "https": previousBrowser]
        workspace.bundleIdentifiersByPath[workspace.sidekickApplicationURL.path] = "com.example.sidekick"
        workspace.bundleIdentifiersByPath[otherSidekickCopy.path] = "com.example.sidekick"
        let controller = BrowserLinkRoutingController(
            settings: setup.settings,
            cleaner: try makeCleaner(),
            workspace: workspace
        )

        controller.setEnabled(true)
        workspace.defaultApplications["http"] = otherSidekickCopy
        workspace.completeNextChange(applyRequestedApplication: false)

        XCTAssertFalse(setup.settings.linkRoutingEnabled)
        XCTAssertTrue(controller.statusDescription.contains(otherSidekickCopy.path))
        XCTAssertTrue(controller.statusDescription.contains(workspace.sidekickApplicationURL.path))
        XCTAssertTrue(controller.statusDescription.contains("same bundle identifier"))
    }

    private func makeSettings() throws -> (settings: AppSettings, defaults: UserDefaults, suiteName: String) {
        let suiteName = "BrowserLinkRoutingControllerTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        return (AppSettings(defaults: defaults), defaults, suiteName)
    }

    private func makeCleaner() throws -> ClearURLsURLCleaner {
        let data = Data(#"{"providers":{"globalRules":{"urlPattern":".*","rules":["utm_source"]}}}"#.utf8)
        return ClearURLsURLCleaner(ruleSet: try ClearURLsRuleSet(data: data))
    }
}

@MainActor
private final class FakeLinkRoutingWorkspace: LinkRoutingWorkspace {
    struct PendingChange {
        let applicationURL: URL
        let scheme: String
        let completion: @MainActor (Error?) -> Void
    }

    struct OpenedLinks {
        let urls: [URL]
        let applicationURL: URL
    }

    let sidekickApplicationURL = URL(fileURLWithPath: "/Applications/Sidekick.app", isDirectory: true)
    var defaultApplications: [String: URL] = [:]
    var pendingChanges: [PendingChange] = []
    var opened: [OpenedLinks] = []
    var registeredApplicationURLs: [String: [URL]] = [:]
    var bundleIdentifiersByPath: [String: String] = [:]

    func registerSidekickApplication() -> Error? {
        nil
    }

    func applicationURLs(forScheme scheme: String) -> [URL] {
        registeredApplicationURLs[scheme] ?? [sidekickApplicationURL]
    }

    func bundleIdentifier(forApplicationAt applicationURL: URL) -> String? {
        bundleIdentifiersByPath[applicationURL.path]
    }

    func defaultApplicationURL(forScheme scheme: String) -> URL? {
        defaultApplications[scheme]
    }

    func setDefaultApplication(
        at applicationURL: URL,
        forScheme scheme: String,
        completion: @escaping @MainActor (Error?) -> Void
    ) {
        pendingChanges.append(PendingChange(
            applicationURL: applicationURL,
            scheme: scheme,
            completion: completion
        ))
    }

    func open(
        _ urls: [URL],
        in applicationURL: URL,
        arguments: [String],
        createsNewApplicationInstance: Bool,
        completion: @escaping @MainActor (Error?) -> Void
    ) {
        opened.append(OpenedLinks(urls: urls, applicationURL: applicationURL))
        completion(nil)
    }

    func openUsingCurrentDefault(
        _ url: URL,
        completion: @escaping @MainActor (Error?) -> Void
    ) {
        completion(nil)
    }

    func completeNextChange(error: Error? = nil, applyRequestedApplication: Bool = true) {
        guard !pendingChanges.isEmpty else {
            XCTFail("No default-browser change is waiting for completion.")
            return
        }
        let change = pendingChanges.removeFirst()
        if error == nil && applyRequestedApplication {
            defaultApplications[change.scheme] = change.applicationURL
        }
        change.completion(error)
    }
}

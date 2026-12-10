import AppKit
import Foundation
import XCTest
@MainActor
final class AppLauncherPlatformTests: XCTestCase {
    func testDefaultLaunchServicesCatalogFindsFinder() async {
        let catalog = AppLauncherCatalog()
        let finderFound = expectation(description: "LaunchServices catalog includes Finder")
        catalog.onApplicationsChanged = { applications in
            if applications.contains(where: { $0.bundleIdentifier == "com.apple.finder" }) {
                finderFound.fulfill()
            }
        }

        catalog.start()
        await fulfillment(of: [finderFound], timeout: 30)
        catalog.stop()
    }

    func testCatalogExcludesEmbeddedElectronHelpersButKeepsParentApp() {
        let helperURL = URL(fileURLWithPath:
            "/Applications/Visual Studio Code.app/Contents/Frameworks/Visual Studio Code Helper (Renderer).app"
        )
        XCTAssertTrue(LaunchServicesApplicationDiscovery.shouldExcludeHelperApplication(
            at: helperURL,
            names: ["Visual Studio Code Helper (Renderer)"],
            isBackgroundOnly: false
        ))

        let appURL = URL(fileURLWithPath: "/Applications/Visual Studio Code.app")
        XCTAssertFalse(LaunchServicesApplicationDiscovery.shouldExcludeHelperApplication(
            at: appURL,
            names: ["Visual Studio Code"],
            isBackgroundOnly: false
        ))
    }

    func testCatalogExcludesDerivedDataAndWorktreeAppsButKeepsInstalledApps() {
        let generatedApps = [
            URL(fileURLWithPath:
                "/Users/example/Library/Developer/Xcode/DerivedData/Sidekick/Build/Products/Debug/Sidekick.app"
            ),
            URL(fileURLWithPath:
                "/Users/example/.t3/worktrees/Sidekick/build/Debug/Sidekick.app"
            )
        ]
        for url in generatedApps {
            XCTAssertTrue(LaunchServicesApplicationDiscovery.shouldExcludeDevelopmentBuildApplication(at: url))
        }

        let installedApp = URL(fileURLWithPath: "/Applications/Safari.app")
        XCTAssertFalse(LaunchServicesApplicationDiscovery.shouldExcludeDevelopmentBuildApplication(at: installedApp))
    }

    func testDefaultWorkspaceOpenerOpensFinder() async throws {
        let finder = try finderApplication()
        try await WorkspaceAppLauncherApplicationOpener().open(finder)

        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: finder.url.path))
        XCTAssertEqual(finder.bundleIdentifier, "com.apple.finder")
    }

    func testStoppedLaunchDoesNotPresentStaleOpenFailure() async {
        let suiteName = "AppLauncherLaunchOwnershipTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let opener = SuspendedAppLauncherOpener()
        let feature = AppLauncherFeature(settings: AppSettings(defaults: defaults), opener: opener)
        let openStarted = expectation(description: "open request suspended")
        opener.onOpenStarted = { openStarted.fulfill() }
        var failureCount = 0
        feature.onLaunchFailure = { _ in failureCount += 1 }

        feature.launch(AppLauncherApplication(
            url: URL(fileURLWithPath: "/Applications/Removed.app"),
            name: "Removed",
            bundleIdentifier: "com.example.removed"
        ))
        await fulfillment(of: [openStarted], timeout: 2)

        feature.stop()
        opener.failPendingOpen()
        await Task.yield()

        XCTAssertEqual(failureCount, 0)
    }
    func testDiscoveryRetriesBundleWhenExecutableAppears() async throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let bundleURL = temporaryDirectory.appendingPathComponent("Partial.app", isDirectory: true)
        try makeApplicationBundle(
            at: bundleURL,
            bundleName: "Partial",
            displayName: "Partial",
            bundleIdentifier: "com.example.partial",
            includingExecutable: false
        )

        let discovery = LaunchServicesApplicationDiscovery()
        let firstScan = await discovery.refreshApplications(for: [bundleURL])
        XCTAssertTrue(firstScan.isEmpty)

        let executableURL = bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("MacOS", isDirectory: true)
            .appendingPathComponent("Partial")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executableURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: executableURL.path
        )

        let secondScan = await discovery.refreshApplications(for: [bundleURL])
        XCTAssertEqual(secondScan.map { $0.bundleIdentifier }, ["com.example.partial"])
    }

    func testRegisteredSnapshotIsSupplementedByNestedInstalledApps() async throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let nestedApplicationURL = temporaryDirectory
            .appendingPathComponent("Xcode.app", isDirectory: true)
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Developer", isDirectory: true)
            .appendingPathComponent("Applications", isDirectory: true)
            .appendingPathComponent("Simulator.app", isDirectory: true)
        try makeApplicationBundle(
            at: nestedApplicationURL,
            bundleName: "Simulator",
            displayName: "Simulator",
            bundleIdentifier: "com.example.simulator",
            includingExecutable: true
        )

        XCTAssertFalse(LaunchServicesApplicationDiscovery.shouldExcludeHelperApplication(
            at: nestedApplicationURL,
            names: ["Simulator"],
            isBackgroundOnly: false
        ))

        let discovery = LaunchServicesApplicationDiscovery()
        let installedURLs = await discovery.installedApplicationURLs(under: [temporaryDirectory])
        let combinedURLs = try XCTUnwrap(
            LaunchServicesApplicationDiscovery.combinedApplicationURLs(
                registered: [URL(fileURLWithPath: "/Applications/RegisteredOnly.app")],
                installed: installedURLs
            )
        )
        let applications = await discovery.refreshApplications(for: combinedURLs)
        XCTAssertTrue(applications.contains { $0.bundleIdentifier == "com.example.simulator" })
    }

    func testMaterializedBundleRefreshesWhenInfoPlistChangesInPlace() async throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let bundleURL = temporaryDirectory.appendingPathComponent("Renamed.app", isDirectory: true)
        try makeApplicationBundle(
            at: bundleURL,
            bundleName: "Before Update",
            displayName: "Before Update",
            bundleIdentifier: "com.example.renamed",
            includingExecutable: true
        )

        let discovery = LaunchServicesApplicationDiscovery()
        let firstScan = await discovery.refreshApplications(for: [bundleURL])
        XCTAssertEqual(firstScan.first?.name, "Before Update")

        try makeApplicationBundle(
            at: bundleURL,
            bundleName: "After In Place Update",
            displayName: "After In Place Update",
            bundleIdentifier: "com.example.renamed",
            includingExecutable: true
        )

        let secondScan = await discovery.refreshApplications(for: [bundleURL])
        XCTAssertEqual(secondScan.first?.name, "After In Place Update")
    }

    private func finderApplication() throws -> AppLauncherApplication {
        let url = try XCTUnwrap(
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder")
        )
        let bundle = try XCTUnwrap(Bundle(url: url))
        return AppLauncherApplication(
            url: url,
            name: (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? "Finder",
            bundleIdentifier: "com.apple.finder"
        )
    }

    private func makeApplicationBundle(
        at bundleURL: URL,
        bundleName: String,
        displayName: String,
        bundleIdentifier: String,
        includingExecutable: Bool
    ) throws {
        let contentsURL = bundleURL.appendingPathComponent("Contents", isDirectory: true)
        let executableDirectoryURL = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        try FileManager.default.createDirectory(
            at: executableDirectoryURL,
            withIntermediateDirectories: true
        )

        let info: [String: String] = [
            "CFBundleIdentifier": bundleIdentifier,
            "CFBundleName": bundleName,
            "CFBundleDisplayName": displayName,
            "CFBundleExecutable": bundleURL.deletingPathExtension().lastPathComponent,
            "CFBundlePackageType": "APPL"
        ]
        let infoData = try PropertyListSerialization.data(
            fromPropertyList: info,
            format: .xml,
            options: 0
        )
        try infoData.write(to: contentsURL.appendingPathComponent("Info.plist"), options: .atomic)

        guard includingExecutable else { return }
        let executableURL = executableDirectoryURL.appendingPathComponent(
            bundleURL.deletingPathExtension().lastPathComponent
        )
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executableURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: executableURL.path
        )
    }
}

@MainActor
private final class SuspendedAppLauncherOpener: AppLauncherApplicationOpening {
    var onOpenStarted: (() -> Void)?
    private var continuation: CheckedContinuation<Void, Error>?

    func open(_ application: AppLauncherApplication) async throws {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            onOpenStarted?()
        }
    }

    func failPendingOpen() {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(throwing: NSError(domain: "AppLauncherTests", code: 1))
    }
}

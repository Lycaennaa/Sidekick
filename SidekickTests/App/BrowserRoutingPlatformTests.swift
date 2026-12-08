import AppKit
import XCTest

@MainActor
final class BrowserRoutingPlatformTests: XCTestCase {
    func testSystemWorkspaceResolvesTheHTTPSDefaultWithRealLaunchServices() throws {
        let workspace = SystemLinkRoutingWorkspace()
        let applicationURL = try XCTUnwrap(workspace.defaultApplicationURL(forScheme: "https"))

        XCTAssertTrue(FileManager.default.fileExists(atPath: applicationURL.path))
    }

    func testDefaultBrowserCatalogRecognizesRegisteredSafari() {
        let applications = BrowserCatalog().discover()

        XCTAssertTrue(applications.contains { $0.family == .safari })
    }
}

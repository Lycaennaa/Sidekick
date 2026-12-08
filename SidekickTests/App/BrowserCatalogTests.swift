import Foundation
import XCTest

@MainActor
final class BrowserCatalogTests: XCTestCase {
    func testMullvadBrowserUsesFirefoxPrivateLaunch() throws {
        let definition = try XCTUnwrap(BrowserCatalog.definition(
            bundleIdentifier: "net.mullvad.mullvad-browser",
            displayName: "Mullvad Browser"
        ))

        XCTAssertEqual(definition.family, .mullvad)
        XCTAssertEqual(definition.privateArguments, ["--private-window"])
    }

    func testBraveBrowserOffersOnlyDefaultAndPrivateDestinations() throws {
        let definition = try XCTUnwrap(BrowserCatalog.definition(
            bundleIdentifier: "com.brave.Browser",
            displayName: "Brave Browser"
        ))
        let browser = BrowserApplication(
            applicationURL: URL(fileURLWithPath: "/Applications/Brave Browser.app", isDirectory: true),
            bundleIdentifier: "com.brave.Browser",
            name: "Brave Browser",
            family: definition.family,
            privateArguments: definition.privateArguments
        )

        XCTAssertEqual(browser.destinations.map(\.title), ["Default", "Private"])
        XCTAssertEqual(browser.destinations.map(\.launchArguments), [[], ["--incognito"]])
    }

    func testBraveVariantsGetDistinctPickerNames() {
        XCTAssertEqual(
            BrowserCatalog.displayName(
                for: "Brave Browser",
                family: .brave,
                bundleIdentifier: "com.brave.Browser.beta"
            ),
            "Brave Browser Beta"
        )
        XCTAssertEqual(
            BrowserCatalog.displayName(
                for: "Brave Browser",
                family: .braveOrigin,
                bundleIdentifier: "com.brave.Browser.origin"
            ),
            "Brave Origin"
        )
    }
}
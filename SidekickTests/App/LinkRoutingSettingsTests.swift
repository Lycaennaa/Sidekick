import XCTest

@MainActor
final class LinkRoutingSettingsTests: XCTestCase {
    func testRoutingDefaultsOffAndPreviousApplicationsPersist() throws {
        let suiteName = "LinkRoutingSettingsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertFalse(settings.linkRoutingEnabled)

        settings.setLinkRouting(
            enabled: true,
            previousHTTPPath: "/Applications/Previous HTTP Browser.app",
            previousHTTPSPath: "/Applications/Previous HTTPS Browser.app"
        )

        let restored = AppSettings(defaults: defaults)
        XCTAssertTrue(restored.linkRoutingEnabled)
        XCTAssertEqual(
            restored.linkRoutingPreviousHTTPApplicationPath,
            "/Applications/Previous HTTP Browser.app"
        )
        XCTAssertEqual(
            restored.linkRoutingPreviousHTTPSApplicationPath,
            "/Applications/Previous HTTPS Browser.app"
        )

        restored.setLinkRouting(enabled: false, previousHTTPPath: nil, previousHTTPSPath: nil)
        XCTAssertFalse(restored.linkRoutingEnabled)
        XCTAssertNil(restored.linkRoutingPreviousHTTPApplicationPath)
        XCTAssertNil(restored.linkRoutingPreviousHTTPSApplicationPath)
    }

    func testBrowserVisibilityPersistsByBundleIdentifier() throws {
        let suiteName = "LinkRoutingBrowserVisibilityTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertTrue(settings.isLinkRoutingBrowserVisible(bundleIdentifier: "com.brave.Browser"))
        settings.setLinkRoutingBrowserVisible(false, bundleIdentifier: "com.brave.Browser")
        XCTAssertFalse(settings.isLinkRoutingBrowserVisible(bundleIdentifier: "com.brave.browser"))

        let restored = AppSettings(defaults: defaults)
        XCTAssertFalse(restored.isLinkRoutingBrowserVisible(bundleIdentifier: "com.brave.Browser"))
        restored.setLinkRoutingBrowserVisible(true, bundleIdentifier: "com.brave.Browser")
        XCTAssertTrue(restored.isLinkRoutingBrowserVisible(bundleIdentifier: "com.brave.Browser"))
    }
}

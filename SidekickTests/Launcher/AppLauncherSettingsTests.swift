import Carbon.HIToolbox
import XCTest

@MainActor
final class AppLauncherSettingsTests: XCTestCase {
    func testShortcutDefaultsToOptionSpaceAndPersistsCustomChord() throws {
        let suiteName = "AppLauncherSettingsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.appLauncherShortcut.displayName, "⌥Space")

        let customShortcut = try XCTUnwrap(GlobalHotKey.Shortcut.recorded(
            keyCode: UInt32(kVK_ANSI_8),
            modifiers: UInt32(cmdKey | controlKey),
            keyName: "8"
        ))
        var changeCount = 0
        settings.onChange = { changeCount += 1 }
        settings.appLauncherShortcut = customShortcut

        XCTAssertEqual(changeCount, 1)
        XCTAssertEqual(AppSettings(defaults: defaults).appLauncherShortcut, customShortcut)
    }

    func testHiddenApplicationPathsDefaultEmptyAndPersist() throws {
        let suiteName = "AppLauncherHiddenAppsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertTrue(settings.appLauncherHiddenApplicationPaths.isEmpty)

        let hiddenPaths: Set<String> = ["/Applications/Example.app"]
        settings.appLauncherHiddenApplicationPaths = hiddenPaths
        XCTAssertEqual(AppSettings(defaults: defaults).appLauncherHiddenApplicationPaths, hiddenPaths)
    }

    func testSpaceKeyCanBeRecordedAndRendersByName() throws {
        let shortcut = try XCTUnwrap(GlobalHotKey.Shortcut.recorded(
            keyCode: UInt32(kVK_Space),
            modifiers: UInt32(optionKey),
            keyName: " "
        ))

        XCTAssertEqual(shortcut, .appLauncher)
        XCTAssertEqual(shortcut.displayName, "⌥Space")
    }
}

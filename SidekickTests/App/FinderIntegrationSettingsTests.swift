import Foundation
import XCTest

final class FinderIntegrationSettingsTests: XCTestCase {
    func testFinderExtensionReadsTheSavedHostPreferenceAndDefaultsOn() throws {
        let workspaceRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let temporaryRoot = workspaceRoot
            .appendingPathComponent("build", isDirectory: true)
            .appendingPathComponent("test-tmp", isDirectory: true)
            .appendingPathComponent("FinderIntegrationSettingsTests.\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }

        let homeDirectory = temporaryRoot.appendingPathComponent("home", isDirectory: true)
        let preferencesURL = FinderIntegrationSettings.preferencesURL(
            appBundleIdentifier: "com.example.sidekick",
            homeDirectoryURL: homeDirectory
        )
        XCTAssertEqual(FinderIntegrationSettings.isEnabled(preferencesURL: preferencesURL), true)
        XCTAssertEqual(
            FinderIntegrationSettings.hostBundleIdentifier(from: "com.example.sidekick.FinderSync"),
            "com.example.sidekick"
        )
        // Debug builds use the `.FinderSync.Debug` suffix; both must resolve
        // to the host so the per-model Finder toggles take effect.
        XCTAssertEqual(
            FinderIntegrationSettings.hostBundleIdentifier(from: "com.example.sidekick.FinderSync.Debug"),
            "com.example.sidekick"
        )
        XCTAssertNil(FinderIntegrationSettings.hostBundleIdentifier(from: "com.example.sidekick"))
        XCTAssertNil(FinderIntegrationSettings.hostBundleIdentifier(from: nil))

        try FileManager.default.createDirectory(
            at: preferencesURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writePreference(false, to: preferencesURL)
        XCTAssertEqual(FinderIntegrationSettings.isEnabled(preferencesURL: preferencesURL), false)

        try writePreference(true, to: preferencesURL)
        XCTAssertEqual(FinderIntegrationSettings.isEnabled(preferencesURL: preferencesURL), true)

        try Data("invalid plist".utf8).write(to: preferencesURL)
        XCTAssertNil(FinderIntegrationSettings.isEnabled(preferencesURL: preferencesURL))
    }

    func testSettingsChangedNotificationCarriesExplicitEnabledValue() {
        let notification = Notification(
            name: FinderIntegrationSettings.didChangeNotification,
            object: nil,
            userInfo: [
                FinderIntegrationSettings.enabledNotificationKey: false,
                FinderIntegrationSettings.enabledForKeyNotificationKey: FinderIntegrationSettings.enabledKey
            ]
        )
        XCTAssertEqual(FinderIntegrationSettings.enabledValue(from: notification), false)
        XCTAssertNil(FinderIntegrationSettings.enabledValue(from: Notification(
            name: FinderIntegrationSettings.didChangeNotification
        )))
    }

    func testModelToggleNotificationDoesNotDriveIntegrationCache() {
        // A per-model notification must not be readable as the
        // integration value; only the integration key qualifies.
        let notification = Notification(
            name: FinderIntegrationSettings.didChangeNotification,
            object: nil,
            userInfo: [
                FinderIntegrationSettings.enabledNotificationKey: false,
                FinderIntegrationSettings.enabledForKeyNotificationKey: FinderIntegrationSettings.voiceIsolationEnabledKey
            ]
        )
        XCTAssertNil(FinderIntegrationSettings.enabledValue(from: notification))
        XCTAssertEqual(
            FinderIntegrationSettings.enabledValue(forKey: FinderIntegrationSettings.voiceIsolationEnabledKey, from: notification),
            false
        )
    }

    private func writePreference(_ enabled: Bool, to url: URL) throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: [FinderIntegrationSettings.enabledKey: enabled],
            format: .binary,
            options: 0
        )
        try data.write(to: url, options: .atomic)
    }
}

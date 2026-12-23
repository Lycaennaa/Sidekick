import XCTest

@MainActor
final class AppSettingsFeatureAvailabilityTests: XCTestCase {
    func testFeatureAvailabilityDefaultsOnAndPersistsChanges() throws {
        let suiteName = "AppSettingsFeatureAvailabilityTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.musicAutoLaunchBlockingEnabled = true
        var changeCount = 0
        settings.onChange = { changeCount += 1 }

        XCTAssertTrue(settings.clipboardFeaturesEnabled)
        XCTAssertTrue(settings.notificationFeaturesEnabled)
        XCTAssertTrue(settings.automationFeaturesEnabled)
        XCTAssertTrue(settings.screenshotCaptureEnabled)
        XCTAssertTrue(settings.regexBuilderEnabled)
        XCTAssertTrue(settings.appLauncherEnabled)
        XCTAssertTrue(settings.discordToolsEnabled)
        XCTAssertTrue(settings.temporaryVolumeControlsEnabled)
        XCTAssertTrue(settings.finderIntegrationEnabled)
        XCTAssertTrue(settings.macArtifactCleanupEnabled)
        XCTAssertTrue(settings.textSelectionEnabled)
        XCTAssertTrue(settings.clipboardToastAvailable)
        XCTAssertTrue(settings.microphoneNotificationsAvailable)
        XCTAssertTrue(settings.musicLaunchBlockingAvailable)
        XCTAssertTrue(settings.clipboardHistoryAvailable)
        XCTAssertTrue(settings.clipboardHistoryEnabled)

        settings.clipboardFeaturesEnabled = false
        settings.notificationFeaturesEnabled = false
        settings.automationFeaturesEnabled = false
        settings.screenshotCaptureEnabled = false
        settings.appLauncherEnabled = false
        settings.discordToolsEnabled = false
        settings.temporaryVolumeControlsEnabled = false
        settings.finderIntegrationEnabled = false
        settings.macArtifactCleanupEnabled = false
        settings.textSelectionEnabled = false

        XCTAssertFalse(settings.clipboardToastAvailable)
        XCTAssertTrue(settings.clipboardToastEnabled)
        XCTAssertFalse(settings.microphoneNotificationsAvailable)
        XCTAssertTrue(settings.microphoneToastEnabled)
        XCTAssertFalse(settings.musicLaunchBlockingAvailable)
        XCTAssertTrue(settings.musicAutoLaunchBlockingEnabled)
        XCTAssertFalse(settings.clipboardHistoryAvailable)
        XCTAssertTrue(settings.clipboardHistoryEnabled)

        let restored = AppSettings(defaults: defaults)
        XCTAssertFalse(restored.clipboardFeaturesEnabled)
        XCTAssertFalse(restored.notificationFeaturesEnabled)
        XCTAssertFalse(restored.automationFeaturesEnabled)
        XCTAssertFalse(restored.screenshotCaptureEnabled)
        XCTAssertFalse(restored.appLauncherEnabled)
        XCTAssertFalse(restored.discordToolsEnabled)
        XCTAssertFalse(restored.temporaryVolumeControlsEnabled)
        XCTAssertFalse(restored.finderIntegrationEnabled)
        XCTAssertFalse(restored.macArtifactCleanupEnabled)
        XCTAssertFalse(restored.textSelectionEnabled)
        XCTAssertTrue(restored.clipboardToastEnabled)
        XCTAssertTrue(restored.microphoneToastEnabled)
        XCTAssertTrue(restored.musicAutoLaunchBlockingEnabled)
        XCTAssertEqual(changeCount, 10)
        let changeCountBeforeRegexBuilderToggle = changeCount
        settings.regexBuilderEnabled = false
        XCTAssertFalse(settings.regexBuilderEnabled)
        XCTAssertEqual(changeCount, changeCountBeforeRegexBuilderToggle + 1)

        let regexBuilderRestored = AppSettings(defaults: defaults)
        XCTAssertFalse(regexBuilderRestored.regexBuilderEnabled)
        // Re-setting the stored value must not fire onChange again.
        settings.regexBuilderEnabled = false
        XCTAssertEqual(changeCount, changeCountBeforeRegexBuilderToggle + 1)
        // History child preference survives the Clipboard master going off.
        XCTAssertTrue(settings.clipboardHistoryEnabled)
        settings.clipboardFeaturesEnabled = true
        XCTAssertTrue(settings.clipboardHistoryAvailable)
    }
}

import AppKit
import XCTest

@MainActor
final class AudioSettingsViewTests: XCTestCase {
    func testToastOptionsTrackMicrophoneNotificationSetting() throws {
        let suiteName = "AudioSettingsViewTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        let menu = NSMenu()
        settings.microphoneToastEnabled = false
        let view = AudioSettingsView(settings: settings, microphoneToastOptionsMenu: menu)
        let optionsButton = try XCTUnwrap(SettingsViewTestSupport.findButton("Toast Options…", in: view))

        XCTAssertFalse(optionsButton.isEnabled)
        settings.microphoneToastEnabled = true
        view.refresh()
        XCTAssertTrue(optionsButton.isEnabled)
    }

}

import AppKit
import XCTest

@MainActor
final class FeaturesSettingsViewTests: TwitchNotificationControllerTestSupport {
    func testFeatureAreaSwitchesPreserveChildPreferences() throws {
        _ = NSApplication.shared
        let harness = try makeHarness()
        defer {
            harness.autoQuitController.stop()
            harness.defaults.removePersistentDomain(forName: harness.suiteName)
        }

        let switches = try loadFeatureSwitches(from: harness.controller)
        assertFeatureSwitches(switches)
        harness.settings.clipboardToastEnabled = true
        harness.settings.imageConversionEnabled = true
        harness.settings.twitchNotificationsEnabled = true
        harness.settings.microphoneToastEnabled = false
        harness.settings.musicAutoLaunchBlockingEnabled = true
        harness.defaults.set(true, forKey: "linkRoutingEnabled")

        try updateSettingsFeatures(switches, settings: harness.settings)
        XCTAssertFalse(harness.settings.clipboardFeaturesEnabled)
        XCTAssertFalse(harness.settings.notificationFeaturesEnabled)
        XCTAssertFalse(harness.settings.automationFeaturesEnabled)
        XCTAssertTrue(harness.settings.clipboardToastEnabled)
        XCTAssertTrue(harness.settings.imageConversionEnabled)
        XCTAssertTrue(harness.settings.twitchNotificationsEnabled)
        XCTAssertFalse(harness.settings.microphoneToastEnabled)
        XCTAssertTrue(harness.settings.musicAutoLaunchBlockingEnabled)
        XCTAssertTrue(harness.settings.clipboardHistoryEnabled)
        XCTAssertFalse(harness.settings.clipboardHistoryAvailable)
        XCTAssertTrue(harness.settings.linkRoutingEnabled)

        for identifier in ["clipboardMaster", "notificationMaster", "automationMaster", "routingMaster"] {
            try setSwitch(identifier, to: .on, in: switches)
        }
        harness.controller.refreshSettings()
        XCTAssertTrue(try XCTUnwrap(switches["clipboardMaster"]).state == .on)
        XCTAssertTrue(try XCTUnwrap(switches["notificationMaster"]).state == .on)
        XCTAssertTrue(try XCTUnwrap(switches["automationMaster"]).state == .on)
        XCTAssertTrue(try XCTUnwrap(switches["routingMaster"]).state == .on)
    }

    func testFeatureTogglesRenderAlphabeticallyByTitle() throws {
        _ = NSApplication.shared
        let harness = try makeHarness()
        defer {
            harness.autoQuitController.stop()
            harness.defaults.removePersistentDomain(forName: harness.suiteName)
        }
        harness.controller.loadViewIfNeeded()
        harness.controller.select(.features)
        harness.controller.view.layoutSubtreeIfNeeded()
        let page = try XCTUnwrap(
            harness.controller.view.subviews.first { $0.identifier?.rawValue == ToolsSettingsPage.features.title }
        )
        let rootStack = try XCTUnwrap(findView(NSStackView.self, in: page))
        // Toggle rows are the root stack's horizontal rows; each row's
        // labels stack holds a semibold 14pt title as its first child.
        let titles: [String] = rootStack.arrangedSubviews.compactMap { row in
            guard let rowStack = row as? NSStackView,
                  rowStack.arrangedSubviews.count == 2,
                  rowStack.arrangedSubviews.last is NSSwitch,
                  let labels = rowStack.arrangedSubviews.first as? NSStackView,
                  let title = labels.arrangedSubviews.first as? NSTextField else {
                return nil as String?
            }
            return title.stringValue
        }
        XCTAssertEqual(titles.count, 13, "all master and leaf toggles render: \(titles)")
        XCTAssertEqual(
            titles,
            titles.sorted { $0.localizedStandardCompare($1) == .orderedAscending },
            "Feature toggle rows should be A–Z by title: \(titles)"
        )
    }

    func testKeybindsPageOwnsShortcutsNotFeatureToggles() throws {
        _ = NSApplication.shared
        let harness = try makeHarness()
        defer {
            harness.autoQuitController.stop()
            harness.defaults.removePersistentDomain(forName: harness.suiteName)
        }
        harness.controller.loadViewIfNeeded()
        harness.controller.select(.keybinds)
        harness.controller.view.layoutSubtreeIfNeeded()
        let keybindsPage = try XCTUnwrap(
            harness.controller.view.subviews.first { $0.identifier?.rawValue == ToolsSettingsPage.keybinds.title }
        )
        XCTAssertTrue(containsText("App launcher shortcut", in: keybindsPage))
        XCTAssertTrue(containsText("Clipboard history shortcut", in: keybindsPage))
        XCTAssertTrue(containsText("Screenshot save & copy shortcut", in: keybindsPage))
        XCTAssertTrue(containsText("Convert clipboard images shortcut", in: keybindsPage))
        XCTAssertTrue(containsText("Clean Markdown shortcut", in: keybindsPage))
        XCTAssertTrue(containsText("Direct paste is off. Selecting an item puts it on the clipboard.", in: keybindsPage))

        harness.controller.select(.features)
        harness.controller.view.layoutSubtreeIfNeeded()
        let featuresPage = try XCTUnwrap(
            harness.controller.view.subviews.first { $0.identifier?.rawValue == ToolsSettingsPage.features.title }
        )
        XCTAssertFalse(containsText("App launcher shortcut", in: featuresPage))
        XCTAssertFalse(containsText("Clipboard history shortcut", in: featuresPage))
    }

    private func findView<ViewType: NSView>(_ type: ViewType.Type, in view: NSView) -> ViewType? {
        if let match = view as? ViewType { return match }
        for subview in view.subviews {
            if let match = findView(type, in: subview) { return match }
        }
        return nil
    }
    func testFeatureAvailabilitySwitchesHideTabsAndCanBeReenabled() throws {
        _ = NSApplication.shared
        let harness = try makeHarness()
        defer {
            harness.autoQuitController.stop()
            harness.defaults.removePersistentDomain(forName: harness.suiteName)
        }

        let switches = try loadFeatureSwitches(from: harness.controller)
        for identifier in [
            "clipboardMaster", "notificationMaster", "automationMaster", "routingMaster",
            "screenshots", "discordTools", "temporaryVolume", "finderIntegration",
            "appLauncher", "clipboardHistory",
            "macCleanup", "selectionPopup", "regexBuilder"
        ] {
            try setSwitch(identifier, to: .off, in: switches)
        }
        XCTAssertFalse(harness.settings.finderIntegrationEnabled)
        harness.controller.refreshSettings()

        let sidebar = ToolsSidebarViewController(settings: harness.settings)
        sidebar.loadViewIfNeeded()
        let disabledPageTitles = try sidebarPageTitles(in: sidebar)
        XCTAssertTrue(disabledPageTitles.contains(ToolsSettingsPage.features.title))

        let disabledPages: [ToolsSettingsPage] = [
            .clipboard, .twitch, .audio, .autoQuit, .links, .screenshots,
            .discord, .outputVolume, .macCleanup, .selection, .android, .regexBuilder, .finder
        ]
        for page in disabledPages {
            XCTAssertFalse(disabledPageTitles.contains(page.title), "\(page.title) should be hidden")
        }
        harness.controller.select(.clipboard)
        XCTAssertEqual(harness.controller.selectedPage, .features)

        try setSwitch("screenshots", to: .on, in: switches)
        try setSwitch("regexBuilder", to: .on, in: switches)
        harness.controller.refreshSettings()
        sidebar.refreshAvailability(selectedPage: harness.controller.selectedPage)
        XCTAssertTrue(try sidebarPageTitles(in: sidebar).contains(ToolsSettingsPage.screenshots.title))
        XCTAssertTrue(try sidebarPageTitles(in: sidebar).contains(ToolsSettingsPage.regexBuilder.title))

        // The history leaf switch follows the Clipboard master: with the
        // master off, the switch renders off even though its own stored
        // preference is on, and toggling the master back on restores it.
        try setSwitch("clipboardHistory", to: .on, in: switches)
        harness.controller.refreshSettings()
        XCTAssertTrue(try XCTUnwrap(switches["clipboardHistory"]).state == .off)
        try setSwitch("clipboardMaster", to: .on, in: switches)
        harness.controller.refreshSettings()
        XCTAssertTrue(try XCTUnwrap(switches["clipboardHistory"]).state == .on)
        XCTAssertTrue(harness.settings.clipboardHistoryEnabled)
        harness.controller.select(.screenshots)
        harness.controller.view.layoutSubtreeIfNeeded()
        let screenshotPage = try XCTUnwrap(
            harness.controller.view.subviews.first {
                $0.identifier?.rawValue == ToolsSettingsPage.screenshots.title
            }
        )
        XCTAssertTrue(containsText("Capture Now", in: screenshotPage))
    }

    private struct Harness {
        let suiteName: String
        let defaults: UserDefaults
        let settings: AppSettings
        let autoQuitController: AutoQuitController
        let controller: ToolsContentViewController
    }

    private func makeHarness() throws -> Harness {
        let suiteName = "FeaturesSettingsViewTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let settings = AppSettings(defaults: defaults)
        let autoQuitController = AutoQuitController(
            preferences: AutoQuitPreferences(defaults: defaults),
            platform: AutoQuitPlatformStub(applications: [], inspections: [:])
        )
        let routingWorkspace = FeatureSettingsLinkRoutingWorkspace()
        let ruleData = Data(#"{"providers":{"globalRules":{"urlPattern":".*","rules":["utm_source"]}}}"#.utf8)
        let linkRoutingController = BrowserLinkRoutingController(
            settings: settings,
            cleaner: ClearURLsURLCleaner(ruleSet: try ClearURLsRuleSet(data: ruleData)),
            workspace: routingWorkspace
        )
        let cleanupStore = MacArtifactCleanupStore(
            defaults: defaults,
            volumeIdentityAt: { _ in nil },
            folderEnrollmentSupported: { _, _ in false }
        )
        let controller = ToolsContentViewController(
            settings: settings,
            twitchNotificationController: makeController(
                settings: settings,
                authenticate: { _ in throw CancellationError() },
                followedStreams: { _ in [] },
                sleeper: TwitchSleepClient(sleep: { _ in })
            ),
            autoQuitController: autoQuitController,
            onScreenshotShortcutChange: { _ in true },
            onScreenshotShortcutRecordingChanged: { _ in },
            onAppLauncherShortcutChange: { _ in true },
            onAppLauncherShortcutRecordingChanged: { _ in },
            onClipboardHistoryShortcutChange: { _ in true },
            onClipboardHistoryShortcutRecordingChanged: { _ in },
            onClipboardImageConversionShortcutChange: { _ in true },
            onClipboardImageConversionShortcutRecordingChanged: { _ in },
            onCleanMarkdownShortcutChange: { _ in true },
            onCleanMarkdownShortcutRecordingChanged: { _ in },
            onClipboardHistoryDirectPasteChange: { _ in },
            isClipboardHistoryPermissionGranted: { true },
            onOpenClipboardHistoryPermissionSettings: {},
            onPauseClipboardToasts: { _ in },
            onResumeClipboardToasts: {},
            clipboardToastStatus: { nil },
            onCleanMarkdownNow: {},
            clearURLsClipboardAvailable: true,
            linkRoutingController: linkRoutingController,
            microphoneToastOptionsMenu: NSMenu(),
            outputVolumeMenu: NSMenu(),
            macArtifactCleanupStore: cleanupStore,
            macArtifactCleanupCoordinator: MacArtifactCleanupCoordinator(store: cleanupStore),
            onCaptureScreenshot: {}
        )
        return Harness(
            suiteName: suiteName,
            defaults: defaults,
            settings: settings,
            autoQuitController: autoQuitController,
            controller: controller
        )
    }

    private func loadFeatureSwitches(
        from controller: ToolsContentViewController
    ) throws -> [String: NSSwitch] {
        controller.loadViewIfNeeded()
        controller.select(.features)
        controller.view.layoutSubtreeIfNeeded()
        let page = try XCTUnwrap(
            controller.view.subviews.first { $0.identifier?.rawValue == ToolsSettingsPage.features.title }
        )
        return featureSwitches(in: page)
    }

    private func sidebarPageTitles(in sidebar: ToolsSidebarViewController) throws -> [String] {
        let tableView = try XCTUnwrap(findView(NSTableView.self, in: sidebar.view))
        return try (0..<sidebar.numberOfRows(in: tableView)).compactMap { row in
            guard let cell = sidebar.tableView(tableView, viewFor: nil, row: row) as? NSTableCellView,
                  let title = cell.textField?.stringValue, !title.isEmpty else {
                return nil
            }
            return title
        }
    }

    private func assertFeatureSwitches(_ switches: [String: NSSwitch]) {
        XCTAssertEqual(
            Set(switches.keys),
            Set([
                "clipboardMaster",
                "notificationMaster",
                "automationMaster",
                "routingMaster",
                "screenshots",
                "clipboardHistory",
                "temporaryVolume",
                "finderIntegration",
                "appLauncher",
                "discordTools",
                "macCleanup",
                "selectionPopup",
                "regexBuilder"
            ])
        )
        XCTAssertTrue(switches["regexBuilder"]?.state == .on)
        XCTAssertTrue(switches["clipboardMaster"]?.state == .on)
        XCTAssertTrue(switches["notificationMaster"]?.state == .on)
        XCTAssertTrue(switches["automationMaster"]?.state == .on)
        XCTAssertTrue(switches["routingMaster"]?.state == .on)
        XCTAssertTrue(switches["screenshots"]?.state == .on)
        XCTAssertTrue(switches["appLauncher"]?.state == .on)
        XCTAssertTrue(switches["discordTools"]?.state == .on)
        XCTAssertTrue(switches["finderIntegration"]?.state == .on)
        XCTAssertTrue(switches["macCleanup"]?.state == .on)
        XCTAssertTrue(switches["selectionPopup"]?.state == .on)
    }

    private func updateSettingsFeatures(
        _ switches: [String: NSSwitch],
        settings: AppSettings
    ) throws {
        try setSwitch("clipboardMaster", to: .off, in: switches)
        XCTAssertFalse(settings.clipboardFeaturesEnabled)
        try setSwitch("notificationMaster", to: .off, in: switches)
        XCTAssertFalse(settings.notificationFeaturesEnabled)
        try setSwitch("automationMaster", to: .off, in: switches)
        XCTAssertFalse(settings.automationFeaturesEnabled)
        try setSwitch("routingMaster", to: .off, in: switches)
        XCTAssertFalse(settings.routingFeaturesEnabled)
        XCTAssertTrue(settings.linkRoutingEnabled)
        try setSwitch("screenshots", to: .off, in: switches)
        XCTAssertFalse(settings.screenshotCaptureEnabled)
        try setSwitch("appLauncher", to: .off, in: switches)
        XCTAssertFalse(settings.appLauncherEnabled)
        try setSwitch("discordTools", to: .off, in: switches)
        XCTAssertFalse(settings.discordToolsEnabled)
        try setSwitch("finderIntegration", to: .off, in: switches)
        XCTAssertFalse(settings.finderIntegrationEnabled)
        try setSwitch("macCleanup", to: .off, in: switches)
        XCTAssertFalse(settings.macArtifactCleanupEnabled)
        try setSwitch("selectionPopup", to: .off, in: switches)
        XCTAssertFalse(settings.textSelectionEnabled)
        try setSwitch("regexBuilder", to: .off, in: switches)
        XCTAssertFalse(settings.regexBuilderEnabled)
    }



    private func setSwitch(
        _ identifier: String,
        to state: NSControl.StateValue,
        in switches: [String: NSSwitch]
    ) throws {
        let featureSwitch = try XCTUnwrap(switches[identifier], "Missing switch \(identifier)")
        featureSwitch.state = state
        let action = try XCTUnwrap(featureSwitch.action)
        XCTAssertTrue(NSApp.sendAction(action, to: featureSwitch.target, from: featureSwitch))
    }

    private func featureSwitches(in root: NSView) -> [String: NSSwitch] {
        var switches: [String: NSSwitch] = [:]
        var pending = [root]
        while let view = pending.popLast() {
            if let featureSwitch = view as? NSSwitch,
               let identifier = featureSwitch.identifier?.rawValue {
                switches[identifier] = featureSwitch
            }
            pending.append(contentsOf: view.subviews)
        }
        return switches
    }
    private func containsText(_ text: String, in root: NSView) -> Bool {
        if let label = root as? NSTextField, label.stringValue == text {
            return true
        }
        if let button = root as? NSButton, button.title == text {
            return true
        }
        return root.subviews.contains { containsText(text, in: $0) }
    }

}

@MainActor
private final class FeatureSettingsLinkRoutingWorkspace: LinkRoutingWorkspace {
    let sidekickApplicationURL = URL(fileURLWithPath: "/Applications/Sidekick.app", isDirectory: true)
    let browserURL = URL(fileURLWithPath: "/Applications/Test Browser.app", isDirectory: true)
    private(set) var pendingSchemes: [String] = []

    func registerSidekickApplication() -> Error? { nil }

    func applicationURLs(forScheme scheme: String) -> [URL] {
        [sidekickApplicationURL]
    }

    func bundleIdentifier(forApplicationAt applicationURL: URL) -> String? { nil }

    func defaultApplicationURL(forScheme scheme: String) -> URL? { browserURL }

    func setDefaultApplication(
        at applicationURL: URL,
        forScheme scheme: String,
        completion: @escaping @MainActor (Error?) -> Void
    ) {
        pendingSchemes.append(scheme)
    }

    func open(
        _ urls: [URL],
        in applicationURL: URL,
        arguments: [String],
        createsNewApplicationInstance: Bool,
        completion: @escaping @MainActor (Error?) -> Void
    ) {
        completion(nil)
    }

    func openUsingCurrentDefault(
        _ url: URL,
        completion: @escaping @MainActor (Error?) -> Void
    ) {
        completion(nil)
    }
}

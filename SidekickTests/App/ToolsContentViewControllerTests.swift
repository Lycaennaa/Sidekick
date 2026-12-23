import AppKit
import XCTest

@MainActor
final class ToolsContentViewControllerTests: TwitchNotificationControllerTestSupport {
    func testSidebarSelectionShowsCorrespondingSettingsPage() throws {
        var createdPages: [ToolsSettingsPage] = []
        let pageHost = ToolsSettingsPageHost(selectedPage: .clipboard) { page in
            createdPages.append(page)
            return NSView()
        }
        XCTAssertEqual(createdPages, [.clipboard])

        let suiteName = "ToolsContentViewControllerTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let sidebar = ToolsSidebarViewController(settings: AppSettings(defaults: defaults))
        sidebar.onSelection = { pageHost.select($0) }
        sidebar.loadViewIfNeeded()
        let tableView = try XCTUnwrap(findView(NSTableView.self, in: sidebar.view))
        XCTAssertEqual(ToolsSettingsPage.twitch.title, "Twitch")
        XCTAssertEqual(ToolsSettingsPage.tunables.title, "Tunables")
        XCTAssertEqual(ToolsSettingsPage.permissions.title, "Permissions")
        XCTAssertEqual(ToolsSettingsPage.selection.title, "Selection")
        let sidebarScrollView = try XCTUnwrap(findView(NSScrollView.self, in: sidebar.view))
        XCTAssertTrue(sidebarScrollView.hasVerticalScroller)
        XCTAssertEqual(tableView.rowHeight, 36, "sidebar rows stay compact")
        XCTAssertEqual(tableView.intercellSpacing.height, 2, "sidebar rows stay compact")
        XCTAssertGreaterThanOrEqual(
            tableView.frame.height,
            CGFloat(sidebar.numberOfRows(in: tableView)) * (tableView.rowHeight + tableView.intercellSpacing.height),
            "table frame must fit every row so no sidebar page is clipped"
        )
        let displayedTitles: [String] = try (0..<sidebar.numberOfRows(in: tableView)).compactMap { row in
            guard let cell = sidebar.tableView(tableView, viewFor: nil, row: row) as? NSTableCellView,
                  let title = cell.textField?.stringValue, !title.isEmpty else {
                return nil
            }
            return title
        }
        // First group: Appearance, Feature Toggles, Keybinds, Permissions,
        // Tunables (A–Z). Then every other page, A–Z.
        let topGroup = ["Appearance", "Feature Toggles", "Keybinds", "Permissions", "Tunables"]
        let remainingTitles: [String] = ToolsSettingsPage.allCases
            .filter { !topGroup.contains($0.title) }
            .map(\.title)
            .sorted(by: { first, second in first.localizedStandardCompare(second) == .orderedAscending })
        XCTAssertEqual(displayedTitles, topGroup + remainingTitles)
        XCTAssertEqual(ToolsSettingsPage.features.title, "Feature Toggles")
        XCTAssertEqual(ToolsSettingsPage.keybinds.title, "Keybinds")
        XCTAssertEqual(ToolsSettingsPage.finder.title, "Finder")
        // The divider row sits directly under the first group.
        let rowCount = sidebar.numberOfRows(in: tableView)
        let dividerIndex = (0..<rowCount).first { row in
            sidebar.tableView(tableView, viewFor: nil, row: row) as? NSTableCellView == nil
        }
        XCTAssertEqual(try XCTUnwrap(dividerIndex), topGroup.count)

        for (row, page) in ToolsSettingsPage.sidebarOrder.enumerated() {
            // The divider row sits directly under the first group.
            let tableRow = row + (row >= topGroup.count ? 1 : 0)
            tableView.selectRowIndexes(IndexSet(integer: tableRow), byExtendingSelection: false)
            XCTAssertEqual(pageHost.selectedPage, page)
            let visiblePageIdentifiers = pageHost.subviews
                .filter { !$0.isHidden }
                .compactMap { $0.identifier?.rawValue }
            XCTAssertEqual(visiblePageIdentifiers, [page.title])
            XCTAssertEqual(pageHost.subviews.count, 1)
        }
        XCTAssertEqual(createdPages.count, ToolsSettingsPage.allCases.count)

        for page in ToolsSettingsPage.allCases {
            pageHost.select(page)
        }
        XCTAssertEqual(createdPages.count, ToolsSettingsPage.allCases.count)

        pageHost.evictPages()
        XCTAssertTrue(pageHost.subviews.isEmpty)
        pageHost.select(.clipboard)
        XCTAssertEqual(createdPages.count, ToolsSettingsPage.allCases.count + 1)
        XCTAssertEqual(createdPages.last, .clipboard)
    }
    func testSelectingSettingsPagesShowsSelectionAndAndroidControls() throws {
        let suiteName = "SelectionSettingsPageTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        let store = MacArtifactCleanupStore(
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
            autoQuitController: AutoQuitController(
                preferences: AutoQuitPreferences(defaults: defaults)
            ),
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
            clearURLsClipboardAvailable: false,
            microphoneToastOptionsMenu: NSMenu(),
            outputVolumeMenu: NSMenu(),
            macArtifactCleanupStore: store,
            macArtifactCleanupCoordinator: MacArtifactCleanupCoordinator(store: store),
            onCaptureScreenshot: {}
        )

        controller.loadViewIfNeeded()
        controller.select(.selection)
        controller.view.layoutSubtreeIfNeeded()

        let selectionPage = try XCTUnwrap(
            controller.view.subviews.first(where: { $0.identifier?.rawValue == "Selection" })
        )
        XCTAssertNotNil(findTextField("Selection Counts", in: selectionPage))
        let rootStack = try XCTUnwrap(findView(NSStackView.self, in: selectionPage))
        let nestedStacks = rootStack.arrangedSubviews.compactMap { $0 as? NSStackView }
        let actionStack = try XCTUnwrap(
            nestedStacks.first { $0.identifier?.rawValue == "TextSelection.ActionPreferences" }
        )
        let applicationStack = try XCTUnwrap(
            nestedStacks.first { $0.identifier?.rawValue == "TextSelection.RunningApplications" }
        )
        let originalActionRows = actionStack.arrangedSubviews.map { ObjectIdentifier($0) }
        let originalApplications = applicationStack.arrangedSubviews.map { ObjectIdentifier($0) }

        controller.refreshViews()

        XCTAssertEqual(actionStack.arrangedSubviews.map { ObjectIdentifier($0) }, originalActionRows)
        XCTAssertEqual(applicationStack.arrangedSubviews.map { ObjectIdentifier($0) }, originalApplications)

        controller.releasePagesForWindowClose()
        controller.refreshViews()
        let reopenedSelectionPage = try XCTUnwrap(
            controller.view.subviews.first { $0.identifier?.rawValue == "Selection" }
        )
        let reopenedRootStack = try XCTUnwrap(findView(NSStackView.self, in: reopenedSelectionPage))
        let reopenedNestedStacks = reopenedRootStack.arrangedSubviews.compactMap { $0 as? NSStackView }
        let reopenedApplicationStack = try XCTUnwrap(
            reopenedNestedStacks.first { $0.identifier?.rawValue == "TextSelection.RunningApplications" }
        )
        XCTAssertFalse(reopenedApplicationStack.arrangedSubviews.isEmpty)
        controller.select(.android)
        controller.view.layoutSubtreeIfNeeded()
        let androidPage = try XCTUnwrap(
            controller.view.subviews.first(where: { $0.identifier?.rawValue == "Android" })
        )
        XCTAssertNotNil(findTextField("Android SDK path", in: androidPage))
    }

    func testClosingToolsWindowReleasesScreenshotSaveSettingsView() throws {
        let suiteName = "ToolsWindowCloseTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        let store = MacArtifactCleanupStore(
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
            autoQuitController: AutoQuitController(
                preferences: AutoQuitPreferences(defaults: defaults)
            ),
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
            clearURLsClipboardAvailable: false,
            microphoneToastOptionsMenu: NSMenu(),
            outputVolumeMenu: NSMenu(),
            macArtifactCleanupStore: store,
            macArtifactCleanupCoordinator: MacArtifactCleanupCoordinator(store: store),
            onCaptureScreenshot: {}
        )
        let weakView = try loadScreenshotSaveSettingsViewWeakly(in: controller)
        XCTAssertNotNil(weakView.view)

        autoreleasepool {
            controller.releasePagesForWindowClose()
        }

        XCTAssertNil(weakView.view)
    }

    func testClipboardPageTitlesAndRowsShareLeadingEdge() throws {
        let suiteName = "ClipboardLayoutTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        let picker = ClipboardImageOpeningApplicationPickerView(settings: settings)
        let clipboardView = ClipboardSettingsView(
            settings: settings,
            imageOpeningApplicationPicker: picker,
            clearURLsAvailable: false,
            onPauseClipboardToasts: { _ in },
            onResumeClipboardToasts: {},
            clipboardToastStatus: { nil },
            onCleanMarkdownNow: {},
        )
        clipboardView.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        clipboardView.layoutSubtreeIfNeeded()

        let heading = try XCTUnwrap(findTextField("Clipboard", in: clipboardView))
        let section = try XCTUnwrap(findTextField("Clipboard tools", in: clipboardView))
        let firstTool = try XCTUnwrap(findTextField("Convert clipboard images", in: clipboardView))
        XCTAssertEqual(heading.alignment, .left)
        XCTAssertEqual(section.alignment, .left)
        XCTAssertEqual(firstTool.alignment, .left)
        let headingX = heading.convert(.zero, to: clipboardView).x
        let sectionX = section.convert(.zero, to: clipboardView).x
        let firstToolX = firstTool.convert(.zero, to: clipboardView).x
        XCTAssertEqual(headingX, sectionX, accuracy: 1)
        XCTAssertEqual(headingX, firstToolX, accuracy: 1)
    }

    @MainActor
    func testClipboardFormatSelectorOffersAvailableEncoders() throws {
        let suiteName = "ClipboardFormatSelector.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        let picker = ClipboardImageOpeningApplicationPickerView(settings: settings)
        let clipboardView = ClipboardSettingsView(
            settings: settings,
            imageOpeningApplicationPicker: picker,
            clearURLsAvailable: false,
            onPauseClipboardToasts: { _ in },
            onResumeClipboardToasts: {},
            clipboardToastStatus: { nil },
            onCleanMarkdownNow: {},
        )
        let formats = ClipboardImageFormat.availableForEncoding
        let expectedTitles = formats.map(\.displayName)
        let formatPopup = try XCTUnwrap(findPopup(withTitles: expectedTitles, in: clipboardView))

        XCTAssertEqual(formatPopup.itemTitles, expectedTitles)
        let selectedFormat = try XCTUnwrap(formats.last)
        formatPopup.selectItem(at: try XCTUnwrap(formats.firstIndex(of: selectedFormat)))
        guard let action = formatPopup.action else {
            return XCTFail("Image output format selector has no action")
        }
        XCTAssertTrue(NSApplication.shared.sendAction(action, to: formatPopup.target, from: formatPopup))
        XCTAssertEqual(settings.imageOutputFormat, selectedFormat)
    }

    func testTunablesInputsPersistCustomNumbers() throws {
        let suiteName = "TunablesSettingsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        let view = TunablesSettingsView(settings: settings)
        let qualityOptions = ClipboardImageConversionPolicy.qualityPresets.map {
            "\(Int(($0 * 100).rounded()))%"
        }
        let clipboardQuality = try XCTUnwrap(
            findComboBox(withIdentifier: "Clipboard image quality percentage", in: view)
        )
        let screenshotQuality = try XCTUnwrap(
            findComboBox(withIdentifier: "Screenshot image quality percentage", in: view)
        )
        let utilityToastDuration = try XCTUnwrap(
            findComboBox(withIdentifier: "Utility toast duration in seconds", in: view)
        )
        let twitchToastDuration = try XCTUnwrap(
            findComboBox(withIdentifier: "Twitch toast duration in seconds", in: view)
        )
        let twitchPollFrequency = try XCTUnwrap(
            findComboBox(withIdentifier: "Twitch poll frequency in seconds", in: view)
        )

        XCTAssertEqual(comboTitles(clipboardQuality), qualityOptions)
        XCTAssertEqual(comboTitles(screenshotQuality), qualityOptions)
        XCTAssertEqual(comboTitles(utilityToastDuration), ["1.5", "2.5", "4", "6"])
        XCTAssertEqual(comboTitles(twitchToastDuration), ["4", "6", "8", "10", "15"])
        XCTAssertEqual(comboTitles(twitchPollFrequency), ["30", "60", "150", "300", "600"])
        for input in [
            clipboardQuality,
            screenshotQuality,
            utilityToastDuration,
            twitchToastDuration,
            twitchPollFrequency
        ] {
            XCTAssertTrue(input.isEditable)
            XCTAssertNotNil(input.delegate)
        }

        enter("62.5%", into: clipboardQuality)
        enter("37.5%", into: screenshotQuality)
        enter("3.25", into: utilityToastDuration)
        enter("17.5s", into: twitchToastDuration)
        enter("360s", into: twitchPollFrequency)

        let restored = AppSettings(defaults: defaults)
        XCTAssertEqual(restored.clipboardImageQuality, 0.625)
        XCTAssertEqual(restored.screenshotImageQuality, 0.375)
        XCTAssertEqual(restored.toastDuration, 3.25)
        XCTAssertEqual(restored.twitchToastDuration, 17.5)
        XCTAssertEqual(restored.twitchPollInterval, 360)

        enter("120%", into: clipboardQuality)
        enter("29", into: twitchPollFrequency)
        XCTAssertEqual(settings.clipboardImageQuality, 0.625)
        XCTAssertEqual(settings.twitchPollInterval, 30)
    }

    private func findPopup(withTitles titles: [String], in view: NSView) -> NSPopUpButton? {
        if let popup = view as? NSPopUpButton, popup.itemTitles == titles {
            return popup
        }
        for subview in view.subviews {
            if let popup = findPopup(withTitles: titles, in: subview) {
                return popup
            }
        }
        return nil
    }

    func testSidebarSearchShowsSettingResults() throws {
        _ = NSApplication.shared
        let suiteName = "SidebarSearchTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let sidebar = ToolsSidebarViewController(settings: AppSettings(defaults: defaults))
        var selected: [ToolsSettingsPage] = []
        sidebar.onSelection = { selected.append($0) }
        sidebar.loadViewIfNeeded()
        let searchField = try XCTUnwrap(findView(NSSearchField.self, in: sidebar.view))
        let tableView = try XCTUnwrap(findView(NSTableView.self, in: sidebar.view))

        searchField.stringValue = "filename template"
        guard let action = searchField.action, let target = searchField.target else {
            XCTFail("Search field is not wired to an action")
            return
        }
        NSApp.sendAction(action, to: target, from: searchField)
        XCTAssertEqual(sidebar.numberOfRows(in: tableView), 1)
        let cell = try XCTUnwrap(sidebar.tableView(tableView, viewFor: nil, row: 0) as? NSTableCellView)
        XCTAssertNil(findView(NSButton.self, in: cell))

        tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        XCTAssertEqual(selected.last, .screenshots)
    }

    func testSidebarSearchWithNoMatchesShowsNoRows() throws {
        _ = NSApplication.shared
        let suiteName = "SidebarSearchEmptyTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let sidebar = ToolsSidebarViewController(settings: AppSettings(defaults: defaults))
        sidebar.loadViewIfNeeded()
        let searchField = try XCTUnwrap(findView(NSSearchField.self, in: sidebar.view))
        let tableView = try XCTUnwrap(findView(NSTableView.self, in: sidebar.view))

        searchField.stringValue = "zzz-no-such-setting"
        NSApp.sendAction(searchField.action!, to: searchField.target, from: searchField)

        XCTAssertEqual(sidebar.numberOfRows(in: tableView), 0)
    }

    private func findComboBox(withIdentifier identifier: String, in view: NSView) -> NSComboBox? {
        if let comboBox = view as? NSComboBox, comboBox.identifier?.rawValue == identifier {
            return comboBox
        }
        for subview in view.subviews {
            if let match = findComboBox(withIdentifier: identifier, in: subview) {
                return match
            }
        }
        return nil
    }

    private func comboTitles(_ comboBox: NSComboBox) -> [String] {
        (0..<comboBox.numberOfItems).compactMap { comboBox.itemObjectValue(at: $0) as? String }
    }

    private func enter(_ value: String, into comboBox: NSComboBox) {
        comboBox.stringValue = value
        guard let view = comboBox.delegate as? TunablesSettingsView else {
            return XCTFail("Numeric settings input has no delegate")
        }
        view.controlTextDidEndEditing(
            Notification(name: Notification.Name("TunablesTextDidEndEditing"), object: comboBox)
        )
    }

    private func findTextField(_ value: String, in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.stringValue == value {
            return field
        }
        for subview in view.subviews {
            if let field = findTextField(value, in: subview) {
                return field
            }
        }
        return nil
    }

    private func loadScreenshotSaveSettingsViewWeakly(
        in controller: ToolsContentViewController
    ) throws -> WeakScreenshotSaveSettingsReference {
        try autoreleasepool {
            controller.loadViewIfNeeded()
            controller.select(.screenshots)
            return WeakScreenshotSaveSettingsReference(
                try XCTUnwrap(findView(ScreenshotSaveSettingsView.self, in: controller.view))
            )
        }
    }


    @MainActor
    private final class WeakScreenshotSaveSettingsReference {
        weak var view: ScreenshotSaveSettingsView?

        init(_ view: ScreenshotSaveSettingsView) {
            self.view = view
        }
    }

    private func findView<ViewType: NSView>(_ type: ViewType.Type, in view: NSView) -> ViewType? {
        if let match = view as? ViewType { return match }
        for subview in view.subviews {
            if let match = findView(type, in: subview) { return match }
        }
        return nil
    }
}

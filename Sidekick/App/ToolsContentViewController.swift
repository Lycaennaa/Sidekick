import AppKit

@MainActor
final class ToolsContentViewController: NSViewController {
    private let settings: AppSettings
    private let twitchNotificationController: TwitchNotificationController
    private let autoQuitController: AutoQuitController
    private let onScreenshotShortcutChange: (GlobalHotKey.Shortcut) -> Bool
    private let onScreenshotShortcutRecordingChanged: (Bool) -> Void
    private let onAppLauncherShortcutChange: (GlobalHotKey.Shortcut) -> Bool
    private let onAppLauncherShortcutRecordingChanged: (Bool) -> Void
    private let onClipboardHistoryShortcutChange: (GlobalHotKey.Shortcut) -> Bool
    private let onClipboardHistoryShortcutRecordingChanged: (Bool) -> Void
    private let onClipboardImageConversionShortcutChange: (GlobalHotKey.Shortcut) -> Bool
    private let onClipboardImageConversionShortcutRecordingChanged: (Bool) -> Void
    private let onCleanMarkdownShortcutChange: (GlobalHotKey.Shortcut) -> Bool
    private let onCleanMarkdownShortcutRecordingChanged: (Bool) -> Void
    private let onClipboardHistoryDirectPasteChange: (Bool) -> Void
    private let isClipboardHistoryPermissionGranted: () -> Bool
    private let onOpenClipboardHistoryPermissionSettings: () -> Void
    private let clearURLsClipboardAvailable: Bool
    private let linkRoutingController: BrowserLinkRoutingController?
    private let microphoneToastOptionsMenu: NSMenu
    private let outputVolumeMenu: NSMenu
    private let macArtifactCleanupStore: MacArtifactCleanupStore
    private let macArtifactCleanupCoordinator: MacArtifactCleanupCoordinator
    private let onCaptureScreenshot: () -> Void

    private let onPauseClipboardToasts: (TimeInterval?) -> Void
    private let onResumeClipboardToasts: () -> Void
    private let clipboardToastStatus: () -> ClipboardToastState.Status?
    private let onCleanMarkdownNow: () -> Void
    private weak var pageHost: ToolsSettingsPageHost?
    private weak var clipboardView: ClipboardSettingsView?
    private weak var screenshotView: ScreenshotSettingsView?
    private var screenshotSaveSettingsView: ScreenshotSaveSettingsView?
    private weak var twitchView: TwitchSettingsView?
    private var discordInstallerView: DiscordInstallerView?
    private weak var audioView: AudioSettingsView?
    private weak var outputVolumeView: OutputVolumeSettingsView?
    private weak var appearanceView: AppearanceSettingsView?
    private weak var permissionsView: PermissionsSettingsView?
    private weak var selectionPreferencesView: TextSelectionPreferencesView?
    private weak var macCleanupView: MacArtifactCleanupSettingsView?
    private weak var tunablesView: TunablesSettingsView?
    private weak var autoQuitView: AutoQuitSettingsView?
    private weak var linkRoutingView: LinkRoutingSettingsView?
    private weak var featuresView: FeaturesSettingsView?
    private weak var keybindsView: KeybindsSettingsView?
    private weak var androidView: AndroidSettingsView?
    private weak var finderView: FinderSettingsView?
    private weak var musicView: MusicSettingsView?
    private weak var mlModelsView: MLModelsSettingsView?
    private(set) var selectedPage: ToolsSettingsPage
    private var previousFeatureAvailability: [ToolsSettingsPage: Bool]?
    private var isWindowClosedForPageEviction = false

    init(
        settings: AppSettings,
        twitchNotificationController: TwitchNotificationController,
        autoQuitController: AutoQuitController,
        onScreenshotShortcutChange: @escaping (GlobalHotKey.Shortcut) -> Bool,
        onScreenshotShortcutRecordingChanged: @escaping (Bool) -> Void,
        onAppLauncherShortcutChange: @escaping (GlobalHotKey.Shortcut) -> Bool,
        onAppLauncherShortcutRecordingChanged: @escaping (Bool) -> Void,
        onClipboardHistoryShortcutChange: @escaping (GlobalHotKey.Shortcut) -> Bool,
        onClipboardHistoryShortcutRecordingChanged: @escaping (Bool) -> Void,
        onClipboardImageConversionShortcutChange: @escaping (GlobalHotKey.Shortcut) -> Bool,
        onClipboardImageConversionShortcutRecordingChanged: @escaping (Bool) -> Void,
        onCleanMarkdownShortcutChange: @escaping (GlobalHotKey.Shortcut) -> Bool,
        onCleanMarkdownShortcutRecordingChanged: @escaping (Bool) -> Void,
        onClipboardHistoryDirectPasteChange: @escaping (Bool) -> Void,
        isClipboardHistoryPermissionGranted: @escaping () -> Bool,
        onOpenClipboardHistoryPermissionSettings: @escaping () -> Void,
        onPauseClipboardToasts: @escaping (TimeInterval?) -> Void,
        onResumeClipboardToasts: @escaping () -> Void,
        clipboardToastStatus: @escaping () -> ClipboardToastState.Status?,
        onCleanMarkdownNow: @escaping () -> Void,
        clearURLsClipboardAvailable: Bool,
        linkRoutingController: BrowserLinkRoutingController? = nil,
        microphoneToastOptionsMenu: NSMenu,
        outputVolumeMenu: NSMenu,
        macArtifactCleanupStore: MacArtifactCleanupStore,
        macArtifactCleanupCoordinator: MacArtifactCleanupCoordinator,
        onCaptureScreenshot: @escaping () -> Void
    ) {
        self.settings = settings
        self.selectedPage = ToolsSettingsPage.features
        self.twitchNotificationController = twitchNotificationController
        self.autoQuitController = autoQuitController
        self.onScreenshotShortcutChange = onScreenshotShortcutChange
        self.onScreenshotShortcutRecordingChanged = onScreenshotShortcutRecordingChanged
        self.onAppLauncherShortcutChange = onAppLauncherShortcutChange
        self.onAppLauncherShortcutRecordingChanged = onAppLauncherShortcutRecordingChanged
        self.onClipboardHistoryShortcutChange = onClipboardHistoryShortcutChange
        self.onClipboardHistoryShortcutRecordingChanged = onClipboardHistoryShortcutRecordingChanged
        self.onClipboardImageConversionShortcutChange = onClipboardImageConversionShortcutChange
        self.onClipboardImageConversionShortcutRecordingChanged = onClipboardImageConversionShortcutRecordingChanged
        self.onCleanMarkdownShortcutChange = onCleanMarkdownShortcutChange
        self.onCleanMarkdownShortcutRecordingChanged = onCleanMarkdownShortcutRecordingChanged
        self.onClipboardHistoryDirectPasteChange = onClipboardHistoryDirectPasteChange
        self.isClipboardHistoryPermissionGranted = isClipboardHistoryPermissionGranted
        self.onOpenClipboardHistoryPermissionSettings = onOpenClipboardHistoryPermissionSettings
        self.clearURLsClipboardAvailable = clearURLsClipboardAvailable
        self.onPauseClipboardToasts = onPauseClipboardToasts
        self.onResumeClipboardToasts = onResumeClipboardToasts
        self.clipboardToastStatus = clipboardToastStatus
        self.onCleanMarkdownNow = onCleanMarkdownNow
        self.linkRoutingController = linkRoutingController
        self.microphoneToastOptionsMenu = microphoneToastOptionsMenu
        self.outputVolumeMenu = outputVolumeMenu
        self.macArtifactCleanupStore = macArtifactCleanupStore
        self.macArtifactCleanupCoordinator = macArtifactCleanupCoordinator
        self.onCaptureScreenshot = onCaptureScreenshot
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func loadView() {
        let pageHost = ToolsSettingsPageHost(selectedPage: selectedPage) { [weak self] page in
            self?.makePageView(for: page)
        }
        self.pageHost = pageHost
        view = pageHost
        refreshSettings()
        refreshSelectedPage()
    }

    func select(_ page: ToolsSettingsPage) {
        let availablePage = page.isAvailable(in: settings) ? page : .features
        selectedPage = availablePage
        pageHost?.select(availablePage)
        refreshSelectedPage()
    }

    func refreshViews() {
        let pagesWereEvicted = isWindowClosedForPageEviction
        isWindowClosedForPageEviction = false
        pageHost?.select(selectedPage)
        refreshSettings()
        if pagesWereEvicted {
            switch selectedPage {
            case .selection:
                selectionPreferencesView?.refreshRunningApplications()
            case .discord:
                discordInstallerView?.refresh()
            default:
                break
            }
        }
    }

    func refreshSettings() {
        refreshFeaturePageAvailability()
        clipboardView?.refresh()
        screenshotView?.refresh()
        screenshotSaveSettingsView?.refresh()
        twitchView?.refresh()
        audioView?.refresh()
        tunablesView?.refresh()
        autoQuitView?.refresh()
        featuresView?.refresh()
        keybindsView?.refresh()
        finderView?.refresh()
        if selectedPage == .permissions {
            permissionsView?.refresh()
        }
        musicView?.refresh()
        linkRoutingView?.refresh()
        androidView?.refresh()
        if selectedPage == .selection {
            selectionPreferencesView?.refresh()
        }
        if selectedPage == .macCleanup {
            macCleanupView?.refresh()
        }
    }

    private func refreshFeaturePageAvailability() {
        let current = Dictionary(
            uniqueKeysWithValues: ToolsSettingsPage.allCases.map { ($0, $0.isAvailable(in: settings)) }
        )
        guard let previous = previousFeatureAvailability else {
            previousFeatureAvailability = current
            return
        }

        for page in ToolsSettingsPage.sidebarOrder where previous[page] != current[page] {
            guard current[page] == false else { continue }
            if selectedPage == page {
                select(.features)
            }
            if page == .discord {
                _ = discordInstallerView?.cancelForApplicationTermination()
            }
            switch page {
            case .clipboard:
                clipboardView = nil
            case .twitch:
                twitchView = nil
            case .music:
                musicView = nil
            case .audio:
                audioView = nil
            case .autoQuit:
                autoQuitView = nil
            case .links:
                linkRoutingView = nil
            case .screenshots:
                screenshotView = nil
                screenshotSaveSettingsView = nil
            case .discord:
                discordInstallerView = nil
            case .outputVolume:
                outputVolumeView = nil
            case .macCleanup:
                macCleanupView = nil
                macArtifactCleanupCoordinator.onChange = nil
            case .selection:
                selectionPreferencesView = nil
            case .android:
                androidView = nil
            case .finder:
                finderView = nil
            case .regexBuilder:
                break
            default:
                break
            }
            pageHost?.rebuild(page)
        }
        previousFeatureAvailability = current
    }

    func refreshAppearance() {
        appearanceView?.refresh()
        twitchView?.refresh()
    }

    func refreshTwitchView() {
        guard selectedPage == .twitch else { return }
        twitchView?.refresh()
    }

    func refreshAutoQuitView() {
        guard selectedPage == .autoQuit else { return }
        autoQuitView?.refresh()
    }

    func cancelDiscordOperationForTermination() -> Task<Error?, Never>? {
        discordInstallerView?.cancelForApplicationTermination()
    }

    func releasePagesForWindowClose() {
        isWindowClosedForPageEviction = true
        pageHost?.evictPages()
        screenshotSaveSettingsView = nil
        releaseDiscordInstallerViewIfWindowClosed()
    }

    private func releaseDiscordInstallerViewIfWindowClosed() {
        guard isWindowClosedForPageEviction,
              discordInstallerView?.hasActiveOperation != true else {
            return
        }
        discordInstallerView = nil
    }

    private func refreshSelectedPage() {
        switch selectedPage {
        case .twitch:
            twitchView?.refresh()
        case .discord:
            discordInstallerView?.refresh()
        case .permissions:
            permissionsView?.refresh()
        case .selection:
            selectionPreferencesView?.refresh()
            selectionPreferencesView?.refreshRunningApplications()
        case .macCleanup:
            macCleanupView?.refresh()
        case .tunables:
            tunablesView?.refresh()
        case .android:
            androidView?.refresh()
        case .features:
            featuresView?.refresh()
        case .keybinds:
            keybindsView?.refresh()
        case .music:
            musicView?.refresh()
        case .mlModels:
            mlModelsView?.refresh()
        case .finder:
            finderView?.refresh()
        case .links:
            linkRoutingView?.refresh()
        case .clipboard:
            clipboardView?.refresh()
        case .screenshots, .audio, .outputVolume, .appearance, .regexBuilder, .mlModels:
            break
        case .autoQuit:
            autoQuitView?.refresh()
        }
    }

    private func makePageView(for page: ToolsSettingsPage) -> NSView? {
        guard page.isAvailable(in: settings) else { return nil }
        switch page {
        case .features, .finder, .android, .autoQuit, .music, .mlModels,
             .twitch, .appearance, .permissions, .tunables:
            return makeSimplePageView(for: page)
        case .keybinds: return Self.makeScrollablePage(content: makeKeybindsPageView())
        case .clipboard: return Self.makeScrollablePage(content: makeClipboardPageView())
        case .screenshots: return Self.makeScrollablePage(content: makeScreenshotPageView())
        case .discord: return Self.makeScrollablePage(content: makeDiscordPageView())
        case .outputVolume: return Self.makeScrollablePage(content: makeOutputVolumePageView())
        case .selection: return Self.makeScrollablePage(content: makeSelectionPageView())
        case .macCleanup: return Self.makeScrollablePage(content: makeMacCleanupPageView())
        case .links: return Self.makeScrollablePage(content: makeLinkRoutingPageView())
        case .regexBuilder: return Self.makeScrollablePage(content: RegexBuilderView())
        case .audio: return Self.makeScrollablePage(content: makeAudioPageView())
        }
    }

    private func makeSimplePageView(for page: ToolsSettingsPage) -> NSView? {
        let content: NSView
        switch page {
        case .features:
            let view = FeaturesSettingsView(settings: settings)
            featuresView = view
            content = view
        case .finder:
            let view = FinderSettingsView(settings: settings)
            finderView = view
            content = view
        case .android:
            let view = AndroidSettingsView(settings: settings)
            androidView = view
            content = view
        case .autoQuit:
            let view = AutoQuitSettingsView(controller: autoQuitController, settings: settings)
            autoQuitView = view
            content = view
        case .music:
            let view = MusicSettingsView(settings: settings)
            musicView = view
            content = view
        case .mlModels:
            let view = MLModelsSettingsView(settings: settings)
            mlModelsView = view
            content = view
        case .twitch:
            let view = TwitchSettingsView(
                twitchNotificationView: TwitchNotificationView(
                    settings: settings,
                    controller: twitchNotificationController
                )
            )
            twitchView = view
            content = view
        case .appearance:
            let view = AppearanceSettingsView(settings: settings)
            appearanceView = view
            content = view
        case .permissions:
            let view = PermissionsSettingsView()
            permissionsView = view
            content = view
        case .tunables:
            let view = TunablesSettingsView(settings: settings)
            tunablesView = view
            content = view
        case .links:
            let view = LinkRoutingSettingsView(
                routingController: linkRoutingController,
                settings: settings
            )
            linkRoutingView = view
            content = view
        case .regexBuilder:
            content = RegexBuilderView()
        case .mlModels:
            content = MLModelsSettingsView(settings: settings)
        default:
            return nil
        }
        return Self.makeScrollablePage(content: content)
    }

    private func makeClipboardPageView() -> NSView {
        let picker = ClipboardImageOpeningApplicationPickerView(settings: settings)
        let view = ClipboardSettingsView(
            settings: settings,
            imageOpeningApplicationPicker: picker,
            clearURLsAvailable: clearURLsClipboardAvailable,
            onPauseClipboardToasts: onPauseClipboardToasts,
            onResumeClipboardToasts: onResumeClipboardToasts,
            clipboardToastStatus: clipboardToastStatus,
            onCleanMarkdownNow: onCleanMarkdownNow
        )
        clipboardView = view
        return view
    }

    private func makeAudioPageView() -> NSView {
        let view = AudioSettingsView(
            settings: settings,
            microphoneToastOptionsMenu: microphoneToastOptionsMenu
        )
        audioView = view
        return view
    }

    private func makeLinkRoutingPageView() -> NSView {
        let view = LinkRoutingSettingsView(
            routingController: linkRoutingController,
            settings: settings
        )
        linkRoutingView = view
        return view
    }

    private func makeKeybindsPageView() -> NSView {
        let view = KeybindsSettingsView(
            settings: settings,
            onAppLauncherShortcutChange: onAppLauncherShortcutChange,
            onAppLauncherShortcutRecordingChanged: onAppLauncherShortcutRecordingChanged,
            onClipboardHistoryShortcutChange: onClipboardHistoryShortcutChange,
            onClipboardHistoryShortcutRecordingChanged: onClipboardHistoryShortcutRecordingChanged,
            onScreenshotShortcutChange: onScreenshotShortcutChange,
            onScreenshotShortcutRecordingChanged: onScreenshotShortcutRecordingChanged,
            onClipboardImageConversionShortcutChange: onClipboardImageConversionShortcutChange,
            onClipboardImageConversionShortcutRecordingChanged: onClipboardImageConversionShortcutRecordingChanged,
            onCleanMarkdownShortcutChange: onCleanMarkdownShortcutChange,
            onCleanMarkdownShortcutRecordingChanged: onCleanMarkdownShortcutRecordingChanged,
            onClipboardHistoryDirectPasteChange: onClipboardHistoryDirectPasteChange,
            isClipboardHistoryPermissionGranted: isClipboardHistoryPermissionGranted,
            onOpenClipboardHistoryPermissionSettings: onOpenClipboardHistoryPermissionSettings
        )
        keybindsView = view
        return view
    }


    private func makeScreenshotPageView() -> NSView {
        let screenshotView = ScreenshotSettingsView(
            settings: settings,
            onCapture: onCaptureScreenshot
        )
        self.screenshotView = screenshotView
        let saveSettingsView = screenshotSaveSettingsView ?? ScreenshotSaveSettingsView(settings: settings)
        screenshotSaveSettingsView = saveSettingsView
        let stack = NSStackView(views: [screenshotView, separatorView(), saveSettingsView])
        stack.orientation = .vertical
        stack.spacing = 24
        configureSettingsPageStack(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func makeDiscordPageView() -> NSView {
        let installerView = discordInstallerView ?? DiscordInstallerView()
        installerView.onOperationFinished = { [weak self] in
            self?.releaseDiscordInstallerViewIfWindowClosed()
        }
        discordInstallerView = installerView
        return installerView
    }

    private func makeOutputVolumePageView() -> NSView {
        let outputVolumeView = OutputVolumeSettingsView(menu: outputVolumeMenu)
        self.outputVolumeView = outputVolumeView
        return outputVolumeView
    }

    private func makeSelectionPageView() -> NSView {
        let selectionPreferencesView = TextSelectionPreferencesView(settings: settings)
        self.selectionPreferencesView = selectionPreferencesView
        return selectionPreferencesView
    }

    private func makeMacCleanupPageView() -> NSView {
        let cleanupView = MacArtifactCleanupSettingsView(
            store: macArtifactCleanupStore,
            coordinator: macArtifactCleanupCoordinator
        )
        macCleanupView = cleanupView
        macArtifactCleanupCoordinator.onChange = { [weak cleanupView] in cleanupView?.refresh() }
        return cleanupView
    }



    private func separatorView() -> NSView {
        let separator = NSBox()
        separator.boxType = .separator
        return separator
    }

    private static func makeScrollablePage(content: NSView) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false

        let documentView = NSView()
        documentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = documentView
        content.translatesAutoresizingMaskIntoConstraints = false
        content.setContentHuggingPriority(.required, for: .vertical)
        content.setContentCompressionResistancePriority(.required, for: .vertical)
        documentView.addSubview(content)

        let contentWidth = content.widthAnchor.constraint(equalTo: documentView.widthAnchor, constant: -64)
        contentWidth.priority = .defaultHigh
        let minimumDocumentHeight = documentView.heightAnchor.constraint(
            greaterThanOrEqualTo: content.heightAnchor,
            constant: 64
        )
        NSLayoutConstraint.activate([
            documentView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            documentView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            documentView.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.contentView.heightAnchor),
            minimumDocumentHeight,
            content.centerXAnchor.constraint(equalTo: documentView.centerXAnchor),
            content.leadingAnchor.constraint(greaterThanOrEqualTo: documentView.leadingAnchor, constant: 32),
            content.trailingAnchor.constraint(lessThanOrEqualTo: documentView.trailingAnchor, constant: -32),
            content.topAnchor.constraint(equalTo: documentView.topAnchor, constant: 32),
            content.bottomAnchor.constraint(lessThanOrEqualTo: documentView.bottomAnchor, constant: -32),
            content.widthAnchor.constraint(greaterThanOrEqualToConstant: 440),
            content.widthAnchor.constraint(lessThanOrEqualToConstant: 700),
            contentWidth
        ])
        return scrollView
    }
}

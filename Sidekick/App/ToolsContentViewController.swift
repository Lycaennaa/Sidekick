import AppKit

@MainActor
final class ToolsContentViewController: NSViewController {
    private let settings: AppSettings
    private let twitchNotificationController: TwitchNotificationController
    private let autoQuitController: AutoQuitController
    private let onScreenshotShortcutChange: (GlobalHotKey.Shortcut) -> Bool
    private let onScreenshotShortcutRecordingChanged: (Bool) -> Void
    private let clearURLsClipboardAvailable: Bool
    private let linkRoutingController: BrowserLinkRoutingController?
    private let microphoneToastOptionsMenu: NSMenu
    private let outputVolumeMenu: NSMenu
    private let macArtifactCleanupStore: MacArtifactCleanupStore
    private let macArtifactCleanupCoordinator: MacArtifactCleanupCoordinator
    private let onCaptureScreenshot: () -> Void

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
    private(set) var selectedPage = ToolsSettingsPage.clipboard
    private var isWindowClosedForPageEviction = false

    init(
        settings: AppSettings,
        twitchNotificationController: TwitchNotificationController,
        autoQuitController: AutoQuitController,
        onScreenshotShortcutChange: @escaping (GlobalHotKey.Shortcut) -> Bool,
        onScreenshotShortcutRecordingChanged: @escaping (Bool) -> Void,
        clearURLsClipboardAvailable: Bool,
        linkRoutingController: BrowserLinkRoutingController? = nil,
        microphoneToastOptionsMenu: NSMenu,
        outputVolumeMenu: NSMenu,
        macArtifactCleanupStore: MacArtifactCleanupStore,
        macArtifactCleanupCoordinator: MacArtifactCleanupCoordinator,
        onCaptureScreenshot: @escaping () -> Void
    ) {
        self.settings = settings
        self.twitchNotificationController = twitchNotificationController
        self.autoQuitController = autoQuitController
        self.onScreenshotShortcutChange = onScreenshotShortcutChange
        self.onScreenshotShortcutRecordingChanged = onScreenshotShortcutRecordingChanged
        self.clearURLsClipboardAvailable = clearURLsClipboardAvailable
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
        selectedPage = page
        pageHost?.select(page)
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
        clipboardView?.refresh()
        screenshotView?.refresh()
        screenshotSaveSettingsView?.refresh()
        twitchView?.refresh()
        audioView?.refresh()
        tunablesView?.refresh()
        autoQuitView?.refresh()
        linkRoutingView?.refresh()
        if selectedPage == .permissions {
            permissionsView?.refresh()
        }
        if selectedPage == .selection {
            selectionPreferencesView?.refresh()
        }
        if selectedPage == .macCleanup {
            macCleanupView?.refresh()
        }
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
        case .links:
            linkRoutingView?.refresh()
        case .clipboard, .screenshots, .audio, .outputVolume, .appearance:
            break
        case .autoQuit:
            autoQuitView?.refresh()
            break
        }
    }

    private func makePageView(for page: ToolsSettingsPage) -> NSView? {
        let content: NSView
        switch page {
        case .autoQuit:
            let view = AutoQuitSettingsView(controller: autoQuitController)
            autoQuitView = view
            content = view
        case .clipboard:
            let picker = ClipboardImageOpeningApplicationPickerView(settings: settings)
            let clipboardView = ClipboardSettingsView(
                settings: settings,
                imageOpeningApplicationPicker: picker,
                clearURLsAvailable: clearURLsClipboardAvailable
            )
            self.clipboardView = clipboardView
            content = clipboardView
        case .screenshots:
            let screenshotView = ScreenshotSettingsView(settings: settings, onCapture: onCaptureScreenshot)
            self.screenshotView = screenshotView
            let saveSettingsView = screenshotSaveSettingsView ?? ScreenshotSaveSettingsView(
                settings: settings,
                onShortcutChange: onScreenshotShortcutChange,
                onRecordingChanged: onScreenshotShortcutRecordingChanged
            )
            screenshotSaveSettingsView = saveSettingsView
            let stack = NSStackView(views: [screenshotView, separatorView(), saveSettingsView])
            stack.orientation = .vertical
            stack.spacing = 24
            configureSettingsPageStack(stack)
            stack.translatesAutoresizingMaskIntoConstraints = false
            content = stack
        case .twitch:
            let twitchView = TwitchSettingsView(
                twitchNotificationView: TwitchNotificationView(
                    settings: settings,
                    controller: twitchNotificationController
                )
            )
            self.twitchView = twitchView
            content = twitchView
        case .discord:
            let discordInstallerView = self.discordInstallerView ?? DiscordInstallerView()
            discordInstallerView.onOperationFinished = { [weak self] in
                self?.releaseDiscordInstallerViewIfWindowClosed()
            }
            self.discordInstallerView = discordInstallerView
            content = discordInstallerView
        case .audio:
            let audioView = AudioSettingsView(
                settings: settings,
                microphoneToastOptionsMenu: microphoneToastOptionsMenu
            )
            self.audioView = audioView
            content = audioView
        case .outputVolume:
            let outputVolumeView = OutputVolumeSettingsView(menu: outputVolumeMenu)
            self.outputVolumeView = outputVolumeView
            content = outputVolumeView
        case .appearance:
            let appearanceView = AppearanceSettingsView(settings: settings)
            self.appearanceView = appearanceView
            content = appearanceView
        case .selection:
            let selectionPreferencesView = TextSelectionPreferencesView(settings: settings)
            self.selectionPreferencesView = selectionPreferencesView
            content = selectionPreferencesView
        case .permissions:
            let permissionsView = PermissionsSettingsView()
            self.permissionsView = permissionsView
            content = permissionsView
        case .macCleanup:
            let cleanupView = MacArtifactCleanupSettingsView(
                store: macArtifactCleanupStore,
                coordinator: macArtifactCleanupCoordinator
            )
            macCleanupView = cleanupView
            macArtifactCleanupCoordinator.onChange = { [weak cleanupView] in cleanupView?.refresh() }
            content = cleanupView
        case .tunables:
            let tunablesView = TunablesSettingsView(settings: settings)
            self.tunablesView = tunablesView
            content = tunablesView
        case .links:
            let linkRoutingView = LinkRoutingSettingsView(
                routingController: linkRoutingController,
                settings: settings
            )
            self.linkRoutingView = linkRoutingView
            content = linkRoutingView
        }
        return Self.makeScrollablePage(content: content)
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

import AppKit

@MainActor
final class ToolsWindowController: NSWindowController, NSWindowDelegate {
    private static let frameAutosaveName = "Sidekick.ToolsWindow"

    private let onClose: () -> Void
    private let sidebarController: ToolsSidebarViewController
    private let contentController: ToolsContentViewController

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
        onCaptureScreenshot: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.onClose = onClose
        let contentController = ToolsContentViewController(
            settings: settings,
            twitchNotificationController: twitchNotificationController,
            autoQuitController: autoQuitController,
            onScreenshotShortcutChange: onScreenshotShortcutChange,
            onScreenshotShortcutRecordingChanged: onScreenshotShortcutRecordingChanged,
            onAppLauncherShortcutChange: onAppLauncherShortcutChange,
            onAppLauncherShortcutRecordingChanged: onAppLauncherShortcutRecordingChanged,
            onClipboardHistoryShortcutChange: onClipboardHistoryShortcutChange,
            onClipboardHistoryShortcutRecordingChanged: onClipboardHistoryShortcutRecordingChanged,
            onClipboardImageConversionShortcutChange: onClipboardImageConversionShortcutChange,
            onClipboardImageConversionShortcutRecordingChanged: onClipboardImageConversionShortcutRecordingChanged,
            onCleanMarkdownShortcutChange: onCleanMarkdownShortcutChange,
            onCleanMarkdownShortcutRecordingChanged: onCleanMarkdownShortcutRecordingChanged,
            onClipboardHistoryDirectPasteChange: onClipboardHistoryDirectPasteChange,
            isClipboardHistoryPermissionGranted: isClipboardHistoryPermissionGranted,
            onOpenClipboardHistoryPermissionSettings: onOpenClipboardHistoryPermissionSettings,
            onPauseClipboardToasts: onPauseClipboardToasts,
            onResumeClipboardToasts: onResumeClipboardToasts,
            clipboardToastStatus: clipboardToastStatus,
            onCleanMarkdownNow: onCleanMarkdownNow,
            clearURLsClipboardAvailable: clearURLsClipboardAvailable,
            linkRoutingController: linkRoutingController,
            microphoneToastOptionsMenu: microphoneToastOptionsMenu,
            outputVolumeMenu: outputVolumeMenu,
            macArtifactCleanupStore: macArtifactCleanupStore,
            macArtifactCleanupCoordinator: macArtifactCleanupCoordinator,
            onCaptureScreenshot: onCaptureScreenshot
        )
        self.contentController = contentController

        let sidebarController = ToolsSidebarViewController(settings: settings)
        self.sidebarController = sidebarController
        sidebarController.onSelection = { [weak contentController] page in
            contentController?.select(page)
        }

        let splitController = NSSplitViewController()
        splitController.splitView.isVertical = true
        splitController.splitView.autosaveName = "Sidekick.ToolsWindow.SplitView"

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarController)
        sidebarItem.minimumThickness = 180
        sidebarItem.maximumThickness = 240
        sidebarItem.preferredThicknessFraction = 0.22
        sidebarItem.canCollapse = false
        splitController.addSplitViewItem(sidebarItem)

        let contentItem = NSSplitViewItem(viewController: contentController)
        contentItem.minimumThickness = 480
        splitController.addSplitViewItem(contentItem)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Sidekick"
        window.minSize = NSSize(width: 800, height: 520)
        window.backgroundColor = AppTheme.surface
        window.contentViewController = splitController
        window.isReleasedWhenClosed = false

        let restoredFrame = window.setFrameUsingName(Self.frameAutosaveName)
        window.setFrameAutosaveName(Self.frameAutosaveName)
        if !restoredFrame {
            window.center()
        }

        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func present(page: ToolsSettingsPage? = nil) {
        if let page { contentController.select(page) }
        sidebarController.select(contentController.selectedPage)
        contentController.refreshViews()
        applyAppearance()
        NSApp.activate(ignoringOtherApps: true)
        window?.deminiaturize(nil)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        contentController.refreshViews()
    }

    func refreshSettings() {
        contentController.refreshSettings()
        sidebarController.refreshAvailability(selectedPage: contentController.selectedPage)
        applyAppearance()
    }

    func cancelDiscordOperationForTermination() -> Task<Error?, Never>? {
        contentController.cancelDiscordOperationForTermination()
    }

    func refreshTwitchView() {
        guard window?.isVisible == true else { return }
        contentController.refreshTwitchView()
    }

    func refreshAutoQuitView() {
        guard window?.isVisible == true else { return }
        contentController.refreshAutoQuitView()
    }

    func refreshAppearance() {
        contentController.refreshAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        guard let window else { return }
        window.backgroundColor = AppTheme.surface

        guard let contentView = window.contentViewController?.view else { return }
        if AppTheme.resolvedAppearance == .dark || AppTheme.resolvedAppearance == .amoledBlack {
            contentView.wantsLayer = true
            contentView.layer?.backgroundColor = AppTheme.surface.cgColor
        } else {
            contentView.layer?.backgroundColor = nil
        }
        sidebarController.applyAppearance()
    }

    func windowWillClose(_ notification: Notification) {
        contentController.releasePagesForWindowClose()
        onClose()
    }
}

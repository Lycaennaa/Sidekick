import AppKit
import OSLog
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let voiceIsolationLogger = Logger(subsystem: "Sidekick", category: "FinderVoiceIsolation")
    private static let finderBackgroundRemovalLogger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.lycaennaa.sidekick",
        category: "FinderBackgroundRemovalHost"
    )
    enum MarkdownCleaningTrigger: Equatable {
        case hotKey
        case manual
    }

    let settings = AppSettings()
    var clipboardToastController: ClipboardToastController?
    var clipboardUtilityImageWorker = ClipboardImageEnrichmentWorker()
    var clipboardImagePreviewOpener: ClipboardImagePreviewOpener?
    var clipboardImageConversionController: ClipboardImageConversionController?
    var clipboardAutoImageConversionController: ClipboardAutoImageConversionController?
    var clipboardImageConversionHotKey: GlobalHotKey?
    var screenshotCaptureController: ScreenshotCaptureController?
    var screenshotSaveAndClipboardHotKey: GlobalHotKey?
    var isScreenshotSaveAndCopyHotKeyRecording = false
    var isAppLauncherShortcutRecording = false
    var appLauncherFeature: AppLauncherFeature?
    var isTerminating = false
    var screenshotCaptureTask: Task<Void, Never>?
    var screenshotCaptureRequestID: UUID?
    var applicationTerminationPending = false
    var screenshotClipboardMetadataRegistry = ScreenshotClipboardMetadataRegistry()
    var screenshotCopyToastContext: ScreenshotCopyToastContext?
    var clipboardMarkdownController: ClipboardMarkdownController?
    var clipboardClearURLsController: ClipboardClearURLsController?
    var finderCutPasteShortcutController: FinderCutPasteShortcutController?
    var finderCloseAndTrashController: FinderCloseAndTrashController?
    var finderVoiceIsolationActionController = FinderVoiceIsolationActionController()

    var finderImageBackgroundRemovalController: FinderImageBackgroundRemovalController?
    var finderOpenTrashAlertMonitor: FinderOpenTrashAlertMonitor?
    var finderGatekeeperAlertController: FinderGatekeeperAlertController?
    var browserLinkRoutingController: BrowserLinkRoutingController?
    var activeClipboardMutationGeneration: UInt64?
    var activeMarkdownCleaning: (generation: UInt64, trigger: MarkdownCleaningTrigger)?
    var clipboardMarkdownHotKey: GlobalHotKey?
    var clipboardTokenizer: ClipboardTokenizer?
    var textSelectionController: TextSelectionController?
    var toastPresentationCoordinator: ToastPresentationCoordinator?

    var microphoneToastController: MicrophoneToastController?
    var temporaryVolumeFeature: TemporaryVolumeFeature?
    var musicAutoLaunchController: MusicAutoLaunchController?
    var statusMenuController: StatusMenuController?
    var twitchNotificationController: TwitchNotificationController?
    var toolsWindowController: ToolsWindowController?
    var autoQuitController: AutoQuitController?
    var macArtifactCleanupStore = MacArtifactCleanupStore()
    var macArtifactCleanupCoordinator: MacArtifactCleanupCoordinator?
    var macArtifactCleanupEnrollmentPrompts: [String: MacArtifactCleanupPromptPanel] = [:]
    private var systemAppearanceObservation: NSKeyValueObservation?
    var utilityToastGeneration: UInt64 = UInt64.max / 2
    var clipboardImageConversionOwnership = ClipboardImageConversionOwnership()
    var clipboardFeatureAvailabilityWasEnabled: Bool?
    var utilityToastPresentationToken: UInt64 = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        VoiceIsolationMediaProcessor.scheduleInterruptedJobCleanup()
        AppTheme.apply(settings.appearance)
        observeSystemAppearanceChanges()
        installApplicationMenu()
        installClipboardFoundation()
        installTextSelectionController()
        installClipboardToastController()
        installClipboardUtilities()
        installScreenshotCapture()
        installTwitchController()
        installAutoQuitController()
        installTemporaryVolumeFeature()
        installMacArtifactCleanup()
        installMusicAutoLaunchController()
        installAppLauncherFeature()
        installStatusMenu()
        installSettingsChangeHandler()
        startServices()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let newFileURLs = urls.filter { $0.scheme?.lowercased() == "sidekick-new-file" }
        if settings.finderIntegrationEnabled {
        FinderNewFileRequestHandler.handle(newFileURLs)
        }

        let imageBackgroundRemovalURLs = urls.filter {
            $0.scheme?.lowercased() == FinderImageBackgroundRemovalRequestURL.scheme
        }
        if !imageBackgroundRemovalURLs.isEmpty {
            let finderIntegrationEnabled = settings.finderIntegrationEnabled
            Self.finderBackgroundRemovalLogger.info(
                "Received \(imageBackgroundRemovalURLs.count, privacy: .public) image-removal URL(s)"
            )
            Self.finderBackgroundRemovalLogger.info(
                "Finder integration enabled=\(finderIntegrationEnabled, privacy: .public)"
            )
            if finderIntegrationEnabled {
                if finderImageBackgroundRemovalController == nil {
                    Self.finderBackgroundRemovalLogger.info("Creating the background-removal request controller")
                    var progressGeneration: UInt64?
                    finderImageBackgroundRemovalController = FinderImageBackgroundRemovalController(
                        statusHandler: { [weak self] message, footer, kind in
                            guard let self else { return }
                            Self.finderBackgroundRemovalLogger.info(
                                "Feedback \(String(describing: kind), privacy: .public): \(message, privacy: .public)"
                            )
                            if let footer {
                                Self.finderBackgroundRemovalLogger.debug("Feedback detail: \(footer, privacy: .private)")
                            }
                            let expectedGeneration = kind == .started ? nil : progressGeneration
                            self.presentUtilityToast(
                                message,
                                style: .image,
                                symbolName: "photo",
                                footer: footer,
                                duration: kind == .finished ? nil : 3600,
                                expectedGeneration: expectedGeneration,
                                interruptsPendingOperations: kind == .started
                            )
                            if kind == .started {
                                progressGeneration = self.utilityToastGeneration
                            }
                        },
                        modelURLProvider: { [weak self] in
                            self?.settings.finderImageBackgroundRemovalModelURL
                        }
                    )
                }
                Self.finderBackgroundRemovalLogger.info("Forwarding the Finder request to the background-removal controller")
                finderImageBackgroundRemovalController?.handle(imageBackgroundRemovalURLs)
            } else {
                Self.finderBackgroundRemovalLogger.error("Ignoring the Finder request because integration is disabled in Settings")
            }
        }

        let selectionCacheRequests = urls.filter {
            $0.scheme?.lowercased() == FinderSelectionCacheRequestURL.scheme
        }
        let selectionCacheURLs = selectionCacheRequests.compactMap(
            FinderSelectionCacheRequestURL.applicationURL(from:)
        )
        if !selectionCacheURLs.isEmpty, finderOpenTrashAlertMonitor == nil {
            installFinderOpenTrashAlertMonitor()
        }
        for applicationURL in selectionCacheURLs {
            finderOpenTrashAlertMonitor?.cacheSelectedApplication(at: applicationURL)
        }
        let closeAndTrashURLs = urls.filter {
            $0.scheme?.lowercased() == FinderCloseAndTrashRequestURL.scheme
        }
        if !closeAndTrashURLs.isEmpty {
            if finderCloseAndTrashController == nil {
                finderCloseAndTrashController = FinderCloseAndTrashController()
            }
            finderCloseAndTrashController?.handle(closeAndTrashURLs)
        }

        let voiceIsolationURLs = urls.filter {
            $0.scheme?.lowercased() == FinderVoiceIsolationRequestURL.scheme
        }
        if !voiceIsolationURLs.isEmpty {
            Self.voiceIsolationLogger.info("App received \(voiceIsolationURLs.count, privacy: .public) voice isolation URL(s).")
            if applicationTerminationPending || isTerminating {
                Self.voiceIsolationLogger.error("Voice isolation URL ignored during application termination.")
            } else if settings.finderIntegrationEnabled {
                Self.voiceIsolationLogger.info("Dispatching voice isolation request to its controller.")
                finderVoiceIsolationActionController.handle(voiceIsolationURLs)
            } else {
                Self.voiceIsolationLogger.error("Voice isolation URL ignored because Finder integration is disabled.")
            }
        }

        let webURLs = urls.filter {
            ["http", "https"].contains($0.scheme?.lowercased() ?? "")
        }
        guard !webURLs.isEmpty else { return }
        guard let browserLinkRoutingController else {
            let alert = NSAlert()
            alert.messageText = "Link routing is unavailable"
            alert.informativeText = "Sidekick could not load the bundled link-cleaning rules, so it cancelled the link."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return
        }
        browserLinkRoutingController.handleIncoming(webURLs)
    }

}
extension AppDelegate {
    private func installClipboardFoundation() {
        let toastStackController = ToastStackController()
        toastPresentationCoordinator = ToastPresentationCoordinator(stack: toastStackController)

        let clipboardTokenizer = ClipboardTokenizer()
        self.clipboardTokenizer = clipboardTokenizer
        if settings.selectionTokenCountsEnabled || settings.clipboardTokenCountsAvailable {
            Task(priority: .utility) {
                // If warm-up fails, token requests can still retry lazily.
                try? await clipboardTokenizer.preload()
            }
        }

        clipboardImagePreviewOpener = ClipboardImagePreviewOpener(
            settings: settings,
            onFailure: { [weak self] in
                self?.presentUtilityToast(
                    "Couldn’t open image",
                    style: .image,
                    symbolName: "photo.badge.exclamationmark"
                )
            }
        )
    }

    private func installClipboardToastController() {
        guard let clipboardTokenizer else {
            preconditionFailure("Clipboard tokenizer must be installed first")
        }

        clipboardToastController = ClipboardToastController(
            settings: settings,
            screenshotMetadataRegistry: screenshotClipboardMetadataRegistry,
            onStateChange: { [weak self] _ in self?.refreshStatusMenu() },
            onToastChange: { [weak self] model in
                guard let self else { return }
                if let model {
                    self.cancelPendingUtilityToast()
                    self.presentGeneralToast(
                        model,
                        duration: self.settings.toastDuration
                    )
                } else {
                    self.toastPresentationCoordinator?.hideGeneral()
                }
            },
            onToastUpdate: { [weak self] model in
                self?.toastPresentationCoordinator?.updateGeneral(model)
            },
            onImagePreview: { [weak self] action in
                self?.clipboardImagePreviewOpener?.open(
                    action.request,
                    isCurrent: action.isCurrent
                )
            },
            tokenizer: clipboardTokenizer
        )
    }

    private func installClipboardUtilities() {
        installImageConversionController()
        installAutomaticClipboardImageController()
        installMarkdownController()
        installClearURLsController()
    }

    private func installImageConversionController() {
        clipboardImageConversionController = ClipboardImageConversionController(
            expirationInterval: settings.clipboardImageConversionAutoDeleteInterval,
            outputFormat: { [weak self] in self?.settings.imageOutputFormat ?? .webP },
            outputQuality: { [weak self] in
                self?.settings.clipboardImageQuality ?? ClipboardImageConversionPolicy.quality
            },
            onConverted: { [weak self] urls, changeCount, sourceChangeCount, skippedImageCount in
                guard let self, !urls.isEmpty else { return }
                let copyContext = self.convertedImageToastCopyContext(
                    sourceChangeCount: sourceChangeCount,
                    automaticGenerationMatches:
                        self.clipboardImageConversionOwnership.automaticGeneration == self.utilityToastGeneration
                )
                let generation = self.utilityToastGeneration
                Task { @MainActor [weak self] in
                    guard let self,
                          self.utilityToastGeneration == generation,
                          NSPasteboard.general.changeCount == changeCount else {
                        return
                    }
                    if let copyContext {
                        self.presentConvertedImageToast(
                            urls,
                            changeCount: changeCount,
                            copyContext: copyContext,
                            expectedGeneration: generation,
                            skippedImageCount: skippedImageCount
                        )
                    }
                    await self.clipboardToastController?.acknowledgeClipboardChange(
                        changeCount,
                        matchingFiles: urls
                    )
                }
            },
            onMessage: { [weak self] message in
                guard let self else { return }
                if message == "No image to convert",
                   !self.clipboardImageConversionOwnership.shouldPresentNoImageMessage(
                       utilityGeneration: self.utilityToastGeneration
                   ) {
                    return
                }
                self.presentUtilityToast(
                    message,
                    style: .image,
                    symbolName: "photo.badge.exclamationmark"
                )
            }
        )
        clipboardImageConversionHotKey = GlobalHotKey(shortcut: .clipboardImageConversion) { [weak self] in
            guard let self, self.settings.clipboardImageConversionAvailable else { return }
            self.startImageConversion()
        }
    }
    private func installAutomaticClipboardImageController() {
        clipboardAutoImageConversionController = ClipboardAutoImageConversionController(
            settings: settings,
            onCaptureResult: { [weak self] capture, outputFormat in
                self?.startAutomaticImageConversion(
                    capture: capture,
                    outputFormat: outputFormat
                )
            }
        )
    }

    private func installMarkdownController() {
        guard let clipboardTokenizer else {
            preconditionFailure("Clipboard tokenizer must be installed first")
        }
        clipboardMarkdownController = ClipboardMarkdownController(
            tokenizer: clipboardTokenizer,
            tokenCountsEnabled: { [weak self] in
                self?.settings.clipboardTokenCountsAvailable ?? false
            }
        )
        clipboardMarkdownHotKey = GlobalHotKey(shortcut: .cleanMarkdown) { [weak self] in
            guard let self, self.settings.markdownCleanupAvailable else { return }
            self.cleanMarkdownClipboard(trigger: .hotKey)
        }
    }

    private func installClearURLsController() {
        do {
            let rules = try ClearURLsRuleSet.loadBundled()
            let cleaner = ClearURLsURLCleaner(ruleSet: rules)
            clipboardClearURLsController = try ClipboardClearURLsController(
                settings: settings,
                rules: rules,
                onResult: { [weak self] result in
                    self?.handleClearURLsResult(result)
                }
            )
            browserLinkRoutingController = BrowserLinkRoutingController(
                settings: settings,
                cleaner: cleaner
            )
        } catch {
            presentUtilityToast(
                "ClearURLs rules unavailable",
                style: .text,
                symbolName: "link.badge.xmark"
            )
        }
    }

    private func installTwitchController() {
        let controller = TwitchNotificationController(settings: settings)
        twitchNotificationController = controller
        controller.onStateChange = { [weak self] in
            self?.refreshStatusMenu()
            self?.toolsWindowController?.refreshTwitchView()
        }
        controller.onOnlineStreamsChange = { [weak self] streams in
            self?.statusMenuController?.refreshTwitchStreams(streams)
        }
        controller.onStreamLive = { [weak self] stream, profileImageData in
            self?.presentTwitchToast(for: stream, profileImageData: profileImageData)
        }
        controller.onTestProfile = { [weak self] payload in
            self?.presentTwitchProfileTest(payload)
        }
        controller.onStreamsLiveSummary = { [weak self] count in
            self?.presentTwitchSummaryToast(count: count)
        }
    }

    private func installTemporaryVolumeFeature() {
        temporaryVolumeFeature = TemporaryVolumeFeature(
            isEnabled: { [weak self] in self?.settings.temporaryVolumeControlsEnabled == true },
            onStateChange: { [weak self] in
                self?.statusMenuController?.refreshTemporaryVolumeMenu()
            },
            onFailure: { [weak self] error in
                guard let self else { return }
                self.presentTemporaryVolumeToast(
                    error.localizedDescription,
                    symbolName: "speaker.slash",
                    duration: self.settings.toastDuration + 1
                )
            },
            onEvent: { [weak self] event in
                guard let self else { return }
                let content = event.toastContent
                self.presentTemporaryVolumeToast(
                    content.message,
                    symbolName: content.symbolName,
                    duration: self.settings.toastDuration + 1
                )
            }
        )
    }

    private func installMusicAutoLaunchController() {
        musicAutoLaunchController = MusicAutoLaunchController(settings: settings) { [weak self] in
            self?.presentUtilityToast(
                "Couldn’t open the music replacement.",
                style: .generic,
                symbolName: "music.note"
            )
        }
    }

    private func installSettingsChangeHandler() {
        settings.onChange = { [weak self] in
            guard let self else { return }
            self.clipboardImageConversionController?.updateExpirationInterval(
                self.settings.clipboardImageConversionAutoDeleteInterval
            )
            self.clipboardToastController?.applySettings()
            self.textSelectionController?.applySettings()
            self.clipboardAutoImageConversionController?.applySettings()
            self.syncImageConversionHotKey()
            self.syncMarkdownHotKey()
            self.syncClearURLsClipboardCleaner()
            self.microphoneToastController?.applySettings()
            self.musicAutoLaunchController?.applySettings()
            self.syncFeatureAvailability()
            self.refreshStatusMenu()
            self.toolsWindowController?.refreshSettings()
        }
        settings.onTwitchSettingsChange = { [weak self] in
            guard let self else { return }
            self.twitchNotificationController?.applySettings()
            self.toolsWindowController?.refreshTwitchView()
        }
        settings.onAppearanceChange = { [weak self] in
            guard let self else { return }
            AppTheme.apply(self.settings.appearance)
            self.toastPresentationCoordinator?.refreshAppearance()
            self.appLauncherFeature?.refreshAppearance()
            self.toolsWindowController?.refreshAppearance()
            self.textSelectionController?.refreshAppearance()
        }
    }

    private func observeSystemAppearanceChanges() {
        systemAppearanceObservation = NSApplication.shared.observe(
            \.effectiveAppearance,
            options: [.new]
        ) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.settings.appearance == .system else { return }
                self.toastPresentationCoordinator?.refreshAppearance()
                self.toolsWindowController?.refreshAppearance()
                self.appLauncherFeature?.refreshAppearance()
                self.textSelectionController?.refreshAppearance()
            }
        }
    }

    private func startServices() {
        syncImageConversionHotKey()
        syncMarkdownHotKey()
        syncFeatureAvailability()
        syncClearURLsClipboardCleaner()
        installWorkspaceObservers()
        installFinderOpenTrashAlertMonitor()
        musicAutoLaunchController?.applySettings()
        clipboardToastController?.start()
        clipboardAutoImageConversionController?.start()
        if settings.twitchNotificationsAvailable, let controller = twitchNotificationController {
            Task { @MainActor [weak controller] in
                await controller?.requestKeychainAccessAtStartup()
            }
        }
        guard let toastPresentationCoordinator else {
            preconditionFailure("Toast presentation coordinator must be installed first")
        }
        microphoneToastController = MicrophoneToastController(
            toastPresentationCoordinator: toastPresentationCoordinator,
            settings: settings
        )
        microphoneToastController?.start()
    }
}
extension AppDelegate {
    private func installTextSelectionController() {
        guard let clipboardTokenizer else {
            preconditionFailure("Clipboard tokenizer must be installed before text selection")
        }
        let reader = CrossAppTextSelectionReader()
        let controller = TextSelectionController(
            settings: settings,
            tokenizer: clipboardTokenizer,
            reader: reader
        )
        textSelectionController = controller
        controller.start()
    }
}

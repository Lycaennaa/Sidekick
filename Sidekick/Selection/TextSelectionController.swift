import AppKit

@MainActor
final class TextSelectionController {
    private enum TokenizationState: Equatable {
        case notRequested
        case pending
        case completed(Int)
        case failed

        var tokenCount: Int? {
            guard case let .completed(count) = self else { return nil }
            return count
        }

        var isPending: Bool {
            if case .pending = self { return true }
            return false
        }
    }

    private struct ActiveSelection {
        let capture: CrossAppTextSelection
        let baseMetrics: TextSelectionMetrics
        let localFileURL: URL?
        var tokenizationState: TokenizationState

        var metrics: TextSelectionMetrics {
            TextSelectionMetrics(
                wordCount: baseMetrics.wordCount,
                nonWhitespaceCharacterCount: baseMetrics.nonWhitespaceCharacterCount,
                tokenCount: tokenizationState.tokenCount
            )
        }
    }

    private static let dismissalMask: NSEvent.EventTypeMask = [
        .leftMouseDown,
        .rightMouseDown,
        .otherMouseDown,
        .keyDown
    ]

    private let settings: AppSettings
    private let tokenizer: any ClipboardTokenCounting
    private let reader: CrossAppTextSelectionReader
    private let analysisWorker = TextSelectionAnalysisWorker()
    private let popup: TextSelectionPopupController

    private var pointerReleaseMonitor: Any?
    private var globalDismissalMonitor: Any?
    private var localDismissalMonitor: Any?
    private var captureTask: Task<Void, Never>?
    private var tokenCountTask: Task<Void, Never>?
    private var selectionGeneration: UInt64 = 0
    private var activeSelection: ActiveSelection?
    private var activeCutAuthorization: AccessibilityDeleteAuthorization?

    init(
        settings: AppSettings,
        tokenizer: any ClipboardTokenCounting,
        reader: CrossAppTextSelectionReader = CrossAppTextSelectionReader(),
        popup: TextSelectionPopupController = TextSelectionPopupController()
    ) {
        self.settings = settings
        self.tokenizer = tokenizer
        self.reader = reader
        self.popup = popup
        popup.onAction = { [weak self] action in
            Task { @MainActor [weak self] in
                await self?.perform(action)
            }
        }
    }

    func start() {
        refreshAccessibilityAuthorization()
    }

    func stop() {
        stopMonitoring()
        clearActiveSelection()
    }

    func refreshAccessibilityAuthorization() {
        guard settings.textSelectionEnabled else {
            stopMonitoring()
            clearActiveSelection()
            return
        }
        guard reader.isAccessibilityTrusted else {
            stopMonitoring()
            clearActiveSelection()
            return
        }
        installMonitoringIfNeeded()
    }

    func applySettings() {
        refreshAccessibilityAuthorization()
        guard let activeSelection else { return }

        if let bundleIdentifier = activeSelection.capture.applicationBundleIdentifier,
           settings.excludedSelectionApplicationBundleIdentifiers.contains(bundleIdentifier) {
            clearActiveSelection()
            return
        }

        if settings.selectionTokenCountsEnabled,
           case .notRequested = activeSelection.tokenizationState {
            beginTokenCount(for: activeSelection.capture)
        } else {
            render(activeSelection)
        }
    }

    private func installMonitoringIfNeeded() {
        guard pointerReleaseMonitor == nil else { return }

        pointerReleaseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.captureAfterPointerRelease()
            }
        }
        globalDismissalMonitor = NSEvent.addGlobalMonitorForEvents(matching: Self.dismissalMask) { [weak self] event in
            let isKeyDown = event.type == .keyDown
            let isEscape = isKeyDown && event.keyCode == 53
            Task { @MainActor [weak self] in
                self?.handleDismissalInput(isKeyDown: isKeyDown, isEscape: isEscape)
            }
        }
        localDismissalMonitor = NSEvent.addLocalMonitorForEvents(matching: Self.dismissalMask) { [weak self] event in
            let isKeyDown = event.type == .keyDown
            let isEscape = isKeyDown && event.keyCode == 53
            Task { @MainActor [weak self] in
                self?.handleDismissalInput(isKeyDown: isKeyDown, isEscape: isEscape)
            }
            return event
        }
    }

    private func stopMonitoring() {
        if let pointerReleaseMonitor {
            NSEvent.removeMonitor(pointerReleaseMonitor)
            self.pointerReleaseMonitor = nil
        }
        if let globalDismissalMonitor {
            NSEvent.removeMonitor(globalDismissalMonitor)
            self.globalDismissalMonitor = nil
        }
        if let localDismissalMonitor {
            NSEvent.removeMonitor(localDismissalMonitor)
            self.localDismissalMonitor = nil
        }
    }

    private func captureAfterPointerRelease() {
        clearActiveSelection()
        guard reader.isAccessibilityTrusted,
              let frontmostApplication = NSWorkspace.shared.frontmostApplication,
              frontmostApplication.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            return
        }

        let processIdentifier = frontmostApplication.processIdentifier
        let generation = selectionGeneration
        let excludedBundleIdentifiers = settings.excludedSelectionApplicationBundleIdentifiers
        let reader = self.reader
        captureTask = Task { @MainActor [weak self, reader] in
            do {
                try await Task.sleep(for: .milliseconds(120))
            } catch {
                return
            }

            guard !Task.isCancelled,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier,
                  let application = NSWorkspace.shared.runningApplications.first(
                    where: { $0.processIdentifier == processIdentifier }
                  ) else {
                return
            }

            let capture = await reader.readSelection(
                from: application,
                excluding: excludedBundleIdentifiers
            )
            guard !Task.isCancelled,
                  let self,
                  self.selectionGeneration == generation,
                  reader.isAccessibilityTrusted,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier,
                  let capture,
                  Self.hasAtLeastTwoCharacters(capture.text),
                  let bundleIdentifier = capture.applicationBundleIdentifier,
                  !self.settings.excludedSelectionApplicationBundleIdentifiers.contains(bundleIdentifier) else {
                return
            }

            let analysis: TextSelectionPresentationAnalysis
            do {
                analysis = try await analysisWorker.analyze(capture.text)
            } catch {
                return
            }

            guard !Task.isCancelled,
                  self.selectionGeneration == generation,
                  reader.isAccessibilityTrusted,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier,
                  !self.settings.excludedSelectionApplicationBundleIdentifiers.contains(bundleIdentifier) else {
                return
            }

            self.captureTask = nil
            self.present(capture, analysis: analysis)
        }
    }

    @discardableResult
    func present(
        _ capture: CrossAppTextSelection,
        analysis: TextSelectionPresentationAnalysis
    ) -> Task<Void, Never>? {
        invalidateCutAuthorization()
        activeSelection = ActiveSelection(
            capture: capture,
            baseMetrics: analysis.metrics,
            localFileURL: analysis.localFileURL,
            tokenizationState: .notRequested
        )
        if settings.selectionTokenCountsEnabled {
            return beginTokenCount(for: capture)
        }
        if let activeSelection {
            render(activeSelection)
        }
        return nil
    }

    func beginCutAuthorization(for captureID: UUID) -> AccessibilityDeleteAuthorization? {
        guard let activeSelection,
              activeSelection.capture.id == captureID,
              activeSelection.capture.canCut else {
            return nil
        }
        invalidateCutAuthorization()
        let authorization = AccessibilityDeleteAuthorization()
        activeCutAuthorization = authorization
        return authorization
    }

    private static func hasAtLeastTwoCharacters(_ text: String) -> Bool {
        text.first != nil && text.dropFirst().first != nil
    }

    @discardableResult
    private func beginTokenCount(for capture: CrossAppTextSelection) -> Task<Void, Never>? {
        guard settings.selectionTokenCountsEnabled,
              var active = activeSelection,
              active.capture.id == capture.id,
              case .notRequested = active.tokenizationState else {
            return nil
        }

        tokenCountTask?.cancel()
        let generation = selectionGeneration
        active.tokenizationState = .pending
        activeSelection = active
        render(active)

        let tokenizer = self.tokenizer
        let reader = self.reader
        let task = Task { @MainActor [weak self, tokenizer, reader] in
            let result: Result<Int, Error>
            do {
                result = .success(try await tokenizer.countTokens(in: capture.text))
            } catch {
                result = .failure(error)
            }

            guard let self,
                  !Task.isCancelled,
                  self.selectionGeneration == generation,
                  reader.isAccessibilityTrusted,
                  var current = self.activeSelection,
                  current.capture.id == capture.id,
                  current.capture.text == capture.text else {
                return
            }

            switch result {
            case let .success(count):
                current.tokenizationState = .completed(count)
            case .failure:
                current.tokenizationState = .failed
            }
            self.activeSelection = current
            self.tokenCountTask = nil
            self.render(current)
        }
        tokenCountTask = task
        return task
    }

    private func render(_ active: ActiveSelection) {
        let visibility = TextSelectionCountVisibility(
            words: settings.selectionWordCountsEnabled,
            characters: settings.selectionCharacterCountsEnabled,
            tokens: settings.selectionTokenCountsEnabled
        )
        let actions = TextSelectionAction.visibleActions(
            order: settings.selectionActionOrder,
            enabled: settings.selectionEnabledActions,
            canCut: active.capture.canCut,
            hasLocalFilePath: active.localFileURL != nil
        )
        let hasVisibleCounts = visibility.words
            || visibility.characters
            || (visibility.tokens && active.metrics.tokenCount != nil)
        let waitingForTokenCount = visibility.tokens && active.tokenizationState.isPending
        guard hasVisibleCounts || !actions.isEmpty || waitingForTokenCount else {
            clearActiveSelection()
            return
        }

        popup.show(
            metrics: active.metrics,
            visibility: visibility,
            tokenCountPending: active.tokenizationState.isPending,
            selectionBounds: active.capture.placementBounds,
            actions: actions
        )
    }

    func perform(_ action: TextSelectionAction) async {
        guard reader.isAccessibilityTrusted else {
            clearActiveSelection()
            return
        }
        guard let activeSelection,
              settings.selectionEnabledActions.contains(action),
              action != .cut || activeSelection.capture.canCut else {
            return
        }
        let capture = activeSelection.capture
        let generation = selectionGeneration
        switch action {
        case .copy:
            guard TextSelectionActionPerformer.copyToClipboard(capture.text) else { return }
        case .cut:
            guard let authorization = beginCutAuthorization(for: capture.id) else { return }
            let didCut = await TextSelectionActionPerformer.cutSelection(
                capture.text,
                deleteSelection: {
                    await reader.deleteSelectedText(capture, authorization: authorization)
                }
            )
            if activeCutAuthorization === authorization {
                activeCutAuthorization = nil
            }
            guard didCut,
                  selectionGeneration == generation,
                  self.activeSelection?.capture.id == capture.id else {
                return
            }
        case .search:
            guard TextSelectionActionPerformer.openSearchInDefaultBrowser(
                for: capture.text,
                using: settings.selectionSearchEngine
            ) else {
                return
            }
        case .openInFinder:
            guard let fileURL = activeSelection.localFileURL else { return }
            TextSelectionActionPerformer.revealInFinder(fileURL)
        }
        guard selectionGeneration == generation,
              self.activeSelection?.capture.id == capture.id else {
            return
        }
        clearActiveSelection()
    }

    func handleDismissalInput(
        isKeyDown: Bool,
        isEscape: Bool,
        pointerLocation: CGPoint? = nil
    ) {
        if isEscape || isKeyDown {
            clearActiveSelection()
            return
        }
        let pointerLocation = pointerLocation ?? NSEvent.mouseLocation
        guard popup.isVisible, !popup.frame.contains(pointerLocation) else { return }
        clearActiveSelection()
    }

    private func clearActiveSelection() {
        selectionGeneration &+= 1
        invalidateCutAuthorization()
        captureTask?.cancel()
        captureTask = nil
        tokenCountTask?.cancel()
        tokenCountTask = nil
        activeSelection = nil
        popup.dismiss()
    }

    private func invalidateCutAuthorization() {
        activeCutAuthorization?.invalidate()
        activeCutAuthorization = nil
    }
}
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
        var tokenGraceExpired = false

        var metrics: TextSelectionMetrics {
            TextSelectionMetrics(
                wordCount: baseMetrics.wordCount,
                nonWhitespaceCharacterCount: baseMetrics.nonWhitespaceCharacterCount,
                tokenCount: tokenizationState.tokenCount
            )
        }
    }

    private static let scrollDismissalThreshold: CGFloat = 0.5
    private static let postReleaseSettleDelay: Duration = .milliseconds(50)

    private let settings: AppSettings
    private let tokenizer: any ClipboardTokenCounting
    private let reader: CrossAppTextSelectionReader
    private let pasteboard: NSPasteboard
    private let analysisWorker = TextSelectionAnalysisWorker()
    private let popup: TextSelectionPopupController
    private let tokenGraceDuration: Duration

    private var eventMonitor: TextSelectionEventMonitor?
    private var captureTask: Task<Void, Never>?
    private var tokenCountTask: Task<Void, Never>?
    private var tokenGraceTask: Task<Void, Never>?
    private var selectionGeneration: UInt64 = 0
    private var activeSelection: ActiveSelection?
    private var activeCutAuthorization: AccessibilityDeleteAuthorization?

    init(
        settings: AppSettings,
        tokenizer: any ClipboardTokenCounting,
        reader: CrossAppTextSelectionReader = CrossAppTextSelectionReader(),
        popup: TextSelectionPopupController = TextSelectionPopupController(),
        tokenGraceDuration: Duration = .milliseconds(120),
        pasteboard: NSPasteboard = .general
    ) {
        self.settings = settings
        self.tokenizer = tokenizer
        self.reader = reader
        self.pasteboard = pasteboard
        self.popup = popup
        self.tokenGraceDuration = tokenGraceDuration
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
        eventMonitor?.stop()
        clearActiveSelection()
    }

    func refreshAppearance() {
        popup.refreshAppearance()
    }

    func refreshAccessibilityAuthorization() {
        guard settings.textSelectionEnabled, reader.isAccessibilityTrusted else {
            eventMonitor?.stop()
            clearActiveSelection()
            return
        }
        installMonitoringIfNeeded()
    }

    func applySettings() {
        refreshAccessibilityAuthorization()
        guard let activeSelection else { return }

        if isExcluded(bundleIdentifier: activeSelection.capture.applicationBundleIdentifier) {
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

    @discardableResult
    func present(
        _ capture: CrossAppTextSelection,
        analysis: TextSelectionPresentationAnalysis
    ) -> Task<Void, Never>? {
        invalidateCutAuthorization()
        tokenGraceTask?.cancel()
        tokenGraceTask = nil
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
        guard await executeAction(
            action,
            activeSelection: activeSelection,
            generation: generation
        ) else {
            return
        }
        guard selectionGeneration == generation,
              self.activeSelection?.capture.id == capture.id else {
            return
        }
        clearActiveSelection()
    }

    private func executeAction(
        _ action: TextSelectionAction,
        activeSelection: ActiveSelection,
        generation: UInt64
    ) async -> Bool {
        let capture = activeSelection.capture
        switch action {
        case .copy:
            return TextSelectionActionPerformer.copyToClipboard(capture.text, pasteboard: pasteboard)
        case .cut:
            return await executeCutAction(capture: capture, generation: generation)
        case .search:
            return TextSelectionActionPerformer.openSearchInDefaultBrowser(
                for: capture.text,
                using: settings.selectionSearchEngine
            )
        case .openInFinder:
            guard let fileURL = activeSelection.localFileURL else { return false }
            TextSelectionActionPerformer.revealInFinder(fileURL)
            return true
        }
    }

    private func executeCutAction(capture: CrossAppTextSelection, generation: UInt64) async -> Bool {
        guard let authorization = beginCutAuthorization(for: capture.id) else { return false }
        let didCut = await TextSelectionActionPerformer.cutSelection(
            capture.text,
            pasteboard: pasteboard,
            deleteSelection: {
                await reader.deleteSelectedText(capture, authorization: authorization)
            }
        )
        if activeCutAuthorization === authorization {
            activeCutAuthorization = nil
        }
        return didCut
            && selectionGeneration == generation
            && self.activeSelection?.capture.id == capture.id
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
        if popup.isVisible {
            guard !popup.frame.contains(pointerLocation) else { return }
            clearActiveSelection()
            return
        }
        guard captureTask != nil || activeSelection != nil else { return }
        clearActiveSelection()
    }

    func handleScrollDismissal(deltaX: CGFloat = 0, deltaY: CGFloat = 1) {
        guard abs(deltaX) > Self.scrollDismissalThreshold
            || abs(deltaY) > Self.scrollDismissalThreshold else {
            return
        }
        guard popup.isVisible || captureTask != nil || activeSelection != nil else { return }
        clearActiveSelection()
    }

    func handleWorkspaceChange() {
        clearActiveSelection()
    }

    private func installMonitoringIfNeeded() {
        if eventMonitor == nil {
            eventMonitor = TextSelectionEventMonitor(handlers: TextSelectionEventMonitor.Handlers(
                onSelectionGesture: { [weak self] gesture in
                    self?.captureAfterPointerRelease(gesture: gesture)
                },
                onDismissalInput: { [weak self] isKeyDown, isEscape, pointerLocation in
                    self?.handleDismissalInput(
                        isKeyDown: isKeyDown,
                        isEscape: isEscape,
                        pointerLocation: pointerLocation
                    )
                },
                onScrollDismissal: { [weak self] deltaX, deltaY in
                    self?.handleScrollDismissal(deltaX: deltaX, deltaY: deltaY)
                },
                onWorkspaceChange: { [weak self] in
                    self?.handleWorkspaceChange()
                }
            ))
        }
        eventMonitor?.startIfNeeded()
    }

    private func captureAfterPointerRelease(gesture: TextSelectionGesture) {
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
            try? await Task.sleep(for: Self.postReleaseSettleDelay)

            guard !Task.isCancelled,
                  let self,
                  self.selectionGeneration == generation,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier,
                  let application = NSWorkspace.shared.runningApplications.first(
                    where: { $0.processIdentifier == processIdentifier }
                  ) else {
                return
            }

            let isStillValid: @MainActor () -> Bool = { [weak self] in
                guard let self else { return false }
                return self.selectionGeneration == generation
                    && NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier
            }
            let capture = await reader.readSelection(
                from: application,
                excluding: excludedBundleIdentifiers,
                gesture: gesture,
                isStillValid: isStillValid
            )
            guard !Task.isCancelled,
                  isStillValid(),
                  reader.isAccessibilityTrusted,
                  let capture,
                  Self.hasAtLeastTwoCharacters(capture.text),
                  !self.isExcluded(bundleIdentifier: capture.applicationBundleIdentifier) else {
                return
            }

            guard let analysis = try? await analysisWorker.analyze(capture.text) else { return }

            // The reader rechecks its AX snapshot after analysis; these checks revalidate ownership after that await.
            guard await reader.matchesCurrentSelection(
                capture,
                from: application,
                excluding: excludedBundleIdentifiers,
                gesture: gesture,
                isStillValid: isStillValid
            ),
                  !Task.isCancelled,
                  isStillValid(),
                  reader.isAccessibilityTrusted,
                  !self.isExcluded(bundleIdentifier: capture.applicationBundleIdentifier) else {
                return
            }

            self.captureTask = nil
            self.present(capture, analysis: analysis)
        }
    }

}

extension TextSelectionController {
    private func isExcluded(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return settings.excludedSelectionApplicationBundleIdentifiers.contains(bundleIdentifier)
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
        tokenGraceTask?.cancel()
        let generation = selectionGeneration
        active.tokenizationState = .pending
        active.tokenGraceExpired = tokenGraceDuration == .zero
        activeSelection = active
        render(active)

        if !active.tokenGraceExpired {
            scheduleTokenGraceExpiration(for: capture.id, generation: generation)
        }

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

            self.tokenGraceTask?.cancel()
            self.tokenGraceTask = nil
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

    private func scheduleTokenGraceExpiration(for captureID: UUID, generation: UInt64) {
        let graceDuration = tokenGraceDuration
        tokenGraceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: graceDuration)
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  self.selectionGeneration == generation,
                  self.reader.isAccessibilityTrusted,
                  var current = self.activeSelection,
                  current.capture.id == captureID,
                  current.tokenizationState.isPending else {
                return
            }
            current.tokenGraceExpired = true
            self.activeSelection = current
            self.tokenGraceTask = nil
            self.render(current)
        }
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
        let hasImmediateContent = visibility.words
            || visibility.characters
            || (visibility.tokens && active.metrics.tokenCount != nil)
            || !actions.isEmpty
        let waitingForTokenCount = visibility.tokens && active.tokenizationState.isPending
        guard hasImmediateContent || waitingForTokenCount else {
            clearActiveSelection()
            return
        }

        let deferForTokenCount = waitingForTokenCount
            && (!active.tokenGraceExpired || !hasImmediateContent)
        popup.show(
            metrics: active.metrics,
            visibility: visibility,
            tokenCountPending: deferForTokenCount,
            selectionBounds: active.capture.placementBounds,
            actions: actions
        )
    }

    private func clearActiveSelection() {
        selectionGeneration &+= 1
        invalidateCutAuthorization()
        captureTask?.cancel()
        captureTask = nil
        tokenCountTask?.cancel()
        tokenCountTask = nil
        tokenGraceTask?.cancel()
        tokenGraceTask = nil
        activeSelection = nil
        popup.dismiss()
    }

    private func invalidateCutAuthorization() {
        activeCutAuthorization?.invalidate()
        activeCutAuthorization = nil
    }
}

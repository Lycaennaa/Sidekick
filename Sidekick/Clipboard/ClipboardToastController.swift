import AppKit

@MainActor
final class ClipboardToastController: NSObject {
    private let settings: AppSettings
    private let pasteboard: NSPasteboard
    private let now: () -> Date
    private let sourceApplication: () -> ClipboardSourceApplication?
    private let workspaceNotificationCenter: NotificationCenter
    private let onStateChange: (ClipboardToastState.Status) -> Void
    private let payloadPipeline: ClipboardToastPayloadPipeline

    private var state: ClipboardToastState
    private let pollHub: PasteboardPollHub
    private var pollRegistration: UUID?
    private var pauseTimer: Timer?
    private var started = false
    private var isObservingWorkspace = false

    init(
        settings: AppSettings,
        pasteboard: NSPasteboard = .general,
        screenshotMetadataRegistry: ScreenshotClipboardMetadataRegistry = ScreenshotClipboardMetadataRegistry(),
        now: @escaping () -> Date = Date.init,
        sourceApplication: @escaping () -> ClipboardSourceApplication? = {
            guard let application = NSWorkspace.shared.frontmostApplication else { return nil }
            return ClipboardSourceApplication(
                name: application.localizedName ?? application.bundleIdentifier,
                bundleIdentifier: application.bundleIdentifier
            )
        },
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        imageWorker: any ClipboardImageEnriching = ClipboardImageEnrichmentWorker(),
        fileURLReader: any PasteboardFileURLReading = SystemPasteboardFileURLReader(),
        payloadReader: any PasteboardPayloadReading = SystemPasteboardPayloadReader(),
        onStateChange: @escaping (ClipboardToastState.Status) -> Void = { _ in },
        onToastChange: @escaping (ToastModel?) -> Void = { _ in },
        onToastUpdate: @escaping (ToastModel) -> Void = { _ in },
        onImagePreview: ClipboardToastPayloadPipeline.ImagePreviewHandler? = nil,
        tokenizer: ClipboardTokenizer = ClipboardTokenizer(),
        pollHub: PasteboardPollHub = PasteboardPollHub()
    ) {
        self.settings = settings
        self.pasteboard = pasteboard
        self.now = now
        self.sourceApplication = sourceApplication
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.payloadPipeline = ClipboardToastPayloadPipeline(
            settings: settings,
            pasteboard: pasteboard,
            screenshotMetadataRegistry: screenshotMetadataRegistry,
            imageWorker: imageWorker,
            fileURLReader: fileURLReader,
            payloadReader: payloadReader,
            onToastChange: onToastChange,
            onToastUpdate: onToastUpdate,
            onImagePreview: onImagePreview,
            tokenizer: tokenizer
        )
        self.onStateChange = onStateChange
        self.pollHub = pollHub
        state = ClipboardToastState(enabled: settings.clipboardToastAvailable)
        super.init()
    }

    var status: ClipboardToastState.Status {
        state.status
    }

    func start() {
        guard !started else { return }
        started = true
        syncWorkspaceObservation()
        reconcile(forceReseed: true)
    }

    func applySettings() {
        let didChange = state.setEnabled(settings.clipboardToastAvailable)
        syncWorkspaceObservation()
        guard didChange else {
            onStateChange(state.status)
            return
        }
        if !settings.clipboardToastAvailable {
            clearCurrentToast()
        }
        reconcile(forceReseed: settings.clipboardToastAvailable)
    }

    func pause(for interval: TimeInterval?) {
        let deadline = interval.map { now().addingTimeInterval($0) }
        guard state.beginPause(until: deadline) else { return }
        clearCurrentToast()
        reconcile()
    }

    func resume() {
        guard state.resume() else { return }
        reconcile(forceReseed: true)
    }

    func addSuspension(_ reason: ClipboardToastState.SuspensionReason) {
        guard state.addSuspension(reason) else { return }
        clearCurrentToast()
        reconcile()
    }

    func removeSuspension(_ reason: ClipboardToastState.SuspensionReason) {
        guard state.removeSuspension(reason) else { return }
        reconcile(forceReseed: state.suspensionReasons.isEmpty)
    }

    func terminate() {
        state.terminate()
        cancelPendingAcknowledgment()
        cancelPendingPayloadOperation()
        stopWorkspaceObservation()
        stopPollTimer()
        stopPauseTimer()
        clearCurrentToast()
        onStateChange(state.status)
    }

    @discardableResult
    func cancelPendingAcknowledgment() -> UInt64 {
        payloadPipeline.cancelPendingAcknowledgment()
    }

    func cancelPendingPayloadOperation() {
        payloadPipeline.cancelPendingPayloadOperation()
    }

    func toastDidDismiss(generation: UInt64) {
        payloadPipeline.toastDidDismiss(generation: generation)
    }

    func acknowledgeClipboardChange(_ changeCount: Int) {
        guard pasteboard.changeCount == changeCount else { return }
        cancelPendingPayloadOperation()
        state.seed(changeCount: changeCount)
        payloadPipeline.acknowledgeClipboardChange(
            changeCount,
            isCurrent: { [weak self] changeCount in
                self?.isCurrentObservation(changeCount) ?? false
            }
        )
    }

    func markClipboardChangeAsCut(_ changeCount: Int) {
        payloadPipeline.markClipboardChangeAsCut(changeCount)
    }

    func acknowledgeClipboardChange(_ changeCount: Int, matchingFiles urls: [URL]) async {
        guard await payloadPipeline.matchesFiles(urls, changeCount: changeCount) else { return }
        acknowledgeClipboardChange(changeCount)
    }

    private func syncWorkspaceObservation() {
        guard started, settings.clipboardToastAvailable else {
            stopWorkspaceObservation()
            return
        }
        guard !isObservingWorkspace else { return }
        workspaceNotificationCenter.addObserver(
            self,
            selector: #selector(sourceApplicationDidActivate(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        isObservingWorkspace = true
    }

    private func stopWorkspaceObservation() {
        guard isObservingWorkspace else { return }
        workspaceNotificationCenter.removeObserver(
            self,
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        isObservingWorkspace = false
    }
    private func reconcile(forceReseed: Bool = false) {
        let pauseExpired = state.expirePause(at: now())
        schedulePauseTimer()

        if started, state.status == .active {
            if forceReseed || pauseExpired || pollRegistration == nil {
                stopPollTimer()
                cancelPendingPayloadOperation()
                seedPasteboardState()
                startPollTimer()
            }
        } else {
            cancelPendingAcknowledgment()
            cancelPendingPayloadOperation()
            stopPollTimer()
        }

        onStateChange(state.status)
    }

    private func startPollTimer() {
        guard pollRegistration == nil else { return }
        pollRegistration = pollHub.register(owner: self) { [weak self] in
            self?.poll()
        }
    }

    private func stopPollTimer() {
        if let registration = pollRegistration {
            pollHub.unregister(registration)
            pollRegistration = nil
        }
    }

    private func schedulePauseTimer() {
        stopPauseTimer()
        guard case let .until(deadline) = state.pause else { return }

        let timer = Timer(
            timeInterval: max(0, deadline.timeIntervalSince(now())),
            target: self,
            selector: #selector(pauseTimerFired),
            userInfo: nil,
            repeats: false
        )
        RunLoop.main.add(timer, forMode: .common)
        pauseTimer = timer
    }

    private func stopPauseTimer() {
        pauseTimer?.invalidate()
        pauseTimer = nil
    }

    private func clearCurrentToast() {
        payloadPipeline.clearCurrentToast()
    }
    func dismissCurrentToast() {
        clearCurrentToast()
    }
    func prepareCurrentToastReplacement(forChangeCount changeCount: Int) -> UInt64? {
        payloadPipeline.prepareCurrentToastReplacement(forChangeCount: changeCount)
    }
    func hasCurrentToast(generation: UInt64) -> Bool {
        payloadPipeline.hasCurrentToast(generation: generation)
    }

    private func seedPasteboardState() {
        let changeCount = pasteboard.changeCount
        let source = sourceApplication()
        state.seed(changeCount: changeCount)
        payloadPipeline.reseed(
            sourceApplication: source,
            isCurrent: { [weak self] changeCount in
                self?.isCurrentObservation(changeCount) ?? false
            }
        )
    }

    func poll() {
        let changeCount = pasteboard.changeCount
        // Only sample the frontmost app when the pasteboard changed since the
        // last poll; the stable-payload path below does not use it. This
        // removes a workspace IPC + name lookup from every idle tick.
        guard changeCount != state.observedChangeCount else {
            // Unchanged: the pending-generation handshake below is the
            // stable-second-sample signal. Observe first so a change that
            // landed between polls still arms the pending generation.
            let generation = state.observe(changeCount: changeCount)
            guard let generation else { return }
            payloadPipeline.processStablePasteboard(
                changeCount: changeCount,
                generation: generation,
                isCurrent: { [weak self] generation in
                    self?.isCurrentPayload(generation) ?? false
                }
            )
            return
        }
        let changeCountBeforeSourceSample = changeCount
        let currentSourceApplication = sourceApplication()
        let changeCountAfterSourceSample = pasteboard.changeCount
        let sourceApplicationForChange = payloadPipeline.sourceApplicationForChange(
            current: currentSourceApplication,
            changedDuringSample: changeCountBeforeSourceSample != changeCountAfterSourceSample
        )
        // The gate above guarantees the count differed from the last
        // observation, so observe() arms a fresh pending generation and
        // returns nil. Record the change; the stable path runs on the
        // next poll once the count is unchanged.
        let previousChangeCount = state.observedChangeCount
        _ = state.observe(changeCount: changeCountAfterSourceSample)
        payloadPipeline.recordChangedPasteboard(
            sourceApplication: sourceApplicationForChange,
            sourceBundleIdentifierForExclusion: currentSourceApplication?.bundleIdentifier,
            previousChangeCount: previousChangeCount,
            currentChangeCount: changeCountAfterSourceSample
        )
        return
    }

    private func isCurrentObservation(_ changeCount: Int) -> Bool {
        state.observedChangeCount == changeCount
    }

    private func isCurrentPayload(_ generation: UInt64) -> Bool {
        state.status == .active && state.isCurrentGeneration(generation)
    }

    @objc private func sourceApplicationDidActivate(_ notification: Notification) {
        payloadPipeline.markSourceApplicationChanged()
    }

    @objc private func pauseTimerFired() {
        pauseTimer = nil
        reconcile(forceReseed: true)
    }
}

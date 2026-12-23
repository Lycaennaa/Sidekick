import AppKit
import CoreGraphics

@MainActor
final class ClipboardHistoryCaptureMonitor {
    var onCaptureStored: ((ClipboardHistoryEntry) -> Void)?
    var onCaptureFailure: ((Error) -> Void)?

    private let store: ClipboardHistoryStore
    private let authorization: ClipboardHistoryCaptureAuthorization
    private let pollHub: PasteboardPollHub
    private var pollRegistration: UUID?
    private var workspaceObserver: NSObjectProtocol?
    private var lockObserver: NSObjectProtocol?
    private var unlockObserver: NSObjectProtocol?
    private var isLocked = false
    private var isRunning = false
    private var lastChangeCount: Int?
    private var ignoredChangeCount: Int?
    private var lastExternalProcessIdentifier: pid_t?
    private var activeGeneration: UInt64?
    private var pendingCapture: (ClipboardHistoryCaptureSnapshot, UInt64)?
    private var processingTask: Task<Void, Never>?

    init(
        store: ClipboardHistoryStore,
        authorization: ClipboardHistoryCaptureAuthorization,
        pollHub: PasteboardPollHub = PasteboardPollHub()
    ) {
        self.store = store
        self.authorization = authorization
        self.pollHub = pollHub
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        isLocked = Self.currentSessionIsLocked()
        rememberFrontmostApplication()
        installObservers()
        seedPasteboardChangeCount()
        if !isLocked {
            beginCaptureSession()
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        if let registration = pollRegistration {
            pollHub.unregister(registration)
            pollRegistration = nil
        }
        activeGeneration = nil
        authorization.invalidate()
        pendingCapture = nil
        processingTask?.cancel()
        processingTask = nil
        removeObservers()
    }

    func targetProcessIdentifier() -> pid_t? {
        if let application = NSWorkspace.shared.frontmostApplication,
           application.bundleIdentifier != Bundle.main.bundleIdentifier {
            return application.processIdentifier
        }
        return lastExternalProcessIdentifier
    }

    func ignoreClipboardChangeCount(_ changeCount: Int) {
        lastChangeCount = changeCount
        ignoredChangeCount = changeCount
    }

    private func installObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
                as? NSRunningApplication else {
                return
            }
            Task { @MainActor [weak self] in
                self?.remember(application)
            }
        }
        let center = DistributedNotificationCenter.default()
        lockObserver = center.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.pauseForScreenLock() }
        }
        unlockObserver = center.addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.resumeAfterScreenUnlock() }
        }
    }

    private func removeObservers() {
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
            self.workspaceObserver = nil
        }
        let center = DistributedNotificationCenter.default()
        if let lockObserver {
            center.removeObserver(lockObserver)
            self.lockObserver = nil
        }
        if let unlockObserver {
            center.removeObserver(unlockObserver)
            self.unlockObserver = nil
        }
    }

    private func rememberFrontmostApplication() {
        if let application = NSWorkspace.shared.frontmostApplication {
            remember(application)
        }
    }

    private func remember(_ application: NSRunningApplication) {
        guard application.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        lastExternalProcessIdentifier = application.processIdentifier
    }

    private func beginCaptureSession() {
        activeGeneration = authorization.enable()
        seedPasteboardChangeCount()
        pollRegistration = pollHub.register(owner: self) { [weak self] in
            self?.captureClipboardChangeIfNeeded()
        }
    }

    private func pauseForScreenLock() {
        guard isRunning, !isLocked else { return }
        isLocked = true
        if let registration = pollRegistration {
            pollHub.unregister(registration)
            pollRegistration = nil
        }
        activeGeneration = nil
        authorization.invalidate()
        pendingCapture = nil
        seedPasteboardChangeCount()
    }

    private func resumeAfterScreenUnlock() {
        guard isRunning, isLocked else { return }
        isLocked = false
        beginCaptureSession()
    }

    private func seedPasteboardChangeCount() {
        lastChangeCount = NSPasteboard.general.changeCount
        ignoredChangeCount = nil
    }

    private func captureClipboardChangeIfNeeded() {
        guard isRunning, !isLocked else { return }
        let pasteboard = NSPasteboard.general
        let changeCount = pasteboard.changeCount
        guard changeCount != lastChangeCount else { return }
        lastChangeCount = changeCount
        guard changeCount != ignoredChangeCount else {
            ignoredChangeCount = nil
            return
        }
        guard let generation = activeGeneration,
              authorization.isCurrent(generation) else {
            return
        }
        let sourceApplication = currentSourceApplication
        guard let snapshot = ClipboardHistoryPasteboardCapture.capture(
            from: pasteboard,
            sourceApplication: sourceApplication
        ) else {
            return
        }
        pendingCapture = (snapshot, generation)
        processNextCapture()
    }

    private var currentSourceApplication: NSRunningApplication? {
        if let application = NSWorkspace.shared.frontmostApplication,
           application.bundleIdentifier != Bundle.main.bundleIdentifier {
            remember(application)
            return application
        }
        if let identifier = lastExternalProcessIdentifier {
            return NSRunningApplication(processIdentifier: identifier)
        }
        return nil
    }

    private func processNextCapture() {
        guard processingTask == nil, let pendingCapture else { return }
        self.pendingCapture = nil
        let (snapshot, generation) = pendingCapture
        processingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                guard let entry = try await self.store.record(
                    snapshot,
                    enrichment: {
                        await Task.detached(priority: .utility) {
                            ClipboardHistoryEnricher.enrich(snapshot)
                        }.value
                    },
                    authorization: self.authorization,
                    generation: generation
                ) else {
                    self.finishProcessing()
                    return
                }
                guard self.authorization.isCurrent(generation),
                      self.isRunning,
                      !self.isLocked else {
                    self.finishProcessing()
                    return
                }
                self.onCaptureStored?(entry)
            } catch {
                if self.authorization.isCurrent(generation), !self.isLocked {
                    self.onCaptureFailure?(error)
                }
            }
            self.finishProcessing()
        }
    }

    private func finishProcessing() {
        processingTask = nil
        processNextCapture()
    }

    private static func currentSessionIsLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else {
            return false
        }
        return session["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
}

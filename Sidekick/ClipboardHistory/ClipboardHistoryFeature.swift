import AppKit
import Carbon.HIToolbox
import CoreGraphics
import ServiceManagement

@MainActor
final class ClipboardHistoryFeature {
    var onNotice: ((String) -> Void)?
    var onPermissionStateChange: (() -> Void)?

    private let settings: AppSettings
    private let store: ClipboardHistoryStore
    private let authorization = ClipboardHistoryCaptureAuthorization()
    private let monitor: ClipboardHistoryCaptureMonitor
    private let panelController = ClipboardHistoryPanelController()
    private var historyHotKey: GlobalHotKey?
    private var shortcutsEnabled = false
    private var isStarted = false
    private var storageReady = false
    private var prepareTask: Task<Void, Never>?
    private var preparationGeneration: UInt64 = 0
    private var lastStorageNoticeDate: Date?

    init(
        settings: AppSettings,
        store: ClipboardHistoryStore = ClipboardHistoryStore(),
        pollHub: PasteboardPollHub = PasteboardPollHub()
    ) {
        self.settings = settings
        self.store = store
        monitor = ClipboardHistoryCaptureMonitor(store: store, authorization: authorization, pollHub: pollHub)
        monitor.onCaptureStored = { [weak self] _ in self?.refreshHistory() }
        monitor.onCaptureFailure = { [weak self] error in self?.presentStorageFailure(error) }
        panelController.onPaste = { [weak self] entry, processIdentifier in
            self?.paste(entry, into: processIdentifier)
        }
        panelController.onPin = { [weak self] id, isPinned in
            self?.setPinned(isPinned, id: id)
        }
        panelController.onDelete = { [weak self] id in self?.delete(id: id) }
        panelController.onClearUnpinned = { [weak self] in self?.clearUnpinned() }
    }

    func start() {
        guard !isStarted else { return }
        guard settings.clipboardHistoryAvailable else { return }
        isStarted = true
        storageReady = false
        preparationGeneration &+= 1
        let generation = preparationGeneration
        prepareTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.store.prepare()
                guard !Task.isCancelled,
                      self.isStarted,
                      self.preparationGeneration == generation else { return }
                self.storageReady = true
                guard self.settings.clipboardHistoryAvailable else { return }
                self.monitor.start()
                _ = self.synchronizeHistoryHotKey()
                self.ensureRegisteredAtLogin()
            } catch {
                guard !Task.isCancelled,
                      self.isStarted,
                      self.preparationGeneration == generation else { return }
                self.isStarted = false
                self.prepareTask = nil
                self.presentStorageFailure(error)
            }
        }
    }

    func stop() {
        preparationGeneration &+= 1
        isStarted = false
        storageReady = false
        prepareTask?.cancel()
        prepareTask = nil
        monitor.stop()
        historyHotKey?.stop()
        historyHotKey = nil
        panelController.close()
    }

    func applySettings(shortcutsEnabled: Bool) {
        self.shortcutsEnabled = shortcutsEnabled
        guard settings.clipboardHistoryAvailable else {
            monitor.stop()
            _ = synchronizeHistoryHotKey()
            panelController.close()
            return
        }
        if !isStarted {
            start()
        }
        guard storageReady else { return }
        monitor.start()
        _ = synchronizeHistoryHotKey()
    }

    func updateShortcut(_ shortcut: GlobalHotKey.Shortcut) -> Bool {
        guard !settings.shortcutConflictsWithSidekickShortcut(
            shortcut,
            excluding: .clipboardHistory
        ) else { return false }
        guard synchronizeHistoryHotKey(using: shortcut, notifyOnFailure: false) else {
            return false
        }
        settings.clipboardHistoryShortcut = shortcut
        return true
    }

    func openHistoryFromLauncher() {
        openHistory(targetProcessIdentifier: monitor.targetProcessIdentifier())
    }

    func openHistoryFromShortcut() {
        openHistory(targetProcessIdentifier: monitor.targetProcessIdentifier())
    }

    var isDirectPastePermissionGranted: Bool {
        CGPreflightPostEventAccess()
    }

    func setDirectPasteEnabled(_ enabled: Bool) {
        settings.clipboardHistoryDirectPasteEnabled = enabled
        if enabled, !CGPreflightPostEventAccess() {
            _ = CGRequestPostEventAccess()
        }
        onPermissionStateChange?()
    }

    func refreshPermissionStatus() {
        onPermissionStateChange?()
    }

    func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    func refreshAppearance() {
        panelController.refreshAppearance()
    }

    private func openHistory(targetProcessIdentifier: pid_t?) {
        guard settings.clipboardHistoryAvailable else { return }
        let originalTarget = targetProcessIdentifier
        Task { @MainActor [weak self] in
            guard let self,
                  await self.waitForStorageReady() else { return }
            let generation = self.preparationGeneration
            do {
                let entries = try await self.store.entries()
                guard !Task.isCancelled,
                      self.preparationGeneration == generation,
                      self.isStarted,
                      self.storageReady,
                      self.settings.clipboardHistoryAvailable else { return }
                self.panelController.open(entries: entries, targetProcessIdentifier: originalTarget)
            } catch {
                guard !Task.isCancelled,
                      self.preparationGeneration == generation,
                      self.isStarted,
                      self.storageReady,
                      self.settings.clipboardHistoryAvailable else { return }
                self.presentStorageFailure(error)
            }
        }
    }

    private func waitForStorageReady() async -> Bool {
        while true {
            guard !Task.isCancelled, settings.clipboardHistoryAvailable else { return false }
            if storageReady, isStarted { return true }
            if !isStarted { start() }
            guard let preparation = prepareTask else { return false }
            let generation = preparationGeneration
            await preparation.value
            guard !Task.isCancelled, settings.clipboardHistoryAvailable else { return false }
            if storageReady, isStarted { return true }
            guard isStarted, generation != preparationGeneration else { return false }
        }
    }

    @discardableResult
    private func synchronizeHistoryHotKey(
        using proposedShortcut: GlobalHotKey.Shortcut? = nil,
        notifyOnFailure: Bool = true
    ) -> Bool {
        let shortcut = proposedShortcut ?? settings.clipboardHistoryShortcut
        let shouldBeActive = settings.clipboardHistoryAvailable
            && shortcutsEnabled
            && storageReady
            && isStarted
        guard shouldBeActive || proposedShortcut != nil else {
            historyHotKey?.stop()
            historyHotKey = nil
            return true
        }
        if historyHotKey?.hasShortcut(shortcut) == true { return true }
        let replacement = makeHotKey(shortcut)
        guard replacement.start() == noErr else {
            if notifyOnFailure {
                onNotice?("Clipboard history shortcut is unavailable. Choose another shortcut in Settings.")
            }
            return false
        }
        historyHotKey?.stop()
        if shouldBeActive {
            historyHotKey = replacement
        } else {
            replacement.stop()
            historyHotKey = nil
        }
        return true
}

    private func makeHotKey(_ shortcut: GlobalHotKey.Shortcut) -> GlobalHotKey {
        GlobalHotKey(shortcut: shortcut) { [weak self] in
            self?.openHistoryFromShortcut()
        }
    }


    private func setPinned(_ isPinned: Bool, id: UUID) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.store.setPinned(isPinned, id: id)
                self.refreshHistory()
            } catch {
                self.presentStorageFailure(error)
            }
        }
    }

    private func delete(id: UUID) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.store.delete(id: id)
                self.refreshHistory()
            } catch {
                self.presentStorageFailure(error)
            }
        }
    }

    private func clearUnpinned() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.store.clearUnpinned()
                self.refreshHistory()
            } catch {
                self.presentStorageFailure(error)
            }
        }
    }

    private func refreshHistory() {
        Task { @MainActor [weak self] in
            guard let self, self.storageReady else { return }
            do {
                let entries = try await self.store.entries()
                guard self.isStarted else { return }
                self.panelController.update(entries: entries)
            } catch {
                self.presentStorageFailure(error)
            }
        }
    }

    private func paste(_ entry: ClipboardHistoryEntry, into processIdentifier: pid_t?) {
        guard storageReady else { return }
        let generation = preparationGeneration
        Task { @MainActor [weak self] in
            guard let self,
                  self.isStarted,
                  self.storageReady,
                  self.preparationGeneration == generation else { return }
            do {
                guard let payload = try await self.store.payload(for: entry.id),
                      !payload.items.isEmpty else {
                    return
                }
                guard !Task.isCancelled,
                      self.isStarted,
                      self.storageReady,
                      self.preparationGeneration == generation,
                      self.settings.clipboardHistoryAvailable else {
                    return
                }
                let pasteboardItems = payload.items.map { capturedItem in
                    let item = NSPasteboardItem()
                    for representation in capturedItem.representations {
                        item.setData(
                            representation.data,
                            forType: NSPasteboard.PasteboardType(rawValue: representation.typeIdentifier)
                        )
                    }
                    return item
                }
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                guard pasteboard.writeObjects(pasteboardItems) else { return }
                self.monitor.ignoreClipboardChangeCount(pasteboard.changeCount)

                guard self.settings.clipboardHistoryDirectPasteEnabled,
                      self.isDirectPastePermissionGranted,
                      let processIdentifier else {
                    return
                }
                Self.postPasteShortcut(to: processIdentifier)
            } catch {
                guard self.preparationGeneration == generation,
                      self.isStarted else { return }
                self.presentStorageFailure(error)
            }
        }
    }

    private static func postPasteShortcut(to processIdentifier: pid_t) {
        guard let keyDown = CGEvent(
            keyboardEventSource: nil,
            virtualKey: UInt16(kVK_ANSI_V),
            keyDown: true
        ),
        let keyUp = CGEvent(
            keyboardEventSource: nil,
            virtualKey: UInt16(kVK_ANSI_V),
            keyDown: false
        ) else {
            return
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.postToPid(processIdentifier)
        keyUp.postToPid(processIdentifier)
    }

    private func ensureRegisteredAtLogin() {
        guard SMAppService.mainApp.status == .notRegistered else { return }
        do {
            try SMAppService.mainApp.register()
        } catch {
            onNotice?("Sidekick needs to be allowed in System Settings > General > Login Items to capture clipboard history at login.")
        }
    }

    private func presentStorageFailure(_ error: Error) {
        let now = Date()
        guard lastStorageNoticeDate.map({ now.timeIntervalSince($0) > 30 }) ?? true else { return }
        lastStorageNoticeDate = now
        onNotice?("Clipboard history skipped this capture. \(error.localizedDescription)")
    }
}

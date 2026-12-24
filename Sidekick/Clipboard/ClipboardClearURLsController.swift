import AppKit
enum ClipboardClearURLsResult: Equatable {
    case cleaned(changeCount: Int)
    case unchanged
    case noText
    case stale
    case failed
    case replacementFailed(restoredChangeCount: Int)
    case restoreFailed
}

@MainActor
final class ClipboardClearURLsController {
    private static let snapshotLimits = PasteboardSnapshot.Limits(
        maximumBytes: 16 * 1_024 * 1_024,
        maximumItems: PasteboardSnapshot.defaultMaximumItems,
        maximumTypesPerItem: PasteboardSnapshotPolicy.maximumTypesPerItem
    )

    private struct TransformedSnapshot {
        let items: [NSPasteboardItem]
        let containsText: Bool
        let changed: Bool
    }

    private let settings: AppSettings
    private let pasteboard: any PasteboardAccess
    private let cleaner: ClearURLsURLCleaner
    private let fileURLReader: any PasteboardFileURLReading
    private let payloadReader: any PasteboardPayloadReading
    private let onResult: (ClipboardClearURLsResult) -> Void

    private let pollHub: PasteboardPollHub
    private var pollRegistration: UUID?
    private var cleaningTask: Task<Void, Never>?
    private var observation = ClipboardChangeObservationState()
    private var started = false
    private var isTerminated = false
    private var isSuspended = false
    private var mutationGeneration: UInt64 = 0

    init(
        settings: AppSettings,
        pasteboard: any PasteboardAccess = NSPasteboard.general,
        rules: ClearURLsRuleSet? = nil,
        bundle: Bundle = .main,
        fileURLReader: any PasteboardFileURLReading = SystemPasteboardFileURLReader(),
        payloadReader: any PasteboardPayloadReading = SystemPasteboardPayloadReader(),
        pollHub: PasteboardPollHub = PasteboardPollHub(),
        onResult: @escaping (ClipboardClearURLsResult) -> Void
    ) async throws {
        self.settings = settings
        self.pasteboard = pasteboard
        let loadedRules: ClearURLsRuleSet
        if let rules {
            loadedRules = rules
        } else {
            loadedRules = try await ClearURLsRuleSet.loadBundled(from: bundle)
        }
        self.cleaner = ClearURLsURLCleaner(ruleSet: loadedRules)
        self.fileURLReader = fileURLReader
        self.payloadReader = payloadReader
        self.onResult = onResult
        self.pollHub = pollHub
    }

    func start() {
        guard !started, !isTerminated, settings.trackingURLCleanupAvailable else { return }
        started = true
        observation.invalidate()
        startPollTimer()
        poll()
    }

    func applySettings() {
        guard !isTerminated else { return }
        if settings.trackingURLCleanupAvailable {
            if !started { start() }
        } else {
            stopMonitoring()
        }
    }

    func beginClipboardMutation() -> UInt64 {
        mutationGeneration &+= 1
        guard started, !isTerminated else { return mutationGeneration }
        isSuspended = true
        cancelCleaning()
        observation.invalidate()
        return mutationGeneration
    }

    func endClipboardMutation(_ generation: UInt64) {
        guard generation == mutationGeneration,
              started,
              !isTerminated,
              settings.trackingURLCleanupAvailable else {
            return
        }
        isSuspended = false
        observation.rearm(changeCount: pasteboard.changeCount)
    }

    func terminate() {
        guard !isTerminated else { return }
        isTerminated = true
        stopMonitoring()
    }

    func poll() {
        guard started, !isSuspended, !isTerminated, settings.trackingURLCleanupAvailable else { return }
        let currentChangeCount = pasteboard.changeCount
        let previousChangeCount = observation.observedChangeCount
        let generation = observation.observe(changeCount: currentChangeCount)
        if previousChangeCount != currentChangeCount {
            cancelCleaning()
            return
        }
        guard let generation else { return }
        beginCleaning(
            expectedChangeCount: currentChangeCount,
            generation: generation
        )
    }

    private func startPollTimer() {
        guard pollRegistration == nil else { return }
        pollRegistration = pollHub.register(owner: self) { [weak self] in
            self?.poll()
        }
    }

    private func stopMonitoring() {
        started = false
        isSuspended = false
        mutationGeneration &+= 1
        cancelCleaning()
        observation.invalidate()
        if let registration = pollRegistration {
            pollHub.unregister(registration)
            pollRegistration = nil
        }
    }

    private func cancelCleaning() {
        cleaningTask?.cancel()
        cleaningTask = nil
    }

    private func beginCleaning(expectedChangeCount: Int, generation: UInt64) {
        cancelCleaning()
        cleaningTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.clean(
                expectedChangeCount: expectedChangeCount,
                generation: generation
            )
            guard !Task.isCancelled,
                  !self.isTerminated,
                  self.started,
                  self.settings.trackingURLCleanupAvailable,
                  self.isCurrentGeneration(generation) else {
                return
            }
            self.cleaningTask = nil
            switch result {
            case let .cleaned(changeCount):
                guard self.pasteboard.changeCount == changeCount else { return }
                self.observation.seed(changeCount: changeCount)
            case let .replacementFailed(restoredChangeCount):
                guard self.pasteboard.changeCount == restoredChangeCount else { return }
                self.observation.seed(changeCount: restoredChangeCount)
            case .failed, .restoreFailed, .unchanged, .noText, .stale:
                break
            }
            self.onResult(result)
        }
    }

    private func clean(
        expectedChangeCount: Int,
        generation: UInt64
    ) async -> ClipboardClearURLsResult {
        switch await captureForCleaning(
            expectedChangeCount: expectedChangeCount,
            generation: generation
        ) {
        case let .result(result):
            return result
        case let .captured(snapshot):
            guard isCurrent(
                expectedChangeCount: expectedChangeCount,
                generation: generation
            ) else {
                return .stale
            }
            guard let transformed = await transformedSnapshot(snapshot) else { return .failed }
            guard transformed.containsText else { return .noText }
            guard transformed.changed else { return .unchanged }
            guard isCurrent(
                expectedChangeCount: expectedChangeCount,
                generation: generation
            ) else {
                return .stale
            }
            let replacementResult = await replaceSnapshot(
                snapshot: snapshot,
                items: transformed.items,
                expectedChangeCount: expectedChangeCount
            )
            return result(for: replacementResult, generation: generation)
        }
    }

    private func transformedSnapshot(
        _ snapshot: PasteboardSnapshot
    ) async -> TransformedSnapshot? {
        // Read the bytes on the main actor first (NSPasteboardItem is
        // main-actor only); only the pure regex cleaning runs detached,
        // returning plain Sendable data. NSPasteboardItems are rebuilt
        // on the main actor below. The snapshot's items are local copies
        // made by PasteboardSnapshot.capture, so revalidating against
        // the expected change count happens in the caller, not here.
        var itemDatas: [ItemData] = []
        itemDatas.reserveCapacity(snapshot.items.count)
        for sourceItem in snapshot.items {
            var pairs: [(type: NSPasteboard.PasteboardType, data: Data)] = []
            pairs.reserveCapacity(sourceItem.types.count)
            for type in sourceItem.types {
                guard let sourceData = sourceItem.data(forType: type) else { return nil }
                pairs.append((type: type, data: sourceData))
            }
            itemDatas.append(ItemData(pairs: pairs))
        }
        let cleaner = self.cleaner
        // Detached is intentional: this is pure CPU work over immutable
        // Sendable inputs with no actor or task-local relationship; the
        // result is awaited here and errors surface as nil.
        let cleaned: CleanedSnapshot = await Task.detached(priority: .userInitiated) {
            Self.cleanItems(itemDatas, using: cleaner)
        }.value
        var replacementItems: [NSPasteboardItem] = []
        replacementItems.reserveCapacity(cleaned.items.count)
        for cleanedItem in cleaned.items {
            let replacementItem = NSPasteboardItem()
            for pair in cleanedItem.pairs {
                guard replacementItem.setData(pair.data, forType: pair.type) else { return nil }
            }
            replacementItems.append(replacementItem)
        }
        return TransformedSnapshot(
            items: replacementItems,
            containsText: cleaned.containsText,
            changed: cleaned.changed
        )
    }

    private struct CleanedSnapshot: Sendable {
        let items: [ItemData]
        let containsText: Bool
        let changed: Bool
    }

    private nonisolated static func cleanItems(
        _ itemDatas: [ItemData],
        using cleaner: ClearURLsURLCleaner
    ) -> CleanedSnapshot {
        var cleanedItems: [ItemData] = []
        cleanedItems.reserveCapacity(itemDatas.count)
        var containsText = false
        var changed = false
        for itemData in itemDatas {
            var pairs: [(type: NSPasteboard.PasteboardType, data: Data)] = []
            pairs.reserveCapacity(itemData.pairs.count)
            for pair in itemData.pairs {
                var replacementData = pair.data
                if pair.type == .string || pair.type == .URL {
                    containsText = true
                    if let text = PasteboardPayloadReader.string(from: pair.data) {
                        let cleanedText = cleaner.clean(text)
                        if cleanedText != text {
                            replacementData = Data(cleanedText.utf8)
                            changed = true
                        }
                    }
                }
                pairs.append((type: pair.type, data: replacementData))
            }
            cleanedItems.append(ItemData(pairs: pairs))
        }
        return CleanedSnapshot(items: cleanedItems, containsText: containsText, changed: changed)
    }

    private struct ItemData: Sendable {
        let pairs: [(type: NSPasteboard.PasteboardType, data: Data)]
    }

    private func isCurrent(
        expectedChangeCount: Int,
        generation: UInt64
    ) -> Bool {
        !Task.isCancelled
            && !isTerminated
            && started
            && !isSuspended
            && settings.trackingURLCleanupAvailable
            && observation.isCurrentGeneration(generation)
            && pasteboard.changeCount == expectedChangeCount
    }

    private func isCurrentGeneration(_ generation: UInt64) -> Bool {
        !Task.isCancelled
            && !isTerminated
            && started
            && !isSuspended
            && observation.isCurrentGeneration(generation)
    }

}
extension ClipboardClearURLsController {
    private enum CleanCaptureResult {
        case captured(PasteboardSnapshot)
        case result(ClipboardClearURLsResult)
    }

    private func captureForCleaning(
        expectedChangeCount: Int,
        generation: UInt64
    ) async -> CleanCaptureResult {
        guard isCurrent(
            expectedChangeCount: expectedChangeCount,
            generation: generation
        ) else {
            return .result(.stale)
        }
        let captureResult = await PasteboardSnapshot.capture(
            from: pasteboard,
            expectedChangeCount: expectedChangeCount,
            limits: Self.snapshotLimits,
            fileURLReader: fileURLReader,
            payloadReader: payloadReader
        )
        guard isCurrent(
            expectedChangeCount: expectedChangeCount,
            generation: generation
        ) else {
            return .result(.stale)
        }
        switch captureResult {
        case let .captured(snapshot):
            return .captured(snapshot)
        case .stale:
            return .result(.stale)
        case .failed:
            return .result(.failed)
        }
    }

    private func replaceSnapshot(
        snapshot: PasteboardSnapshot,
        items: [NSPasteboardItem],
        expectedChangeCount: Int
    ) async -> PasteboardSnapshot.ReplacementResult {
        await snapshot.replace(
            pasteboard: pasteboard,
            expectedChangeCount: expectedChangeCount,
            with: items,
            maximumBytes: Self.snapshotLimits.maximumBytes,
            maximumTypesPerItem: Self.snapshotLimits.maximumTypesPerItem,
            fileURLReader: fileURLReader,
            payloadReader: payloadReader
        )
    }

    private func result(
        for replacementResult: PasteboardSnapshot.ReplacementResult,
        generation: UInt64
    ) -> ClipboardClearURLsResult {
        guard isCurrentGeneration(generation) else { return .stale }
        switch replacementResult {
        case let .installed(changeCount):
            guard pasteboard.changeCount == changeCount else { return .stale }
            return .cleaned(changeCount: changeCount)
        case .stale:
            return .stale
        case let .failed(restoredChangeCount):
            return .replacementFailed(restoredChangeCount: restoredChangeCount)
        case .restoreFailed:
            return .restoreFailed
        }
    }
}

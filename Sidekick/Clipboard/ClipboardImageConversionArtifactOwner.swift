import Foundation

@MainActor
final class ClipboardImageConversionArtifactOwner {
    struct Lease: Equatable, Sendable {
        let urls: [URL]
        let changeCount: Int
        let token: UInt64
        let expiresAt: Date?
        var url: URL { urls[0] }
    }

    typealias ExpirationHandler = @MainActor (Lease) async -> Void
    typealias CleanupCompletion = @MainActor (URL) -> Void


    let outputDirectory: URL
    var onExpired: ExpirationHandler
    private let ownedOutputDirectories: [URL]

    private var expirationInterval: TimeInterval?
    private let onMessage: (String) -> Void
    private let onCleanupComplete: CleanupCompletion
    private let removeItem: (URL) throws -> Void
    private let fileURLReader: any PasteboardFileURLReading
    private let ownershipTransaction: (any PasteboardOwnershipTransaction)?
    private let currentGeneration: @MainActor () -> Int?
    private var expirationTimer: Timer?
    private let pollHub: PasteboardPollHub
    private var pollRegistration: UUID?
    private var pasteboardMutationDepth = 0
    private(set) var currentLease: Lease?
    private var pendingDeletionURLs: Set<URL> = []
    private var deletionTaskURLs: Set<URL> = []
    private var startupCleanupTask: Task<Void, Never>?
    private var cleanupTimer: Timer?
    private var cleanupRetryCount = 0
    private(set) var isTerminated = false

    init(
        expirationInterval: TimeInterval?,
        outputDirectory: URL,
        legacyOutputDirectories: [URL] = [],
        pasteboard: (any PasteboardAccess)? = nil,
        fileURLReader: any PasteboardFileURLReading = SystemPasteboardFileURLReader(),
        onExpired: @escaping ExpirationHandler = { _ in },
        onMessage: @escaping (String) -> Void = { _ in },
        removeItem: @escaping (URL) throws -> Void = {
            try FileManager.default.removeItem(at: $0)
        },
        onCleanupComplete: @escaping CleanupCompletion = { _ in },
        currentGeneration: @escaping @MainActor () -> Int? = { nil },
        pollHub: PasteboardPollHub = PasteboardPollHub()
    ) {
        self.expirationInterval = Self.validExpirationInterval(expirationInterval)
        self.outputDirectory = outputDirectory
        ownedOutputDirectories = [outputDirectory] + legacyOutputDirectories.filter {
            $0.standardizedFileURL != outputDirectory.standardizedFileURL
        }
        self.fileURLReader = fileURLReader
        ownershipTransaction = pasteboard as? any PasteboardOwnershipTransaction
        self.onExpired = onExpired
        self.onMessage = onMessage
        self.removeItem = removeItem
        self.onCleanupComplete = onCleanupComplete
        self.currentGeneration = currentGeneration
        self.pollHub = pollHub
        resetOutputDirectory()
    }

    private func resetOutputDirectory() {
        try? FileManager.default.createDirectory(
            at: outputDirectory,
            withIntermediateDirectories: true
        )
        let candidates = ownedOutputDirectories.flatMap { directory -> [URL] in
            guard let urls = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey]
            ) else {
                return []
            }
            return urls.filter {
                ClipboardImageConversionFileService.isOwnedOutputURL($0, in: directory)
                    && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true
            }
        }
        startupCleanupTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for url in candidates {
                guard !Task.isCancelled, !self.isTerminated else { return }
                let generation = self.currentGeneration()
                let result = await self.deleteFileIfUnreferenced(
                    url,
                    expectedChangeCount: generation,
                    isStillOwned: { [weak self] in
                        guard let self else { return false }
                        return !self.isTerminated && !self.currentLeaseReferences(url)
                    }
                )
                guard !Task.isCancelled, !self.isTerminated else { return }
                switch result {
                case .deleted:
                    self.markDeletionComplete(url)
                case .retained, .stale, .unavailable:
                    self.retainForCleanup(url)
                }
            }
            self.startupCleanupTask = nil
        }
    }

    func waitForStartupCleanup() async {
        await startupCleanupTask?.value
    }

    func updateExpirationInterval(_ interval: TimeInterval?) {
        let normalizedInterval = Self.validExpirationInterval(interval)
        guard normalizedInterval != expirationInterval else { return }
        expirationInterval = normalizedInterval
        expirationTimer?.invalidate()
        expirationTimer = nil
        guard let lease = currentLease else { return }

        let updatedLease = Lease(
            urls: lease.urls,
            changeCount: lease.changeCount,
            token: lease.token,
            expiresAt: normalizedInterval.map { Date().addingTimeInterval($0) }
        )
        currentLease = updatedLease
        scheduleExpiration(for: updatedLease)
    }

    @discardableResult
    func claim(urls: [URL], changeCount: Int, token: UInt64) -> Lease {
        precondition(!urls.isEmpty)
        expirationTimer?.invalidate()
        expirationTimer = nil
        let previousLease = currentLease
        let lease = Lease(
            urls: urls.map(\.standardizedFileURL),
            changeCount: changeCount,
            token: token,
            expiresAt: expirationInterval.map { Date().addingTimeInterval($0) }
        )
        currentLease = lease
        scheduleExpiration(for: lease)
        if let previousLease {
            discard(previousLease)
        }
        return lease
    }
    @discardableResult
    func claim(url: URL, changeCount: Int, token: UInt64) -> Lease {
        claim(urls: [url], changeCount: changeCount, token: token)
    }

    private func hasSameLeaseIdentity(_ candidate: Lease?, as lease: Lease) -> Bool {
        guard let candidate else { return false }
        return candidate.token == lease.token && candidate.urls == lease.urls
    }


    /// A failed replacement result confirms rollback contents at this generation.
    /// Rechecking the generation synchronously keeps rollback recovery safe after cancellation.
    func restoreAfterRollback(_ lease: Lease?, changeCount: Int) {
        guard let lease else { return }
        guard !isTerminated,
              hasSameLeaseIdentity(currentLease, as: lease),
              currentGeneration().map({ $0 == changeCount }) ?? true else {
            discardIfSameIdentity(lease)
            return
        }
        restoreLease(lease, changeCount: changeCount)
    }

    private func restoreLease(_ lease: Lease, changeCount: Int) {
        guard let activeLease = currentLease,
              hasSameLeaseIdentity(activeLease, as: lease) else {
            return
        }
        expirationTimer?.invalidate()
        expirationTimer = nil
        let restoredLease = Lease(
            urls: lease.urls,
            changeCount: changeCount,
            token: lease.token,
            expiresAt: activeLease.expiresAt
        )
        currentLease = restoredLease
        scheduleExpiration(for: restoredLease)
    }

    func discard(_ lease: Lease?) {
        guard let lease else { return }
        if currentLease == lease {
            clearCurrentLease()
        }
        for url in lease.urls { removeGeneratedFile(at: url) }
    }

    func discardIfSameIdentity(_ lease: Lease?) {
        guard let lease else { return }
        if hasSameLeaseIdentity(currentLease, as: lease) {
            clearCurrentLease()
        }
        for url in lease.urls { removeGeneratedFile(at: url) }
    }

    private func clearCurrentLease() {
        expirationTimer?.invalidate()
        expirationTimer = nil
        stopLeaseGenerationCheck()
        currentLease = nil
    }

    func beginPasteboardMutation() {
        pasteboardMutationDepth += 1
    }

    func endPasteboardMutation() {
        guard pasteboardMutationDepth > 0 else {
            assertionFailure("Unbalanced clipboard mutation monitoring")
            return
        }
        pasteboardMutationDepth -= 1
    }

    func discardLeaseIfGenerationChanged() {
        guard !isTerminated, pasteboardMutationDepth == 0 else { return }
        guard let lease = currentLease else {
            stopLeaseGenerationCheck()
            return
        }
        guard let generation = currentGeneration(),
              generation != lease.changeCount else {
            return
        }
        discard(lease)
    }

    private func currentLeaseReferences(_ url: URL) -> Bool {
        currentLease?.urls.contains {
            $0.standardizedFileURL == url.standardizedFileURL
        } ?? false
    }
    func removeGeneratedFile(at url: URL) {
        guard ownedOutputDirectories.contains(where: {
            ClipboardImageConversionFileService.isOwnedOutputURL(url, in: $0)
        }) else {
            return
        }
        guard !currentLeaseReferences(url) else {
            pendingDeletionURLs.remove(url)
            return
        }
        guard deletionTaskURLs.insert(url).inserted else { return }
        let generation = currentGeneration()
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.deletionTaskURLs.remove(url)
                self.onCleanupComplete(url)
            }
            let result = await self.deleteFileIfUnreferenced(
                url,
                expectedChangeCount: generation,
                isStillOwned: { [weak self] in
                    guard let self else { return false }
                    return !self.currentLeaseReferences(url)
                }
            )
            guard !self.currentLeaseReferences(url) else {
                self.pendingDeletionURLs.remove(url)
                return
            }
            guard !Task.isCancelled else {
                self.retainForCleanup(url)
                return
            }
            switch result {
            case .deleted:
                self.markDeletionComplete(url)
            case .retained, .stale, .unavailable:
                self.retainForCleanup(url)
            }
        }
    }

    func terminate(preservingCurrentLease: Bool = false) {
        isTerminated = true
        startupCleanupTask?.cancel()
        startupCleanupTask = nil
        expirationTimer?.invalidate()
        expirationTimer = nil
        stopLeaseGenerationCheck()
        cleanupTimer?.invalidate()
        cleanupTimer = nil
        if !preservingCurrentLease, let lease = currentLease {
            currentLease = nil
            for url in lease.urls { removeGeneratedFile(at: url) }
        }
        if !preservingCurrentLease {
            retryPendingDeletions()
        }
    }

    private func scheduleExpiration(for lease: Lease) {
        scheduleLeaseGenerationCheck()
        guard !isTerminated, let expiresAt = lease.expiresAt else { return }
        let timer = Timer(
            timeInterval: max(0, expiresAt.timeIntervalSinceNow),
            repeats: false
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.expire(lease)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        expirationTimer = timer
    }

    private func scheduleLeaseGenerationCheck() {
        guard !isTerminated,
              pollRegistration == nil,
              currentGeneration() != nil else {
            return
        }
        // The shared pasteboard poll hub's tick already covers every
        // clipboard consumer at the same cadence, so a dedicated timer
        // here would only duplicate wakeups.
        pollRegistration = pollHub.register(owner: self) { [weak self] in
            self?.discardLeaseIfGenerationChanged()
        }
    }

    private func stopLeaseGenerationCheck() {
        if let pollRegistration {
            pollHub.unregister(pollRegistration)
            self.pollRegistration = nil
        }
    }

    private func expire(_ lease: Lease) {
        guard currentLease == lease else { return }
        expirationTimer = nil
        Task { @MainActor [weak self] in
            guard let self, self.currentLease == lease else { return }
            await self.onExpired(lease)
            guard self.currentLease == lease, !Task.isCancelled else { return }
            self.currentLease = nil
            self.stopLeaseGenerationCheck()
            for url in lease.urls { self.removeGeneratedFile(at: url) }
        }
    }

    private func deleteFileIfUnreferenced(
        _ url: URL,
        expectedChangeCount: Int?,
        isStillOwned: @escaping @MainActor () -> Bool
    ) async -> PasteboardConditionalArtifactDeletionResult {
        guard let ownershipTransaction,
              let expectedChangeCount else {
            return .unavailable
        }
        let configuration = PasteboardSnapshot.FileURLConfiguration(
            maximumItems: PasteboardSnapshotPolicy.maximumItems,
            maximumTypesPerItem: PasteboardSnapshotPolicy.maximumTypesPerItem,
            maximumReadDuration: PasteboardSnapshot.maximumFileURLReadDuration,
            fileURLReader: fileURLReader
        )
        return await ownershipTransaction.deleteFileIfUnreferenced(
            url,
            expectedChangeCount: expectedChangeCount,
            configuration: configuration,
            isStillOwned: isStillOwned,
            removeItem: { [removeItem] url in
                try removeItem(url)
            }
        )
    }

    private func markDeletionComplete(_ url: URL) {
        pendingDeletionURLs.remove(url)
        guard pendingDeletionURLs.isEmpty else { return }
        cleanupTimer?.invalidate()
        cleanupTimer = nil
        cleanupRetryCount = 0
    }

    private func retainForCleanup(_ url: URL) {
        pendingDeletionURLs.insert(url)
        scheduleCleanupRetry()
    }

    private func scheduleCleanupRetry() {
        guard !isTerminated, cleanupTimer == nil, cleanupRetryCount < 5 else {
            if cleanupRetryCount >= 5 {
                onMessage("Couldn’t remove temporary converted image")
            }
            return
        }
        cleanupRetryCount += 1
        let timer = Timer(timeInterval: 1, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.cleanupTimer = nil
                self.retryPendingDeletions()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        cleanupTimer = timer
    }

    private static func validExpirationInterval(_ interval: TimeInterval?) -> TimeInterval? {
        guard let interval, interval.isFinite, interval > 0 else { return nil }
        return interval
    }

    private func retryPendingDeletions() {
        let urls = pendingDeletionURLs
        for url in urls {
            removeGeneratedFile(at: url)
        }
        if !pendingDeletionURLs.isEmpty {
            scheduleCleanupRetry()
        }
    }
}

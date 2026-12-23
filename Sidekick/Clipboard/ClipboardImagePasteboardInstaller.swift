import AppKit
private struct ConvertedImageSource {
    let outputURLs: [URL]
    let sourceChangeCount: Int
    let skippedImageCount: Int
}

@MainActor
final class ClipboardImagePasteboardInstaller {
    enum Result {
        case installed([URL])
        case failed
        case stale
    }
    struct InstallationRequest {
        let urls: [URL]
        let skippedImageCount: Int
        let snapshot: PasteboardSnapshot
        let token: UInt64
        let sourceChangeCount: Int
        let completion: (Result) -> Void
    }

    private let pasteboard: any PasteboardAccess
    private let artifactOwner: ClipboardImageConversionArtifactOwner
    private let onConverted: ([URL], Int, Int, Int) -> Void
    private let onMessage: (String) -> Void
    private let fileURLReader: any PasteboardFileURLReading
    private let payloadReader: any PasteboardPayloadReading
    private var token: UInt64 = 0
    private var installTask: Task<Void, Never>?
    private var terminationCleanupTask: Task<Void, Never>?
    private var terminated = false

    var isTerminated: Bool { terminated }
    var outputDirectory: URL { artifactOwner.outputDirectory }

    init(
        pasteboard: any PasteboardAccess,
        expirationInterval: TimeInterval?,
        outputDirectory: URL,
        fileURLReader: any PasteboardFileURLReading,
        payloadReader: any PasteboardPayloadReading,
        onConverted: @escaping ([URL], Int, Int, Int) -> Void,
        onArtifactCleanupComplete: @escaping ClipboardImageConversionArtifactOwner.CleanupCompletion,
        onMessage: @escaping (String) -> Void,
        pollHub: PasteboardPollHub = PasteboardPollHub()
    ) {
        self.pasteboard = pasteboard
        self.fileURLReader = fileURLReader
        self.payloadReader = payloadReader
        self.onConverted = onConverted
        self.onMessage = onMessage
        artifactOwner = ClipboardImageConversionArtifactOwner(
            expirationInterval: expirationInterval,
            outputDirectory: outputDirectory,
            legacyOutputDirectories: ClipboardImageConversionPolicy.legacyOutputDirectories,
            pasteboard: pasteboard,
            fileURLReader: fileURLReader,
            onMessage: onMessage,
            onCleanupComplete: onArtifactCleanupComplete,
            currentGeneration: { pasteboard.changeCount },
            pollHub: pollHub
    )
        artifactOwner.onExpired = { [weak self] lease in
            await self?.expire(lease)
        }
    }

    func updateExpirationInterval(_ interval: TimeInterval?) {
        artifactOwner.updateExpirationInterval(interval)
    }

    func beginRequest() -> UInt64 {
        token &+= 1
        installTask?.cancel()
        return token
    }

    func cancelPendingConversion() {
        token &+= 1
        installTask?.cancel()
    }

    func terminate() {
        guard !terminated else { return }
        terminated = true
        token &+= 1
        installTask?.cancel()
        installTask = nil
        let lease = artifactOwner.currentLease
        guard let lease else {
            artifactOwner.terminate()
            return
        }
        artifactOwner.terminate(preservingCurrentLease: true)
        terminationCleanupTask = Task { @MainActor [self, lease] in
            _ = await removeOwnedPasteboardContent(for: lease)
            artifactOwner.discardIfSameIdentity(lease)
            terminationCleanupTask = nil
        }
    }

    func waitForTerminationCleanup() async {
        await terminationCleanupTask?.value
    }

    func isRequestCurrent(token: UInt64) -> Bool {
        !terminated && self.token == token
    }

    func removeGeneratedFile(at url: URL) {
        artifactOwner.removeGeneratedFile(at: url)
    }

    func enqueueInstallation(_ request: InstallationRequest) {
        let artifactOwner = self.artifactOwner
        installTask = Task { @MainActor [weak self, artifactOwner] in
            guard let self else {
                for url in request.urls { artifactOwner.removeGeneratedFile(at: url) }
                return
            }
            await self.install(request)
        }
    }
    func isCurrent(token: UInt64, sourceChangeCount: Int) -> Bool {
        !Task.isCancelled
            && self.token == token
            && pasteboard.changeCount == sourceChangeCount
    }

    func discardLeaseIfGenerationChanged() {
        artifactOwner.discardLeaseIfGenerationChanged()
    }
}

private extension ClipboardImagePasteboardInstaller {
    func install(_ request: InstallationRequest) async {
        guard isCurrent(token: request.token, sourceChangeCount: request.sourceChangeCount) else {
            completeStale(urls: request.urls, completion: request.completion)
            return
        }
        guard let items = await makePasteboardItems(
            urls: request.urls,
            token: request.token,
            sourceChangeCount: request.sourceChangeCount,
            completion: request.completion
        ) else { return }

        artifactOwner.beginPasteboardMutation()
        defer { artifactOwner.endPasteboardMutation() }
        let replacement = await replaceSnapshot(
            snapshot: request.snapshot,
            items: items,
            token: request.token,
            sourceChangeCount: request.sourceChangeCount,
            urls: request.urls
        )
        guard !Task.isCancelled, self.token == request.token else {
            recoverCancelledReplacement(
                replacement.result,
                previousLease: replacement.previousLease,
                urls: request.urls,
                token: request.token
            )
            request.completion(.stale)
            return
        }
        finishReplacement(
            replacement.result,
            previousLease: replacement.previousLease,
            source: ConvertedImageSource(
                outputURLs: request.urls,
                sourceChangeCount: request.sourceChangeCount,
                skippedImageCount: request.skippedImageCount
            ),
            token: request.token,
            completion: request.completion
        )
    }

    private func recoverCancelledReplacement(
        _ result: PasteboardSnapshot.ReplacementResult,
        previousLease: ClipboardImageConversionArtifactOwner.Lease?,
        urls: [URL],
        token: UInt64
    ) {
        switch result {
        case let .installed(changeCount):
            guard !artifactOwner.isTerminated,
                  pasteboard.changeCount == changeCount else {
                for url in urls { artifactOwner.removeGeneratedFile(at: url) }
                artifactOwner.discardIfSameIdentity(previousLease)
                return
            }
            artifactOwner.claim(urls: urls, changeCount: changeCount, token: token)
        case let .failed(restoredChangeCount):
            for url in urls { artifactOwner.removeGeneratedFile(at: url) }
            artifactOwner.restoreAfterRollback(previousLease, changeCount: restoredChangeCount)
        case .restoreFailed, .stale:
            for url in urls { artifactOwner.removeGeneratedFile(at: url) }
            artifactOwner.discardIfSameIdentity(previousLease)
        }
    }


    private func removeOwnedPasteboardContent(
        for lease: ClipboardImageConversionArtifactOwner.Lease,
        requireCurrentLease: Bool = true
    ) async -> Bool {
        guard let transaction = pasteboard as? any PasteboardOwnershipTransaction,
              !Task.isCancelled,
              !requireCurrentLease || artifactOwner.currentLease == lease,
              pasteboard.changeCount == lease.changeCount else {
            return false
        }

        let configuration = PasteboardSnapshot.FileURLConfiguration(
            maximumItems: PasteboardSnapshotPolicy.maximumItems,
            maximumTypesPerItem: PasteboardSnapshotPolicy.maximumTypesPerItem,
            maximumReadDuration: PasteboardSnapshot.maximumFileURLReadDuration,
            fileURLReader: fileURLReader
        )
        let result = await transaction.clearContentsIfCurrent(
            expectedChangeCount: lease.changeCount,
            matchingFileURLs: lease.urls,
            configuration: configuration,
            isStillOwned: { [weak self] in
                guard let self else { return false }
                return !Task.isCancelled
                    && (!requireCurrentLease || self.artifactOwner.currentLease == lease)
            }
        )
        guard !Task.isCancelled else { return false }
        guard case let .cleared(changeCount) = result else { return false }
        return pasteboard.changeCount == changeCount
    }

    private func expire(_ lease: ClipboardImageConversionArtifactOwner.Lease) async {
        guard artifactOwner.currentLease == lease else { return }
        // A settings update may replace this lease while ownership validation suspends.
        guard await removeOwnedPasteboardContent(for: lease) else {
            artifactOwner.discard(lease)
            return
        }
        artifactOwner.discard(lease)
    }
    func makePasteboardItems(
        urls: [URL],
        token: UInt64,
        sourceChangeCount: Int,
        completion: @escaping (Result) -> Void
    ) async -> [NSPasteboardItem]? {
        func fail(_ message: String) {
            for url in urls { artifactOwner.removeGeneratedFile(at: url) }
            onMessage(message)
            completion(.failed)
        }

        guard !urls.isEmpty else {
            fail("Couldn’t read converted clipboard image")
            return nil
        }

        var items: [NSPasteboardItem] = []
        var totalBytes = 0
        for url in urls {
            guard let format = ClipboardImageFormat(fileExtension: url.pathExtension) else {
                fail("Couldn’t identify converted clipboard image format")
                return nil
            }

            let outputData = await Self.readOutputData(from: url)
            guard isCurrent(token: token, sourceChangeCount: sourceChangeCount) else {
                completeStale(urls: urls, completion: completion)
                return nil
            }
            guard let outputData else {
                fail("Couldn’t read converted clipboard image")
                return nil
            }
            guard outputData.count <= PasteboardSnapshotPolicy.maximumBytes - totalBytes else {
                fail("Converted clipboard images are too large")
                return nil
            }
            totalBytes += outputData.count

            let item = NSPasteboardItem()
            guard item.setData(
                outputData,
                forType: NSPasteboard.PasteboardType(format.typeIdentifier)
            ) else {
                fail("Couldn’t set converted image representation")
                return nil
            }
            guard item.setString(url.absoluteString, forType: .fileURL) else {
                fail("Couldn’t set converted file reference")
                return nil
            }
            items.append(item)
        }
        return items
    }

    func replaceSnapshot(
        snapshot: PasteboardSnapshot,
        items: [NSPasteboardItem],
        token: UInt64,
        sourceChangeCount: Int,
        urls: [URL]
    ) async -> (
        result: PasteboardSnapshot.ReplacementResult,
        previousLease: ClipboardImageConversionArtifactOwner.Lease?
    ) {
        if let lease = artifactOwner.currentLease,
           lease.changeCount != sourceChangeCount {
            artifactOwner.discard(lease)
        }
        let previousLease = artifactOwner.currentLease
        let result = await snapshot.replace(
            pasteboard: pasteboard,
            expectedChangeCount: sourceChangeCount,
            with: items,
            maximumBytes: PasteboardSnapshotPolicy.maximumBytes,
            maximumTypesPerItem: PasteboardSnapshotPolicy.maximumTypesPerItem,
            fileURLReader: fileURLReader,
            payloadReader: payloadReader,
            verify: { [weak self] in
                guard let self,
                      !Task.isCancelled,
                      self.token == token else {
                    return false
                }
                let ownershipChangeCount = self.pasteboard.changeCount
                let installedURLs = await PasteboardSnapshot.exactFileURLs(
                    from: self.pasteboard,
                    maximumItems: PasteboardSnapshotPolicy.maximumItems,
                    maximumTypesPerItem: PasteboardSnapshotPolicy.maximumTypesPerItem,
                    expectedChangeCount: ownershipChangeCount,
                    fileURLReader: self.fileURLReader
                )
                return !Task.isCancelled
                    && self.token == token
                    && self.pasteboard.changeCount == ownershipChangeCount
                    && installedURLs == urls.map(\.standardizedFileURL)
            }
        )
        return (result, previousLease)
    }

    func completeStale(
        urls: [URL],
        completion: @escaping (Result) -> Void
    ) {
        for url in urls { artifactOwner.removeGeneratedFile(at: url) }
        discardLeaseIfGenerationChanged()
        completion(.stale)
    }

    private func replacementIsCurrent(
        _ result: PasteboardSnapshot.ReplacementResult,
        token: UInt64
    ) -> Bool {
        guard !Task.isCancelled, self.token == token else { return false }
        switch result {
        case let .installed(changeCount):
            return pasteboard.changeCount == changeCount
        case let .failed(restoredChangeCount):
            return pasteboard.changeCount == restoredChangeCount
        case .restoreFailed, .stale:
            return true
        }
    }

    func finishReplacement(
        _ result: PasteboardSnapshot.ReplacementResult,
        previousLease: ClipboardImageConversionArtifactOwner.Lease?,
        source: ConvertedImageSource,
        token: UInt64,
        completion: @escaping (Result) -> Void
    ) {
        let urls = source.outputURLs
        guard replacementIsCurrent(result, token: token) else {
            for url in urls { artifactOwner.removeGeneratedFile(at: url) }
            if case .failed = result {
                artifactOwner.discardIfSameIdentity(previousLease)
            } else {
                discardLeaseIfGenerationChanged()
            }
            completion(.stale)
            return
        }

        switch result {
        case let .installed(changeCount):
            artifactOwner.claim(urls: urls, changeCount: changeCount, token: token)
            onConverted(
                urls,
                changeCount,
                source.sourceChangeCount,
                source.skippedImageCount
            )
            completion(.installed(urls))
        case let .failed(restoredChangeCount):
            finishFailedReplacement(
                urls: urls,
                token: token,
                restoredChangeCount: restoredChangeCount,
                previousLease: previousLease,
                completion: completion
            )
        case .restoreFailed:
            for url in urls { artifactOwner.removeGeneratedFile(at: url) }
            artifactOwner.discardIfSameIdentity(previousLease)
            onMessage("Couldn’t restore clipboard")
            completion(.failed)
        case .stale:
            for url in urls { artifactOwner.removeGeneratedFile(at: url) }
            artifactOwner.discardIfSameIdentity(previousLease)
            completion(.stale)
        }
    }

    private func finishFailedReplacement(
        urls: [URL],
        token: UInt64,
        restoredChangeCount: Int,
        previousLease: ClipboardImageConversionArtifactOwner.Lease?,
        completion: @escaping (Result) -> Void
    ) {
        for url in urls { artifactOwner.removeGeneratedFile(at: url) }
        artifactOwner.restoreAfterRollback(previousLease, changeCount: restoredChangeCount)
        guard !Task.isCancelled,
              self.token == token,
              pasteboard.changeCount == restoredChangeCount else {
            completion(.stale)
            return
        }
        onMessage("Couldn’t copy converted clipboard images")
        completion(.failed)
    }
    nonisolated static func readOutputData(from url: URL) async -> Data? {
        let maximumBytes = ClipboardImageConversionPolicy.maximumOutputBytes
        guard let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              fileSize <= maximumBytes,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count <= maximumBytes else {
            return nil
        }
        return data
    }
}

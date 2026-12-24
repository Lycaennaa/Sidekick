import AppKit
import CryptoKit
import XCTest

private actor ClipboardHistoryEnrichmentCounter {
    private var calls = 0

    func increment() {
        calls += 1
    }

    func value() -> Int {
        calls
    }
}

private enum LegacySeedingError: Error {
    case sealingFailed
}

@MainActor
final class ClipboardHistoryTests: XCTestCase {
    func testCaptureReadsStringRepresentationFromRealNamedPasteboard() async throws {
        let pasteboard = NSPasteboard(
            name: .init("ClipboardHistoryTests.\(UUID().uuidString)")
        )
        pasteboard.clearContents()
        let expectedText = "clipboard history from a real pasteboard"
        XCTAssertTrue(pasteboard.setString(expectedText, forType: .string))

        guard let snapshot = await ClipboardHistoryPasteboardCapture.capture(from: pasteboard) else {
            XCTFail("Capture returned no snapshot")
            return
        }
        XCTAssertEqual(snapshot.payload.items.count, 1)
        let representation = try XCTUnwrap(snapshot.payload.items.first?.representations.first)
        XCTAssertEqual(representation.typeIdentifier, NSPasteboard.PasteboardType.string.rawValue)
        XCTAssertEqual(String(data: representation.data, encoding: .utf8), expectedText)
    }

    func testEncryptedRecordsRoundTripAndClearKeepsPins() async throws {
        let (store, directory, _, _) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        let secret = "clipboard-history-secret-\(UUID().uuidString)"
        let firstSnapshot = snapshot(text: secret)
        let firstEnrichment = enrichment(text: secret)
        let authorization = ClipboardHistoryCaptureAuthorization()
        let generation = authorization.enable()
        let firstRecordResult = try await store.record(
            firstSnapshot,
            enrichment: { firstEnrichment },
            authorization: authorization,
            generation: generation
        )
        let firstEntry = try XCTUnwrap(firstRecordResult)
        let encryptedIndex = try Data(contentsOf: directory.appendingPathComponent("index.enc"))
        let recordURL = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil
            ).first { $0.lastPathComponent.hasSuffix(".record.enc") }
        )
        let encryptedRecord = try Data(contentsOf: recordURL)
        let secretData = Data(secret.utf8)
        XCTAssertNil(encryptedIndex.range(of: secretData))
        XCTAssertNil(encryptedRecord.range(of: secretData))
        let restoredPayload = try await store.payload(for: firstEntry.id)
        XCTAssertEqual(restoredPayload, firstSnapshot.payload)

        try await store.setPinned(true, id: firstEntry.id)
        let secondSnapshot = snapshot(text: "unpinned item")
        let secondEnrichment = enrichment(text: "unpinned item")
        _ = try await store.record(
            secondSnapshot,
            enrichment: { secondEnrichment },
            authorization: authorization,
            generation: generation
        )
        try await store.clearUnpinned()

        let retainedEntries = try await store.entries()
        XCTAssertEqual(retainedEntries.map(\.id), [firstEntry.id])
        XCTAssertTrue(retainedEntries.first?.isPinned == true)
    }

    func testExactDuplicateMovesToTopWithoutRunningEnrichmentAgain() async throws {
        let (store, directory, _, _) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        let authorization = ClipboardHistoryCaptureAuthorization()
        let generation = authorization.enable()
        let firstSnapshot = snapshot(text: "first item", capturedAt: Date(timeIntervalSince1970: 1))
        let firstEnrichment = enrichment(text: "first item")
        let firstResult = try await store.record(
            firstSnapshot,
            enrichment: { firstEnrichment },
            authorization: authorization,
            generation: generation
        )
        let firstEntry = try XCTUnwrap(firstResult)

        let secondSnapshot = snapshot(text: "second item", capturedAt: Date(timeIntervalSince1970: 2))
        let secondEnrichment = enrichment(text: "second item")
        let secondResult = try await store.record(
            secondSnapshot,
            enrichment: { secondEnrichment },
            authorization: authorization,
            generation: generation
        )
        let secondEntry = try XCTUnwrap(secondResult)

        let enrichmentCounter = ClipboardHistoryEnrichmentCounter()
        let duplicateSnapshot = snapshot(text: "first item", capturedAt: Date(timeIntervalSince1970: 3))
        let duplicateEnrichment = enrichment(text: "first item")
        let duplicateResult = try await store.record(
            duplicateSnapshot,
            enrichment: {
                await enrichmentCounter.increment()
                return duplicateEnrichment
            },
            authorization: authorization,
            generation: generation
        )
        let updatedEntry = try XCTUnwrap(duplicateResult)

        let entries = try await store.entries()
        let enrichmentCalls = await enrichmentCounter.value()
        let recordCount = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasSuffix(".record.enc") }.count
        XCTAssertEqual(updatedEntry.id, firstEntry.id)
        XCTAssertEqual(updatedEntry.capturedAt, duplicateSnapshot.capturedAt)
        XCTAssertEqual(entries.map(\.id), [firstEntry.id, secondEntry.id])
        XCTAssertEqual(enrichmentCalls, 0)
        XCTAssertEqual(recordCount, 2)
    }

    // The same text copied from a different app carries different
    // representations (extra HTML, trailing newline); it must still
    // dedup against the existing entry instead of adding a second one.
    func testCrossAppTextDuplicateWithExtraRepresentationsDedups() async throws {
        let (store, directory, _, _) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        let authorization = ClipboardHistoryCaptureAuthorization()
        let generation = authorization.enable()
        let helloEnrichment = enrichment(text: "hello")
        let firstResult = try await store.record(
            snapshot(text: "hello", capturedAt: Date(timeIntervalSince1970: 1)),
            enrichment: { helloEnrichment },
            authorization: authorization,
            generation: generation
        )
        let first = try XCTUnwrap(firstResult)
        let enrichmentCounter = ClipboardHistoryEnrichmentCounter()
        let duplicateResult = try await store.record(
            richTextSnapshot(text: "hello\n", capturedAt: Date(timeIntervalSince1970: 2)),
            enrichment: {
                await enrichmentCounter.increment()
                return helloEnrichment
            },
            authorization: authorization,
            generation: generation
        )
        let duplicate = try XCTUnwrap(duplicateResult)
        let enrichmentCalls = await enrichmentCounter.value()
        XCTAssertEqual(enrichmentCalls, 0)
        let entries = try await store.entries()
        let recordCount = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasSuffix(".record.enc") }.count
        XCTAssertEqual(duplicate.id, first.id)
        XCTAssertEqual(duplicate.capturedAt, Date(timeIntervalSince1970: 2))
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(recordCount, 1)
    }

    // Entries written before canonical fingerprints existed keep the
    // exact-byte fingerprint. A re-copy of the same text with different
    // representations must still dedup against them and upgrade the
    // stored fingerprint, so the next capture hits the fast path.
    func testLegacyEntryDedupsByCanonicalTextAndUpgradesFingerprint() async throws {
        let (store, directory, keychain, account) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        let authorization = ClipboardHistoryCaptureAuthorization()
        let generation = authorization.enable()
        let legacySnapshot = snapshot(text: "legacy item", capturedAt: Date(timeIntervalSince1970: 1))
        let legacyEntry = try await seedLegacyEntry(
            snapshot: legacySnapshot,
            directory: directory,
            keychain: keychain,
            account: account
        )
        _ = try XCTUnwrap(legacyEntry)

        let legacyEnrichment = enrichment(text: "legacy item")
        let duplicateResult = try await store.record(
            richTextSnapshot(text: "legacy item", capturedAt: Date(timeIntervalSince1970: 2)),
            enrichment: { legacyEnrichment },
            authorization: authorization,
            generation: generation
        )
        let duplicate = try XCTUnwrap(duplicateResult)
        XCTAssertEqual(duplicate.id, legacyEntry.id)
        XCTAssertEqual(duplicate.capturedAt, Date(timeIntervalSince1970: 2))
        let entries = try await store.entries()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.id, legacyEntry.id)
        let recordCount = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasSuffix(".record.enc") }.count
        XCTAssertEqual(recordCount, 1)

        // A second capture must hit the upgraded canonical fingerprint.
        let againResult = try await store.record(
            snapshot(text: "legacy item", capturedAt: Date(timeIntervalSince1970: 3)),
            enrichment: { legacyEnrichment },
            authorization: authorization,
            generation: generation
        )
        let again = try XCTUnwrap(againResult)
        XCTAssertEqual(again.id, legacyEntry.id)
        let finalEntries = try await store.entries()
        XCTAssertEqual(finalEntries.count, 1)
    }

    // Write one entry exactly as the pre-canonical-fingerprint version
    // did: the entry's payloadFingerprint is the SHA-256 of the
    // PropertyList-encoded payload, and the record file is sealed with
    // the store's key. prepare() writes that key, then this helper reads
    // it back and rewrites the index and record with the legacy format.
    private func seedLegacyEntry(
        snapshot: ClipboardHistoryCaptureSnapshot,
        directory: URL,
        keychain: KeychainStore,
        account: String
    ) async throws -> ClipboardHistoryEntry {
        let keyData = try await keychain.read(account: account)
        let keyBase64 = try XCTUnwrap(keyData, "Encryption key must exist")
        let keyBytes = try XCTUnwrap(Data(base64Encoded: keyBase64), "Key must be 32 bytes")
        XCTAssertEqual(keyBytes.count, 32)
        let key = SymmetricKey(data: keyBytes)
        let id = UUID()
        let payloadData = try legacyEncoder.encode(snapshot.payload)
        let entry = ClipboardHistoryEntry(
            id: id,
            capturedAt: snapshot.capturedAt,
            sourceApplicationName: snapshot.sourceApplicationName,
            sourceBundleIdentifier: snapshot.sourceBundleIdentifier,
            typeIdentifiers: [NSPasteboard.PasteboardType.string.rawValue],
            searchableContent: "legacy item",
            previewText: "legacy item",
            recognizedImageText: "",
            imagePreviewData: nil,
            fileURLs: [],
            payloadFingerprint: Data(SHA256.hash(data: payloadData)),
            isPinned: false
        )
        let recordURL = directory.appendingPathComponent("\(id.uuidString).record.enc")
        try seal(payloadData, key: key, aad: Data(id.uuidString.utf8))
            .write(to: recordURL, options: .atomic)
        let indexData = try legacyEncoder.encode(
            ClipboardHistoryIndex(version: 1, entries: [entry])
        )
        try seal(indexData, key: key, aad: Data("sidekick.clipboard-history.index.v1".utf8))
            .write(to: directory.appendingPathComponent("index.enc"), options: .atomic)
        return entry
    }

    private var legacyEncoder: PropertyListEncoder {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return encoder
    }

    private func seal(_ data: Data, key: SymmetricKey, aad: Data) throws -> Data {
        guard let combined = try AES.GCM.seal(data, using: key, authenticating: aad).combined else {
            throw LegacySeedingError.sealingFailed
        }
        return combined
    }

    func testDifferentTextIsNotDeduped() async throws {
        let (store, directory, _, _) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        let authorization = ClipboardHistoryCaptureAuthorization()
        let generation = authorization.enable()
        let helloEnrichment = enrichment(text: "hello")
        let goodbyeEnrichment = enrichment(text: "goodbye")
        let firstResult = try await store.record(
            snapshot(text: "hello", capturedAt: Date(timeIntervalSince1970: 1)),
            enrichment: { helloEnrichment },
            authorization: authorization,
            generation: generation
        )
        let firstEntry = try XCTUnwrap(firstResult)
        let secondResult = try await store.record(
            richTextSnapshot(text: "goodbye", capturedAt: Date(timeIntervalSince1970: 2)),
            enrichment: { goodbyeEnrichment },
            authorization: authorization,
            generation: generation
        )
        let secondEntry = try XCTUnwrap(secondResult)
        XCTAssertNotEqual(secondEntry.id, firstEntry.id)
        let entries = try await store.entries()
        XCTAssertEqual(entries.count, 2)
    }

    func testRestoredBackupUsesKeychainKeyToReadEncryptedPayload() async throws {
        let (store, directory, keychain, account) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        let restoredDirectory = directory.deletingLastPathComponent().appendingPathComponent(
            "ClipboardHistory-Restored-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? FileManager.default.removeItem(at: restoredDirectory) }

        let authorization = ClipboardHistoryCaptureAuthorization()
        let generation = authorization.enable()
        let expectedSnapshot = snapshot(text: "restored from local backup")
        let expectedEnrichment = enrichment(text: "restored from local backup")
        let result = try await store.record(
            expectedSnapshot,
            enrichment: { expectedEnrichment },
            authorization: authorization,
            generation: generation
        )
        let entry = try XCTUnwrap(result)
        try FileManager.default.copyItem(at: directory, to: restoredDirectory)

        // Model Migration Assistant preserving the generic-password Keychain item with the restored encrypted files.
        let restoredStore = ClipboardHistoryStore(
            directoryURL: restoredDirectory,
            keychain: keychain,
            keychainAccount: account
        )
        try await restoredStore.prepare()
        let restoredEntries = try await restoredStore.entries()
        let restoredPayload = try await restoredStore.payload(for: entry.id)

        XCTAssertEqual(restoredEntries.map { $0.id }, [entry.id])
        XCTAssertEqual(restoredPayload, expectedSnapshot.payload)
    }
    func testRetentionEvictsOldestUnpinnedRecordAndPayloadFile() async throws {
        let (store, directory, _, _) = try await makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        let authorization = ClipboardHistoryCaptureAuthorization()
        let generation = authorization.enable()
        var oldestID: UUID?
        var newestID: UUID?
        for index in 0...1_000 {
            let text = "retained item \(index)"
            let capturedAt = Date(timeIntervalSince1970: TimeInterval(index))
            let itemSnapshot = snapshot(text: text, capturedAt: capturedAt)
            let itemEnrichment = enrichment(text: text)
            let result = try await store.record(
                itemSnapshot,
                enrichment: { itemEnrichment },
                authorization: authorization,
                generation: generation
            )
            let entry = try XCTUnwrap(result)
            if index == 0 { oldestID = entry.id }
            if index == 1_000 { newestID = entry.id }
        }

        let entries = try await store.entries()
        let recordCount = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasSuffix(".record.enc") }.count
        let evictedID = try XCTUnwrap(oldestID)
        let latestID = try XCTUnwrap(newestID)
        XCTAssertEqual(entries.count, 1_000)
        XCTAssertFalse(entries.contains { $0.id == evictedID })
        XCTAssertEqual(entries.first?.id, latestID)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("\(evictedID.uuidString).record.enc").path
        ))
        XCTAssertEqual(recordCount, 1_000)
    }

    private func makeStore() async throws -> (
        store: ClipboardHistoryStore,
        directory: URL,
        keychain: KeychainStore,
        account: String
    ) {
        // #filePath is SidekickTests/Clipboard/…: three deletions reach the repo
        // root, so artifacts stay out of the XcodeGen source tree (a stray
        // build/ under SidekickTests/ gets packaged as test resources and
        // collides on Resources/index.enc).
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let directory = root.appendingPathComponent(
            "build/TestArtifacts/ClipboardHistory-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let service = "com.lycaennaa.sidekick.clipboard-history-tests.\(UUID().uuidString)"
        let account = "encryption-key"
        let keychain = KeychainStore(service: service)
        addTeardownBlock {
            try await keychain.delete(account: account)
        }
        let store = ClipboardHistoryStore(
            directoryURL: directory,
            keychain: keychain,
            keychainAccount: account
        )
        try await store.prepare()
        return (store, directory, keychain, account)
    }

    private func snapshot(
        text: String,
        capturedAt: Date = Date()
    ) -> ClipboardHistoryCaptureSnapshot {
        let data = Data(text.utf8)
        return ClipboardHistoryCaptureSnapshot(
            payload: ClipboardHistoryPayload(items: [
                ClipboardHistoryPasteboardItem(representations: [
                    ClipboardHistoryRepresentation(
                        typeIdentifier: NSPasteboard.PasteboardType.string.rawValue,
                        data: data
                    )
                ])
            ]),
            capturedAt: capturedAt,
            sourceApplicationName: "Clipboard History Test",
            sourceBundleIdentifier: "com.example.clipboard-history-test"
        )
    }

    private func richTextSnapshot(
        text: String,
        capturedAt: Date = Date()
    ) -> ClipboardHistoryCaptureSnapshot {
        ClipboardHistoryCaptureSnapshot(
            payload: ClipboardHistoryPayload(items: [
                ClipboardHistoryPasteboardItem(representations: [
                    ClipboardHistoryRepresentation(
                        typeIdentifier: NSPasteboard.PasteboardType.string.rawValue,
                        data: Data(text.utf8)
                    ),
                    ClipboardHistoryRepresentation(
                        typeIdentifier: NSPasteboard.PasteboardType.html.rawValue,
                        data: Data("<p>\(text)</p>".utf8)
                    )
                ])
            ]),
            capturedAt: capturedAt,
            sourceApplicationName: "Rich Text Source",
            sourceBundleIdentifier: "com.example.rich-text"
        )
    }

    private func enrichment(text: String) -> ClipboardHistoryEnrichment {
        ClipboardHistoryEnrichment(
            typeIdentifiers: [NSPasteboard.PasteboardType.string.rawValue],
            searchableContent: text,
            previewText: text,
            recognizedImageText: "",
            imagePreviewData: nil,
            fileURLs: []
        )
    }
}

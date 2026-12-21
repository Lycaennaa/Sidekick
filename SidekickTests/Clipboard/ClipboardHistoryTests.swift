import AppKit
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

@MainActor
final class ClipboardHistoryTests: XCTestCase {
    func testCaptureReadsStringRepresentationFromRealNamedPasteboard() throws {
        let pasteboard = NSPasteboard(
            name: .init("ClipboardHistoryTests.\(UUID().uuidString)")
        )
        pasteboard.clearContents()
        let expectedText = "clipboard history from a real pasteboard"
        XCTAssertTrue(pasteboard.setString(expectedText, forType: .string))

        let snapshot = try XCTUnwrap(
            ClipboardHistoryPasteboardCapture.capture(from: pasteboard)
        )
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
        let root = URL(fileURLWithPath: #filePath)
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

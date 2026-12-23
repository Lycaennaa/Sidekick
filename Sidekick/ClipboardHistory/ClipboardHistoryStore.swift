import AppKit
import CryptoKit
import Foundation

enum ClipboardHistoryStoreError: LocalizedError {
    case keyUnavailable
    case invalidKey
    case corruptData
    case unsupportedVersion
    case notPrepared

    var errorDescription: String? {
        switch self {
        case .keyUnavailable:
            "Clipboard history encryption key is unavailable; existing history was left untouched."
        case .invalidKey:
            "Clipboard history encryption key is invalid; existing history was left untouched."
        case .corruptData:
            "Clipboard history could not be read; existing files were left untouched."
        case .unsupportedVersion:
            "Clipboard history uses an unsupported format version."
        case .notPrepared:
            "Clipboard history storage is not ready."
        }
    }
}

actor ClipboardHistoryStore {
    private static let indexFileName = "index.enc"
    private static let recordFileExtension = "record.enc"
    private static let indexAAD = Data("sidekick.clipboard-history.index.v1".utf8)
    private static let retentionLimit = 1_000
    private static let keychainAuthenticationReason = "Allow Sidekick to access the clipboard history encryption key."

    private let directoryURL: URL
    private let keychain: KeychainStore
    private let keychainAccount: String
    private var encryptionKey: SymmetricKey?
    // Canonical fingerprints derived from legacy entries' stored payloads.
    // Computed once per live entry so repeat lookups stay O(1) instead of
    // re-decrypting every record on every capture; evicted with the entry.
    // Only successful derivations are cached: a failed read must be
    // retried on the next capture rather than pinned as "not canonical".
    private var cachedCanonicalFingerprints: [UUID: Data] = [:]

    // Last successfully read/written index. `record()` previously
    // decrypted and JSON-decoded the whole index, then re-encoded and
    // re-encrypted it, on every capture. The store is an actor and
    // every mutation goes through `saveIndex`, so the cache stays
    // consistent; it is only populated after a successful read/write,
    // and `prepare()` validates against disk before trusting it.
    private var cachedIndex: ClipboardHistoryIndex?

    // Keep records in Application Support and their key in the user's Keychain so account migration can restore both.
    init(
        directoryURL: URL? = nil,
        keychain: KeychainStore = KeychainStore(service: "com.lycaennaa.sidekick.clipboard-history.v1"),
        keychainAccount: String = "encryption-key-v1"
    ) {
        self.directoryURL = directoryURL ?? Self.defaultDirectoryURL
        self.keychain = keychain
        self.keychainAccount = keychainAccount
    }

    func prepare() async throws {
        if encryptionKey != nil { return }
        let storedKey = try await keychain.read(
            account: keychainAccount,
            authenticationReason: Self.keychainAuthenticationReason
        )
        if let storedKey {
            guard let data = Data(base64Encoded: storedKey), data.count == 32 else {
                throw ClipboardHistoryStoreError.invalidKey
            }
            let key = SymmetricKey(data: data)
            encryptionKey = key
            _ = try readIndex()
            return
        }

        try createDirectoryIfNeeded()
        guard try !containsStoredData() else {
            throw ClipboardHistoryStoreError.keyUnavailable
        }
        let keyData = Self.randomKeyData()
        try await keychain.write(
            keyData.base64EncodedString(),
            replacing: nil,
            account: keychainAccount,
            authenticationReason: Self.keychainAuthenticationReason
        )
        guard try !containsStoredData() else {
            throw ClipboardHistoryStoreError.keyUnavailable
        }
        encryptionKey = SymmetricKey(data: keyData)
    }

    func entries() throws -> [ClipboardHistoryEntry] {
        try readIndex().entries.sorted { $0.capturedAt > $1.capturedAt }
    }

    func payload(for id: UUID) throws -> ClipboardHistoryPayload? {
        let index = try readIndex()
        guard index.entries.contains(where: { $0.id == id }) else { return nil }
        return try readPayload(id: id)
    }

    func record(
        _ snapshot: ClipboardHistoryCaptureSnapshot,
        enrichment: @Sendable () async -> ClipboardHistoryEnrichment,
        authorization: ClipboardHistoryCaptureAuthorization,
        generation: UInt64
    ) async throws -> ClipboardHistoryEntry? {
        guard authorization.isCurrent(generation) else { return nil }
        let payloadData = try Self.encoder.encode(snapshot.payload)
        let legacyFingerprint = Data(SHA256.hash(data: payloadData))
        let canonicalFingerprint = Self.canonicalFingerprint(for: snapshot.payload)
        let key = try readyKey()
        var index = try readIndex()
        if let duplicate = try findDuplicate(
            canonicalFingerprint: canonicalFingerprint,
            legacyFingerprint: legacyFingerprint,
            payload: snapshot.payload,
            entries: index.entries
        ) {
            return try refreshDuplicate(
                duplicate,
                snapshot: snapshot,
                in: &index,
                key: key,
                authorization: authorization,
                generation: generation,
                fingerprint: canonicalFingerprint
            )
        }

        let details = await enrichment()
        guard !Task.isCancelled, authorization.isCurrent(generation) else { return nil }

        let currentKey = try readyKey()
        index = try readIndex()
        if let duplicate = try findDuplicate(
            canonicalFingerprint: canonicalFingerprint,
            legacyFingerprint: legacyFingerprint,
            payload: snapshot.payload,
            entries: index.entries
        ) {
            return try refreshDuplicate(
                duplicate,
                snapshot: snapshot,
                in: &index,
                key: currentKey,
                authorization: authorization,
                generation: generation,
                fingerprint: canonicalFingerprint
            )
        }

        let id = UUID()
        let entry = ClipboardHistoryEntry(
            id: id,
            capturedAt: snapshot.capturedAt,
            sourceApplicationName: snapshot.sourceApplicationName,
            sourceBundleIdentifier: snapshot.sourceBundleIdentifier,
            typeIdentifiers: details.typeIdentifiers,
            searchableContent: details.searchableContent,
            previewText: details.previewText,
            recognizedImageText: details.recognizedImageText,
            imagePreviewData: details.imagePreviewData,
            fileURLs: details.fileURLs,
            payloadFingerprint: canonicalFingerprint ?? legacyFingerprint,
            isPinned: false
        )
        let recordURL = recordFileURL(id)
        do {
            var removedIDs: Set<UUID> = []
            guard let savedEntry = try authorization.performIfCurrent(generation, {
                let encryptedPayload = try Self.seal(
                    payloadData,
                    key: currentKey,
                    aad: Data(id.uuidString.utf8)
                )
                try encryptedPayload.write(to: recordURL, options: .atomic)
                try? setPrivatePermissions(at: recordURL)

                index.entries.append(entry)
                index.entries.sort { $0.capturedAt > $1.capturedAt }
                removedIDs = Self.pruneUnpinned(&index)
                try persistIndex(index, key: currentKey, removingRecords: removedIDs)
                return index.entries.first { $0.id == id }
            }) else {
                return nil
            }
            for removedID in removedIDs {
                cachedCanonicalFingerprints.removeValue(forKey: removedID)
            }
            return savedEntry
        } catch {
            try? FileManager.default.removeItem(at: recordURL)
            throw error
        }
    }

    func setPinned(_ isPinned: Bool, id: UUID) throws {
        let key = try readyKey()
        var index = try readIndex()
        guard let itemIndex = index.entries.firstIndex(where: { $0.id == id }) else { return }
        index.entries[itemIndex].isPinned = isPinned
        let removedIDs = Self.pruneUnpinned(&index)
        try persistIndex(index, key: key, removingRecords: removedIDs)
        for removedID in removedIDs {
            cachedCanonicalFingerprints.removeValue(forKey: removedID)
        }
    }

    func delete(id: UUID) throws {
        let key = try readyKey()
        var index = try readIndex()
        guard index.entries.contains(where: { $0.id == id }) else { return }
        index.entries.removeAll { $0.id == id }
        try persistIndex(index, key: key, removingRecords: Set([id]))
        cachedCanonicalFingerprints.removeValue(forKey: id)
    }

    func clearUnpinned() throws {
        let key = try readyKey()
        var index = try readIndex()
        let removedIDs = Set(index.entries.filter { !$0.isPinned }.map(\.id))
        guard !removedIDs.isEmpty else { return }
        index.entries.removeAll { removedIDs.contains($0.id) }
        try persistIndex(index, key: key, removingRecords: removedIDs)
        for removedID in removedIDs {
            cachedCanonicalFingerprints.removeValue(forKey: removedID)
        }
    }

    private func refreshDuplicate(
        _ duplicate: ClipboardHistoryEntry,
        snapshot: ClipboardHistoryCaptureSnapshot,
        in index: inout ClipboardHistoryIndex,
        key: SymmetricKey,
        authorization: ClipboardHistoryCaptureAuthorization,
        generation: UInt64,
        fingerprint: Data?
    ) throws -> ClipboardHistoryEntry? {
        guard let entryIndex = index.entries.firstIndex(where: { $0.id == duplicate.id }) else {
            throw ClipboardHistoryStoreError.corruptData
        }
        index.entries[entryIndex].capturedAt = max(
            index.entries[entryIndex].capturedAt,
            snapshot.capturedAt
        )
        index.entries[entryIndex].sourceApplicationName = snapshot.sourceApplicationName
        index.entries[entryIndex].sourceBundleIdentifier = snapshot.sourceBundleIdentifier
        if let fingerprint {
            index.entries[entryIndex].payloadFingerprint = fingerprint
        }
        return try authorization.performIfCurrent(generation, {
            try saveIndex(index, key: key)
            return index.entries[entryIndex]
        })
    }

    private func persistIndex(
        _ index: ClipboardHistoryIndex,
        key: SymmetricKey,
        removingRecords removedIDs: Set<UUID>
    ) throws {
        try saveIndex(index, key: key)
        for removedID in removedIDs {
            try? FileManager.default.removeItem(at: recordFileURL(removedID))
        }
    }

    private static func pruneUnpinned(_ index: inout ClipboardHistoryIndex) -> Set<UUID> {
        let unpinned = index.entries.filter { !$0.isPinned }.sorted {
            $0.capturedAt > $1.capturedAt
        }
        let retainedIDs = Set(unpinned.prefix(retentionLimit).map(\.id))
        let removedIDs = Set(index.entries.filter {
            !$0.isPinned && !retainedIDs.contains($0.id)
        }.map(\.id))
        index.entries.removeAll { removedIDs.contains($0.id) }
        return removedIDs
    }


    private func findDuplicate(
        canonicalFingerprint: Data?,
        legacyFingerprint: Data,
        payload: ClipboardHistoryPayload,
        entries: [ClipboardHistoryEntry]
    ) throws -> ClipboardHistoryEntry? {
        for entry in entries {
            if let canonicalFingerprint, entry.payloadFingerprint == canonicalFingerprint {
                return entry
            }
            if entry.payloadFingerprint == legacyFingerprint,
               try readPayload(id: entry.id) == payload {
                return entry
            }
        }
        if let canonicalFingerprint {
            // Entries stored before canonical fingerprints existed keep
            // their exact-byte fingerprint; match them by re-deriving the
            // canonical fingerprint from their stored payload, and let
            // refreshDuplicate upgrade the stored fingerprint.
            for entry in entries where entry.payloadFingerprint != legacyFingerprint
                && entry.payloadFingerprint != canonicalFingerprint {
                guard let derived = cachedCanonicalFingerprint(for: entry.id),
                      derived == canonicalFingerprint
                else { continue }
                return entry
            }
        }
        return nil
    }

    private func cachedCanonicalFingerprint(for id: UUID) -> Data? {
        if let cached = cachedCanonicalFingerprints[id] { return cached }
        guard let stored = try? readPayload(id: id),
              let derived = Self.canonicalFingerprint(for: stored)
        else { return nil }
        cachedCanonicalFingerprints[id] = derived
        return derived
    }

    // Dedup key for text-ish copies: the same text from different apps
    // arrives with different representation sets (extra HTML/RTF, UTF-16
    // vs UTF-8, trailing newline), so an exact byte fingerprint never
    // matches. Hash only the normalized plain text, ignoring rich-text
    // variants of that same text. Payloads with non-text content keep the
    // exact fingerprint, which still distinguishes e.g. two images.
    private static func canonicalFingerprint(for payload: ClipboardHistoryPayload) -> Data? {
        var plainTexts: Set<String> = []
        for item in payload.items {
            for representation in item.representations {
                switch representation.typeIdentifier {
                case NSPasteboard.PasteboardType.string.rawValue,
                     "public.utf16-external-plain-text":
                    if let text = decodePlainText(representation.data) {
                        plainTexts.insert(normalizePlainText(text))
                    }
                case NSPasteboard.PasteboardType.html.rawValue, "text/html",
                     NSPasteboard.PasteboardType.rtf.rawValue, "text/rtf",
                     "com.apple.rtfd":
                    break // Rich-text variant of the same text; not a separate key.
                default:
                    return nil
                }
            }
        }
        // One distinct normalized text across every plain representation
        // (an item commonly carries UTF-8 and UTF-16 copies of the same
        // text); two distinct texts mean the payload is not plain text.
        guard plainTexts.count == 1, let text = plainTexts.first else { return nil }
        var hasher = SHA256()
        hasher.update(data: Data("canonical-v1".utf8))
        hasher.update(data: Data("\0".utf8))
        hasher.update(data: Data(text.utf8))
        return Data(hasher.finalize())
    }

    private static func decodePlainText(_ data: Data) -> String? {
        // UTF-16 before UTF-8: NUL bytes are valid UTF-8, so bare
        // UTF-16LE/BE data would otherwise decode as NUL-interleaved text.
        if data.count >= 2 {
            let first = data[data.startIndex]
            let second = data[data.index(after: data.startIndex)]
            if first == 0xFF && second == 0xFE { return String(data: data, encoding: .utf16) }
            if first == 0xFE && second == 0xFF { return String(data: data, encoding: .utf16) }
        }
        if data.count >= 2 && data.count % 2 == 0 {
            let bytes = [UInt8](data)
            // ASCII-range code units anchor the endianness: their low
            // byte is printable (0x09...0x7E) and their high byte is
            // 0x00. In LE the ASCII bytes sit at even offsets, in BE at
            // odd offsets. UTF-8 text has no such parity split (both
            // parities are printable), so it never fires here.
            let evenBytesAreASCII = bytes.indices.filter { $0 % 2 == 0 }
                .allSatisfy { (0x09...0x7E).contains(bytes[$0]) }
            let oddBytesAreASCII = bytes.indices.filter { $0 % 2 == 1 }
                .allSatisfy { (0x09...0x7E).contains(bytes[$0]) }
            if evenBytesAreASCII && !oddBytesAreASCII {
                return String(data: data, encoding: .utf16LittleEndian)
            }
            if oddBytesAreASCII && !evenBytesAreASCII {
                return String(data: data, encoding: .utf16BigEndian)
            }
        }
        // No endianness anchor: UTF-8 first. Bare UTF-16 without an ASCII
        // anchor (e.g. pure CJK) is indistinguishable from UTF-8 bytes
        // alone, so it falls through to the UTF-16LE preference below —
        // the native byte order — only when UTF-8 decoding fails.
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16LittleEndian)
            ?? String(data: data, encoding: .utf16BigEndian)
    }

    private static func normalizePlainText(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func readPayload(id: UUID) throws -> ClipboardHistoryPayload {
        let key = try readyKey()
        let encryptedData = try Data(contentsOf: recordFileURL(id))
        let data = try Self.open(encryptedData, key: key, aad: Data(id.uuidString.utf8))
        return try Self.decoder.decode(ClipboardHistoryPayload.self, from: data)
    }

    private func readIndex() throws -> ClipboardHistoryIndex {
        if let cachedIndex { return cachedIndex }
        let key = try readyKey()
        let url = directoryURL.appendingPathComponent(Self.indexFileName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            let empty = ClipboardHistoryIndex(version: 1, entries: [])
            cachedIndex = empty
            return empty
        }
        do {
            let encryptedData = try Data(contentsOf: url)
            let data = try Self.open(encryptedData, key: key, aad: Self.indexAAD)
            let index = try Self.decoder.decode(ClipboardHistoryIndex.self, from: data)
            guard index.version == 1 else { throw ClipboardHistoryStoreError.unsupportedVersion }
            cachedIndex = index
            return index
        } catch let error as ClipboardHistoryStoreError {
            throw error
        } catch {
            throw ClipboardHistoryStoreError.corruptData
        }
    }

    private func saveIndex(_ index: ClipboardHistoryIndex, key: SymmetricKey) throws {
        try createDirectoryIfNeeded()
        let data = try Self.encoder.encode(index)
        let sealed = try Self.seal(data, key: key, aad: Self.indexAAD)
        let url = directoryURL.appendingPathComponent(Self.indexFileName)
        do {
            try sealed.write(to: url, options: .atomic)
        } catch {
            cachedIndex = nil
            throw error
        }
        cachedIndex = index
        try? setPrivatePermissions(at: url)
    }

    private func readyKey() throws -> SymmetricKey {
        guard let encryptionKey else { throw ClipboardHistoryStoreError.notPrepared }
        return encryptionKey
    }

    private func createDirectoryIfNeeded() throws {
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directoryURL.path
        )
    }

    private func setPrivatePermissions(at url: URL) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: url.path
        )
    }

    private func containsStoredData() throws -> Bool {
        guard FileManager.default.fileExists(atPath: directoryURL.path) else { return false }
        return try FileManager.default.contentsOfDirectory(atPath: directoryURL.path)
            .contains { $0 == Self.indexFileName || $0.hasSuffix(".\(Self.recordFileExtension)") }
    }

    private func recordFileURL(_ id: UUID) -> URL {
        directoryURL.appendingPathComponent("\(id.uuidString).\(Self.recordFileExtension)")
    }

    private static var defaultDirectoryURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sidekick/ClipboardHistory", isDirectory: true)
    }

    private static var encoder: PropertyListEncoder {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return encoder
    }

    private static var decoder: PropertyListDecoder { PropertyListDecoder() }

    private static func randomKeyData() -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    private static func seal(_ data: Data, key: SymmetricKey, aad: Data) throws -> Data {
        guard let combined = try AES.GCM.seal(data, using: key, authenticating: aad).combined else {
            throw ClipboardHistoryStoreError.corruptData
        }
        return combined
    }

    private static func open(_ data: Data, key: SymmetricKey, aad: Data) throws -> Data {
        let box = try AES.GCM.SealedBox(combined: data)
        return try AES.GCM.open(box, using: key, authenticating: aad)
    }
}

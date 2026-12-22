import Foundation

nonisolated struct ClipboardHistoryRepresentation: Codable, Hashable, Sendable {
    let typeIdentifier: String
    let data: Data
}

nonisolated struct ClipboardHistoryPasteboardItem: Codable, Hashable, Sendable {
    let representations: [ClipboardHistoryRepresentation]
}

nonisolated struct ClipboardHistoryPayload: Codable, Hashable, Sendable {
    let items: [ClipboardHistoryPasteboardItem]
}

nonisolated struct ClipboardHistoryCaptureSnapshot: Sendable {
    let payload: ClipboardHistoryPayload
    let capturedAt: Date
    let sourceApplicationName: String
    let sourceBundleIdentifier: String?
}

nonisolated struct ClipboardHistoryEnrichment: Sendable {
    let typeIdentifiers: [String]
    let searchableContent: String
    let previewText: String
    let recognizedImageText: String
    let imagePreviewData: Data?
    let fileURLs: [String]
}

nonisolated struct ClipboardHistoryEntry: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    var capturedAt: Date
    var sourceApplicationName: String
    var sourceBundleIdentifier: String?
    let typeIdentifiers: [String]
    let searchableContent: String
    let previewText: String
    let recognizedImageText: String
    let imagePreviewData: Data?
    let fileURLs: [String]
    var payloadFingerprint: Data
    var isPinned: Bool

    var searchableText: String {
        ([searchableContent, previewText, recognizedImageText, sourceApplicationName, sourceBundleIdentifier ?? ""]
            + typeIdentifiers
            + fileURLs.map { URL(fileURLWithPath: $0).lastPathComponent })
            .joined(separator: " ")
    }

    var hasUnavailableFileReference: Bool {
        fileURLs.contains { !FileManager.default.fileExists(atPath: $0) }
    }
}

nonisolated struct ClipboardHistoryIndex: Codable, Sendable {
    let version: Int
    var entries: [ClipboardHistoryEntry]
}

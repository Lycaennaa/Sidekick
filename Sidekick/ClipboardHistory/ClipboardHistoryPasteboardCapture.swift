import AppKit

@MainActor
enum ClipboardHistoryPasteboardCapture {
    // Provider reads run through the bounded native-materialization
    // gateway (background worker queue, deadline-bounded delivery),
    // never synchronously on the main actor. The accepted-byte cap
    // below is checked after materialization, matching the gateway's
    // documented semantics: it bounds what history stores, not provider
    // allocation. A stale capture is dropped by the caller's change-count
    // revalidation.
    static let maximumRepresentationBytes = PasteboardSnapshotPolicy.maximumBytes
    /// History stores whole representations (including large images), so
    /// provider reads get a materially longer result deadline than
    /// file-URL reads; reusing the 0.25 s file-URL deadline would
    /// silently drop slow image materializations. The gateway still
    /// only bounds result delivery, never provider work.
    static let maximumRepresentationReadDuration: TimeInterval = 5

    static func capture(
        from pasteboard: NSPasteboard = .general,
        expectedChangeCount: Int? = nil,
        sourceApplication: NSRunningApplication? = NSWorkspace.shared.frontmostApplication,
        capturedAt: Date = Date()
    ) async -> ClipboardHistoryCaptureSnapshot? {
        let initialChangeCount = expectedChangeCount ?? pasteboard.changeCount
        guard let items = pasteboard.pasteboardItems, !items.isEmpty else { return nil }

        var capturedItems: [ClipboardHistoryPasteboardItem] = []
        for item in items {
            var representations: [ClipboardHistoryRepresentation] = []
            for type in item.types.sorted(by: { $0.rawValue < $1.rawValue }) {
                guard pasteboard.changeCount == initialChangeCount,
                      !Task.isCancelled else { return nil }
                let result = await PasteboardNativeMaterializationGateway.readData(
                    from: item,
                    forType: type,
                    maximumAcceptedBytes: maximumRepresentationBytes,
                    deadlineInterval: maximumRepresentationReadDuration
                )
                guard case let .data(data) = result else { continue }
                representations.append(
                    ClipboardHistoryRepresentation(typeIdentifier: type.rawValue, data: data)
                )
            }
            if !representations.isEmpty {
                capturedItems.append(ClipboardHistoryPasteboardItem(representations: representations))
            }
        }

        guard pasteboard.changeCount == initialChangeCount,
              !capturedItems.isEmpty else {
            return nil
        }

        return ClipboardHistoryCaptureSnapshot(
            payload: ClipboardHistoryPayload(items: capturedItems),
            capturedAt: capturedAt,
            sourceApplicationName: sourceApplication?.localizedName ?? "Unknown App",
            sourceBundleIdentifier: sourceApplication?.bundleIdentifier
        )
    }
}

import AppKit

@MainActor
enum ClipboardHistoryPasteboardCapture {
    static func capture(
        from pasteboard: NSPasteboard = .general,
        sourceApplication: NSRunningApplication? = NSWorkspace.shared.frontmostApplication,
        capturedAt: Date = Date()
    ) -> ClipboardHistoryCaptureSnapshot? {
        let initialChangeCount = pasteboard.changeCount
        guard let items = pasteboard.pasteboardItems, !items.isEmpty else { return nil }

        var capturedItems: [ClipboardHistoryPasteboardItem] = []
        for item in items {
            var representations: [ClipboardHistoryRepresentation] = []
            for type in item.types.sorted(by: { $0.rawValue < $1.rawValue }) {
                guard let data = item.data(forType: type) else { continue }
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

import AppKit

@MainActor
extension PasteboardSnapshot {
    static func boundedItems(
        from pasteboard: any PasteboardAccess,
        maximumItems: Int,
        rejectingOverflow: Bool = false
    ) -> [NSPasteboardItem]? {
        guard maximumItems >= 0 else { return nil }
        // AppKit exposes no count/indexed-item API; this is the sole item-array boundary.
        guard let sourceItems = pasteboard.pasteboardItems else { return [] }
        guard sourceItems.count <= maximumItems else {
            return rejectingOverflow ? nil : Array(sourceItems.prefix(maximumItems))
        }
        return sourceItems
    }

    static func boundedFileURLs(
        from pasteboard: any PasteboardAccess,
        maximumItems: Int,
        maximumTypesPerItem: Int,
        expectedChangeCount: Int? = nil,
        maximumReadDuration: TimeInterval = maximumFileURLReadDuration,
        fileURLReader: any PasteboardFileURLReading = SystemPasteboardFileURLReader()
    ) async -> [URL]? {
        guard maximumTypesPerItem >= 0,
              maximumReadDuration.isFinite,
              maximumReadDuration >= 0 else {
            return nil
        }
        guard expectedChangeCount == nil || pasteboard.changeCount == expectedChangeCount else {
            return nil
        }
        guard let items = boundedItems(
            from: pasteboard,
            maximumItems: maximumItems,
            rejectingOverflow: true
        ) else {
            return nil
        }
        let request = FileURLScanRequest(
            pasteboard: pasteboard,
            expectedChangeCount: expectedChangeCount,
            maximumTypesPerItem: maximumTypesPerItem,
            maximumReadDuration: maximumReadDuration,
            fileURLReader: fileURLReader
        )
        return await collectFileURLs(in: items, request: request)
    }

    private static func fileURL(
        from item: NSPasteboardItem,
        maximumReadDuration: TimeInterval,
        fileURLReader: any PasteboardFileURLReading
    ) async -> URL? {
        guard case let .data(data) = await fileURLReader.readFileURLData(
            from: item,
            maximumBytes: maximumFileURLBytes,
            timeout: maximumReadDuration
        ),
        !Task.isCancelled,
        let url = PasteboardTypePolicy.url(from: data) else {
            return nil
        }
        return url.standardizedFileURL
    }

    static func exactFileURL(
        from pasteboard: any PasteboardAccess,
        maximumItems: Int,
        maximumTypesPerItem: Int,
        expectedChangeCount: Int? = nil,
        maximumReadDuration: TimeInterval = maximumFileURLReadDuration,
        fileURLReader: any PasteboardFileURLReading = SystemPasteboardFileURLReader()
    ) async -> URL? {
        guard let urls = await exactFileURLs(
            from: pasteboard,
            maximumItems: maximumItems,
            maximumTypesPerItem: maximumTypesPerItem,
            expectedChangeCount: expectedChangeCount,
            maximumReadDuration: maximumReadDuration,
            fileURLReader: fileURLReader
        ),
        urls.count == 1 else {
            return nil
        }
        return urls[0]
    }

    static func exactFileURLs(
        from pasteboard: any PasteboardAccess,
        maximumItems: Int,
        maximumTypesPerItem: Int,
        expectedChangeCount: Int? = nil,
        maximumReadDuration: TimeInterval = maximumFileURLReadDuration,
        fileURLReader: any PasteboardFileURLReading = SystemPasteboardFileURLReader()
    ) async -> [URL]? {
        guard maximumReadDuration.isFinite,
              maximumReadDuration >= 0,
              maximumTypesPerItem >= 1 else {
            return nil
        }
        if let expectedChangeCount,
           pasteboard.changeCount != expectedChangeCount {
            return nil
        }
        guard let items = boundedItems(
            from: pasteboard,
            maximumItems: maximumItems,
            rejectingOverflow: true
        ),
        !items.isEmpty else {
            return nil
        }

        var urls: [URL] = []
        for item in items {
            guard maximumTypesPerItem >= item.types.count,
                  item.types.contains(.fileURL),
                  let url = await fileURL(
                      from: item,
                      maximumReadDuration: maximumReadDuration,
                      fileURLReader: fileURLReader
                  ),
                  !Task.isCancelled,
                  expectedChangeCount == nil || pasteboard.changeCount == expectedChangeCount else {
                return nil
            }

            let types = item.types
            let isFileURLOnly = types.count == 1 && types.first == .fileURL
            let isConvertedImageFile = types.count == 2
                && ClipboardImageFormat(fileExtension: url.pathExtension).map {
                    types.contains(NSPasteboard.PasteboardType($0.typeIdentifier))
                } == true
            guard isFileURLOnly || isConvertedImageFile else { return nil }
            urls.append(url)
        }

        if let expectedChangeCount,
           pasteboard.changeCount != expectedChangeCount {
            return nil
        }
        return urls
    }

    static func contentsMatch(
        currentItems: [NSPasteboardItem]?,
        expectedItems: [NSPasteboardItem],
        configuration: ContentMatchConfiguration,
        allowUnverifiedRepresentations: Bool = false
    ) async -> Bool {
        guard configuration.maximumBytes >= 0,
              configuration.maximumTypesPerItem >= 0 else {
            return false
        }
        guard let currentItems else { return expectedItems.isEmpty }
        guard currentItems.count == expectedItems.count else { return false }

        var remainingBytes = configuration.maximumBytes
        for (itemIndex, (currentItem, expectedItem)) in zip(currentItems, expectedItems).enumerated() {
            let expectedTypes = expectedItem.types
            guard expectedTypes.count <= configuration.maximumTypesPerItem,
                  currentItem.types == expectedTypes else {
                return false
            }
            for type in expectedTypes {
                if allowUnverifiedRepresentations,
                   configuration.unverifiedRepresentationTypesByItem[itemIndex]?.contains(type.rawValue) == true {
                    continue
                }
                guard let expectedData = await boundedData(
                    from: expectedItem,
                    forType: type,
                    maximumBytes: remainingBytes,
                    configuration: configuration
                ),
                let currentData = await boundedData(
                    from: currentItem,
                    forType: type,
                    maximumBytes: remainingBytes,
                    configuration: configuration
                ),
                expectedData.count <= remainingBytes,
                currentData.count <= remainingBytes,
                expectedData == currentData else {
                    return false
                }
                remainingBytes -= currentData.count
            }
        }
        return true
    }

    private static func boundedData(
        from item: NSPasteboardItem,
        forType type: NSPasteboard.PasteboardType,
        maximumBytes: Int,
        configuration: ContentMatchConfiguration
    ) async -> Data? {
        guard maximumBytes >= 0, !Task.isCancelled else { return nil }
        if type == .fileURL {
            guard case let .data(data) = await configuration.fileURLReader.readFileURLData(
                from: item,
                maximumBytes: maximumBytes,
                timeout: maximumFileURLReadDuration
            ) else {
                return nil
            }
            return data
        }
        guard case let .data(data) = await configuration.payloadReader.readData(
            from: item,
            forType: type,
            maximumBytes: maximumBytes
        ) else {
            return nil
        }
        return data
    }

}
@MainActor
private extension PasteboardSnapshot {
    private struct FileURLScanRequest {
        let pasteboard: any PasteboardAccess
        let expectedChangeCount: Int?
        let maximumTypesPerItem: Int
        let maximumReadDuration: TimeInterval
        let fileURLReader: any PasteboardFileURLReading
    }

    private static func collectFileURLs(
        in items: [NSPasteboardItem],
        request: FileURLScanRequest
    ) async -> [URL]? {
        var urls: [URL] = []
        for item in items {
            guard isCurrent(request) else { return nil }
            guard item.types.count <= request.maximumTypesPerItem else { return nil }
            guard PasteboardTypePolicy.containsFileURL(
                in: item,
                maximumTypesPerItem: request.maximumTypesPerItem
            ) else {
                continue
            }
            guard let url = await fileURL(
                from: item,
                maximumReadDuration: request.maximumReadDuration,
                fileURLReader: request.fileURLReader
            ), isCurrent(request) else {
                return nil
            }
            urls.append(url)
        }
        guard isCurrent(request) else { return nil }
        return urls
    }

    private static func isCurrent(_ request: FileURLScanRequest) -> Bool {
        !Task.isCancelled
            && (request.expectedChangeCount == nil
                || request.pasteboard.changeCount == request.expectedChangeCount)
    }

}

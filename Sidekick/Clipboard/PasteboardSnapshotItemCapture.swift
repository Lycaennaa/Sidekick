import AppKit

@MainActor
extension PasteboardSnapshot {
    static func capture(
        from pasteboard: any PasteboardAccess,
        expectedChangeCount: Int,
        limits: Limits,
        sourceItems: [NSPasteboardItem]? = nil,
        materializedRepresentations: [MaterializedRepresentation] = [],
        fileURLReader: any PasteboardFileURLReading = SystemPasteboardFileURLReader(),
        payloadReader: any PasteboardPayloadReading = SystemPasteboardPayloadReader(),
        unreadableRepresentationPolicy: UnreadableRepresentationPolicy = .fail
    ) async -> CaptureResult {
        guard !Task.isCancelled,
              pasteboard.changeCount == expectedChangeCount else { return .stale }
        let capturedItems: [NSPasteboardItem]
        if let sourceItems {
            guard sourceItems.count <= limits.maximumItems else { return .failed }
            capturedItems = sourceItems
        } else {
            guard let boundedItems = boundedItems(
                from: pasteboard,
                maximumItems: limits.maximumItems,
                rejectingOverflow: true
            ) else {
                return .failed
            }
            capturedItems = boundedItems
        }
        var cachedRepresentations: [MaterializedRepresentationKey: MaterializedRepresentationValue] = [:]
        for representation in materializedRepresentations {
            let key = MaterializedRepresentationKey(
                itemIndex: representation.itemIndex,
                typeIdentifier: representation.type.rawValue
            )
            if let data = representation.data {
                cachedRepresentations[key] = .data(data)
            } else {
                cachedRepresentations[key] = .failed
            }
        }
        let request = CaptureRequest(
            pasteboard: pasteboard,
            expectedChangeCount: expectedChangeCount,
            limits: limits,
            cachedRepresentations: cachedRepresentations,
            fileURLReader: fileURLReader,
            payloadReader: payloadReader,
            unreadableRepresentationPolicy: unreadableRepresentationPolicy
        )
        return await captureItems(capturedItems, request: request)
    }
}

@MainActor
private extension PasteboardSnapshot {
    private struct MaterializedRepresentationKey: Hashable {
        let itemIndex: Int
        let typeIdentifier: String
    }

    private enum MaterializedRepresentationValue {
        case data(Data)
        case failed
    }

    private struct CaptureRequest {
        let pasteboard: any PasteboardAccess
        let expectedChangeCount: Int
        let limits: Limits
        let cachedRepresentations: [MaterializedRepresentationKey: MaterializedRepresentationValue]
        let fileURLReader: any PasteboardFileURLReading
        let payloadReader: any PasteboardPayloadReading
        let unreadableRepresentationPolicy: UnreadableRepresentationPolicy
    }

    private enum CaptureDataResult {
        case data(Data)
        case stale
        case unavailable
        case failed
    }

    private enum CaptureItemResult {
        case copied(NSPasteboardItem, unverifiedTypes: Set<String>)
        case stale
        case failed
    }

    private static func captureItems(
        _ sourceItems: [NSPasteboardItem],
        request: CaptureRequest
    ) async -> CaptureResult {
        var totalBytes = 0
        var copies: [NSPasteboardItem] = []
        var unverifiedTypesByItem: [Int: Set<String>] = [:]
        copies.reserveCapacity(sourceItems.count)
        for (itemIndex, sourceItem) in sourceItems.enumerated() {
            guard isCurrent(request) else { return .stale }
            guard sourceItem.types.count <= request.limits.maximumTypesPerItem else {
                return .failed
            }
            switch await copyItem(
                sourceItem,
                itemIndex: itemIndex,
                totalBytes: &totalBytes,
                request: request
            ) {
            case let .copied(copy, unverifiedTypes):
                guard isCurrent(request) else { return .stale }
                copies.append(copy)
                if !unverifiedTypes.isEmpty {
                    unverifiedTypesByItem[itemIndex] = unverifiedTypes
                }
            case .stale:
                return .stale
            case .failed:
                return .failed
            }
        }
        guard isCurrent(request) else { return .stale }
        return .captured(
            PasteboardSnapshot(
                items: copies,
                unverifiedRepresentationTypesByItem: unverifiedTypesByItem
            )
        )
    }

    private static func copyItem(
        _ sourceItem: NSPasteboardItem,
        itemIndex: Int,
        totalBytes: inout Int,
        request: CaptureRequest
    ) async -> CaptureItemResult {
        let copy = NSPasteboardItem()
        var unverifiedTypes = Set<String>()
        for type in sourceItem.types {
            guard isCurrent(request) else { return .stale }
            switch await captureData(
                from: sourceItem,
                itemIndex: itemIndex,
                forType: type,
                maximumBytes: request.limits.maximumBytes - totalBytes,
                request: request
            ) {
            case let .data(data):
                guard isCurrent(request) else { return .stale }
                guard data.count <= request.limits.maximumBytes - totalBytes,
                      copy.setData(data, forType: type) else {
                    return .failed
                }
                totalBytes += data.count
            case .stale:
                return .stale
            case .unavailable:
                guard request.unreadableRepresentationPolicy == .preserveOriginalItemForRollback else {
                    return .failed
                }
                unverifiedTypes.insert(type.rawValue)
            case .failed:
                return .failed
            }
        }
        let rollbackItem = unverifiedTypes.isEmpty ? copy : sourceItem
        return .copied(rollbackItem, unverifiedTypes: unverifiedTypes)
    }

    private static func captureData(
        from item: NSPasteboardItem,
        itemIndex: Int,
        forType type: NSPasteboard.PasteboardType,
        maximumBytes: Int,
        request: CaptureRequest
    ) async -> CaptureDataResult {
        let key = MaterializedRepresentationKey(
            itemIndex: itemIndex,
            typeIdentifier: type.rawValue
        )
        if let cached = request.cachedRepresentations[key] {
            return cachedCaptureResult(cached)
        }
        if type == .fileURL {
            return await readFileURLRepresentation(
                from: item,
                maximumBytes: maximumBytes,
                request: request
            )
        }
        return await readPayloadRepresentation(
            from: item,
            forType: type,
            maximumBytes: maximumBytes,
            request: request
        )
    }

    private static func cachedCaptureResult(
        _ value: MaterializedRepresentationValue
    ) -> CaptureDataResult {
        switch value {
        case let .data(data):
            return .data(data)
        case .failed:
            return .unavailable
        }
    }

    private static func readFileURLRepresentation(
        from item: NSPasteboardItem,
        maximumBytes: Int,
        request: CaptureRequest
    ) async -> CaptureDataResult {
        let result = await request.fileURLReader.readFileURLData(
            from: item,
            maximumBytes: maximumBytes,
            timeout: maximumFileURLReadDuration
        )
        guard isCurrent(request) else { return .stale }
        switch result {
        case let .data(data):
            return .data(data)
        case .cancelled:
            return .stale
        case .tooLarge:
            return .failed
        case .missing, .timedOut, .unavailable, .failed:
            return .unavailable
        }
    }

    private static func readPayloadRepresentation(
        from item: NSPasteboardItem,
        forType type: NSPasteboard.PasteboardType,
        maximumBytes: Int,
        request: CaptureRequest
    ) async -> CaptureDataResult {
        let result = await request.payloadReader.readData(
            from: item,
            forType: type,
            maximumBytes: maximumBytes
        )
        guard isCurrent(request) else { return .stale }
        switch result {
        case let .data(data):
            return .data(data)
        case .cancelled:
            return .stale
        case .tooLarge:
            return .failed
        case .missing, .timedOut, .unavailable, .failed:
            return .unavailable
        }
    }

    private static func isCurrent(_ request: CaptureRequest) -> Bool {
        !Task.isCancelled && request.pasteboard.changeCount == request.expectedChangeCount
    }
}

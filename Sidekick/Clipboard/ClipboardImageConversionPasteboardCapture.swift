import AppKit
import ImageIO
import UniformTypeIdentifiers

@MainActor
enum ClipboardImageConversionPasteboardCapture {
    static func captureImage(
        from pasteboard: any PasteboardAccess,
        outputFormat: ClipboardImageFormat = .webP,
        skipAlreadyOutputFormatFiles: Bool = false,
        requireImageFileContents: Bool = false,
        fileURLReader: any PasteboardFileURLReading = SystemPasteboardFileURLReader(),
        payloadReader: any PasteboardPayloadReading = SystemPasteboardPayloadReader()
    ) async -> ClipboardImageConversionCapture {
        let sourceChangeCount = pasteboard.changeCount
        guard let items = PasteboardSnapshot.boundedItems(
            from: pasteboard,
            maximumItems: PasteboardSnapshotPolicy.maximumItems,
            rejectingOverflow: true
        ) else {
            return .unavailable
        }
        guard items.allSatisfy({ $0.types.count <= PasteboardSnapshotPolicy.maximumTypesPerItem }) else {
            return .unavailable
        }

        let request = CaptureRequest(
            pasteboard: pasteboard,
            items: items,
            sourceChangeCount: sourceChangeCount,
            fileURLReader: fileURLReader,
            payloadReader: payloadReader,
            requireImageFileContents: requireImageFileContents
        )
        return await capture(
            request: request,
            outputFormat: outputFormat,
            skipAlreadyOutputFormatFiles: skipAlreadyOutputFormatFiles
        )
    }

    static func referencesFile(
        _ url: URL,
        pasteboard: any PasteboardAccess,
        maximumReadDuration: TimeInterval = PasteboardSnapshot.maximumFileURLReadDuration,
        fileURLReader: any PasteboardFileURLReading = SystemPasteboardFileURLReader()
    ) async -> Bool {
        let expectedChangeCount = pasteboard.changeCount
        guard let referencedURLs = await PasteboardSnapshot.boundedFileURLs(
            from: pasteboard,
            maximumItems: PasteboardSnapshotPolicy.maximumItems,
            maximumTypesPerItem: PasteboardSnapshotPolicy.maximumTypesPerItem,
            expectedChangeCount: expectedChangeCount,
            maximumReadDuration: maximumReadDuration,
            fileURLReader: fileURLReader
        ),
        !Task.isCancelled,
        pasteboard.changeCount == expectedChangeCount else {
            return true
        }
        return referencedURLs.contains(url.standardizedFileURL)
    }
}

extension ClipboardImageConversionPasteboardCapture {
    struct CaptureRequest {
        let pasteboard: any PasteboardAccess
        let items: [NSPasteboardItem]
        let sourceChangeCount: Int
        let fileURLReader: any PasteboardFileURLReading
        let payloadReader: any PasteboardPayloadReading
        let requireImageFileContents: Bool
    }

    struct TypedItem {
        let itemIndex: Int
        let item: NSPasteboardItem
        let type: NSPasteboard.PasteboardType
    }

    enum ItemOutcome {
        case image(
            ClipboardImageConversionImage,
            materializedByteCount: Int,
            representation: PasteboardSnapshot.MaterializedRepresentation?
        )
        case skipped(
            ClipboardImageConversionSkipReason,
            representation: PasteboardSnapshot.MaterializedRepresentation?,
            materializedByteCount: Int
        )
        case ignored
    }

    enum ItemCaptureResult {
        case outcome(ItemOutcome)
        case stale
    }
    enum BatchCaptureResult {
        case outcomes([ItemOutcome])
        case stale
    }

    enum FileCaptureResult {
        case outcome(ItemOutcome)
        case usePayload(materializedByteCount: Int)
        case stale
    }

    struct PreparedImages {
        let images: [ClipboardImageConversionImage]
        let skippedImageCount: Int
        let unavailableCount: Int
        let failedCount: Int
        let candidateCount: Int
        let materializedRepresentations: [PasteboardSnapshot.MaterializedRepresentation]

        init(
            outcomes: [ItemOutcome],
            existingMaterializedRepresentations: [PasteboardSnapshot.MaterializedRepresentation]
        ) {
            var images: [ClipboardImageConversionImage] = []
            var skippedImageCount = 0
            var unavailableCount = 0
            var failedCount = 0
            var candidateCount = 0
            var materializedRepresentations = existingMaterializedRepresentations

            for outcome in outcomes {
                switch outcome {
                case let .image(image, _, representation):
                    images.append(image)
                    candidateCount += 1
                    if let representation {
                        materializedRepresentations.append(representation)
                    }
                case let .skipped(reason, representation, _):
                    skippedImageCount += 1
                    candidateCount += 1
                    if let representation {
                        materializedRepresentations.append(representation)
                    }
                    switch reason {
                    case .invalidImage:
                        break
                    case .failed:
                        failedCount += 1
                    case .unavailable:
                        unavailableCount += 1
                    }
                case .ignored:
                    break
                }
            }

            self.images = images
            self.skippedImageCount = skippedImageCount
            self.unavailableCount = unavailableCount
            self.failedCount = failedCount
            self.candidateCount = candidateCount
            self.materializedRepresentations = materializedRepresentations
        }
    }

    static func capture(
        request: CaptureRequest,
        outputFormat: ClipboardImageFormat,
        skipAlreadyOutputFormatFiles: Bool
    ) async -> ClipboardImageConversionCapture {
        switch await ClipboardImageConversionFileCapture.scan(
            pasteboard: request.pasteboard,
            items: request.items,
            sourceChangeCount: request.sourceChangeCount,
            fileURLReader: request.fileURLReader,
            requireImageFileContents: request.requireImageFileContents
        ) {
        case let .terminal(result):
            return result
        case let .files(scannedFiles):
            return await captureImages(
                scannedFiles,
                request: request,
                outputFormat: outputFormat,
                skipAlreadyOutputFormatFiles: skipAlreadyOutputFormatFiles
            )
        }
    }

    static func captureImages(
        _ scannedFiles: ClipboardImageConversionFileCapture.ScannedFiles,
        request: CaptureRequest,
        outputFormat: ClipboardImageFormat,
        skipAlreadyOutputFormatFiles: Bool
    ) async -> ClipboardImageConversionCapture {
        let batchResult = await captureItems(
            scannedFiles,
            request: request,
            outputFormat: outputFormat
        )
        guard case let .outcomes(outcomes) = batchResult else { return .stale }
        let prepared = PreparedImages(
            outcomes: outcomes,
            existingMaterializedRepresentations: scannedFiles.materializedRepresentations
        )
        return await finishCapture(
            prepared,
            request: request,
            skipAlreadyOutputFormatFiles: skipAlreadyOutputFormatFiles
        )
    }

    static func finishCapture(
        _ prepared: PreparedImages,
        request: CaptureRequest,
        skipAlreadyOutputFormatFiles: Bool
    ) async -> ClipboardImageConversionCapture {
        guard isCurrent(request) else { return .stale }
        guard !prepared.images.isEmpty else { return emptyCaptureResult(prepared) }
        let targetFormatCount = prepared.images.filter(\.preserveOriginalEncoding).count
        if skipAlreadyOutputFormatFiles,
           targetFormatCount == prepared.images.count {
            if prepared.failedCount > 0 { return .failed }
            if prepared.unavailableCount > 0 { return .unavailable }
            return .alreadyOutputFormat
        }

        let images: [ClipboardImageConversionImage]
        if !skipAlreadyOutputFormatFiles, targetFormatCount == prepared.images.count {
            images = prepared.images.map {
                ClipboardImageConversionImage(source: $0.source, preserveOriginalEncoding: false)
            }
        } else {
            images = prepared.images
        }
        return await captureSnapshot(
            images: images,
            skippedImageCount: prepared.skippedImageCount,
            materializedRepresentations: prepared.materializedRepresentations,
            request: request
        )
    }

    static func emptyCaptureResult(_ prepared: PreparedImages) -> ClipboardImageConversionCapture {
        if prepared.candidateCount == 0 { return .noImage }
        if prepared.failedCount > 0 { return .failed }
        if prepared.unavailableCount > 0 { return .unavailable }
        return .noImage
    }

    static func imageRepresentations(
        in items: [NSPasteboardItem],
        excluding excludedIndexes: Set<Int>,
        preferredFormat: ClipboardImageFormat
    ) -> [Int: TypedItem] {
        var result: [Int: TypedItem] = [:]
        for (itemIndex, item) in items.enumerated() where !excludedIndexes.contains(itemIndex) {
            let typedItems = item.types.map { TypedItem(itemIndex: itemIndex, item: item, type: $0) }
            guard let fallback = typedItems.first(where: { $0.type == .png })
                ?? typedItems.first(where: { $0.type == .tiff })
                ?? typedItems.first(where: { PasteboardTypePolicy.isImage($0.type) }) else {
                continue
            }
            result[itemIndex] = typedItems.first(where: {
                UTType($0.type.rawValue)?.conforms(to: preferredFormat.uniformType) == true
            }) ?? fallback
        }
        return result
    }

    nonisolated static func matchesOutputFormat(
        for data: Data,
        outputFormat: ClipboardImageFormat
    ) -> Bool? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let sourceType = CGImageSourceGetType(source) as String?,
              let contentType = UTType(sourceType),
              contentType.conforms(to: .image) else {
            return nil
        }
        return contentType.conforms(to: outputFormat.uniformType)
    }

    static func captureSnapshot(
        images: [ClipboardImageConversionImage],
        skippedImageCount: Int,
        materializedRepresentations: [PasteboardSnapshot.MaterializedRepresentation],
        request: CaptureRequest
    ) async -> ClipboardImageConversionCapture {
        guard !Task.isCancelled,
              request.pasteboard.changeCount == request.sourceChangeCount else {
            return .stale
        }
        let snapshotResult = await PasteboardSnapshot.capture(
            from: request.pasteboard,
            expectedChangeCount: request.sourceChangeCount,
            limits: PasteboardSnapshot.Limits(
                maximumBytes: PasteboardSnapshotPolicy.maximumBytes,
                maximumItems: PasteboardSnapshotPolicy.maximumItems,
                maximumTypesPerItem: PasteboardSnapshotPolicy.maximumTypesPerItem
            ),
            sourceItems: request.items,
            materializedRepresentations: materializedRepresentations,
            fileURLReader: request.fileURLReader,
            payloadReader: request.payloadReader,
            unreadableRepresentationPolicy: .preserveOriginalItemForRollback
        )
        guard !Task.isCancelled,
              request.pasteboard.changeCount == request.sourceChangeCount else {
            return .stale
        }
        switch snapshotResult {
        case let .captured(snapshot):
            return .source(
                ClipboardImageConversionCapturedSource(
                    images: images,
                    skippedImageCount: skippedImageCount,
                    changeCount: request.sourceChangeCount,
                    snapshot: snapshot
                )
            )
        case .stale:
            return .stale
        case .failed:
            return .failed
        }
    }
}

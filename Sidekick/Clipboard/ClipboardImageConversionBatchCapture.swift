import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension ClipboardImageConversionPasteboardCapture {
    static func captureItems(
        _ scannedFiles: ClipboardImageConversionFileCapture.ScannedFiles,
        request: CaptureRequest,
        outputFormat: ClipboardImageFormat,
        maximumAggregateSourceBytes: Int = ClipboardImageConversionPolicy.maximumAggregateSourceBytes
    ) async -> BatchCaptureResult {
        let imageItems = imageRepresentations(
            in: request.items,
            excluding: scannedFiles.excludedImageItemIndexes,
            preferredFormat: outputFormat
        )
        let filesByItemIndex = Dictionary(
            uniqueKeysWithValues: scannedFiles.files.map { ($0.itemIndex, $0) }
        )
        var outcomes: [ItemOutcome] = []
        outcomes.reserveCapacity(request.items.count)
        var remainingSourceBytes = remainingSourceBudget(
            maximum: maximumAggregateSourceBytes,
            materializedRepresentations: scannedFiles.materializedRepresentations
        )

        for itemIndex in request.items.indices {
            guard isCurrent(request) else { return .stale }
            if imageItems[itemIndex] == nil,
               let skipReason = scanSkipReason(for: itemIndex, in: scannedFiles) {
                outcomes.append(.skipped(skipReason, representation: nil, materializedByteCount: 0))
                continue
            }
            let file = filesByItemIndex[itemIndex]
            let imageItem = imageItems[itemIndex]
            guard file != nil || imageItem != nil else {
                outcomes.append(.ignored)
                continue
            }
            let maximumBytes = min(
                remainingSourceBytes,
                ClipboardImageConversionPolicy.maximumSourceBytes
            )
            let result = await captureItem(
                file: file,
                imageItem: imageItem,
                maximumBytes: maximumBytes,
                request: request,
                outputFormat: outputFormat
            )
            guard isCurrent(request) else { return .stale }
            switch result {
            case .stale:
                return .stale
            case let .outcome(outcome):
                remainingSourceBytes = max(
                    0,
                    remainingSourceBytes - materializedSourceByteCount(for: outcome)
                )
                outcomes.append(outcome)
            }
        }
        return .outcomes(outcomes)
    }

    static func remainingSourceBudget(
        maximum: Int,
        materializedRepresentations: [PasteboardSnapshot.MaterializedRepresentation]
    ) -> Int {
        materializedRepresentations.reduce(max(0, maximum)) {
            max(0, $0 - ($1.data?.count ?? 0))
        }
    }

    static func scanSkipReason(
        for itemIndex: Int,
        in scannedFiles: ClipboardImageConversionFileCapture.ScannedFiles
    ) -> ClipboardImageConversionSkipReason? {
        scannedFiles.skippedItemReasons[itemIndex]
    }

    static func materializedSourceByteCount(for outcome: ItemOutcome) -> Int {
        switch outcome {
        case let .image(_, byteCount, _):
            return byteCount
        case let .skipped(_, _, byteCount):
            return byteCount
        case .ignored:
            return 0
        }
    }

    static func captureItem(
        file: ClipboardImageConversionFileCapture.ScannedFile?,
        imageItem: TypedItem?,
        maximumBytes: Int,
        request: CaptureRequest,
        outputFormat: ClipboardImageFormat
    ) async -> ItemCaptureResult {
        if let file {
            switch await captureFile(
                file,
                imageItem: imageItem,
                maximumBytes: maximumBytes,
                request: request,
                outputFormat: outputFormat
            ) {
            case let .outcome(outcome):
                return .outcome(outcome)
            case .stale:
                return .stale
            case let .usePayload(materializedByteCount):
                return await capturePayload(
                    imageItem,
                    maximumBytes: max(0, maximumBytes - materializedByteCount),
                    request: request,
                    outputFormat: outputFormat,
                    alreadyMaterializedByteCount: materializedByteCount
                )
            }
        }
        return await capturePayload(
            imageItem,
            maximumBytes: maximumBytes,
            request: request,
            outputFormat: outputFormat
        )
    }

    static func captureFile(
        _ file: ClipboardImageConversionFileCapture.ScannedFile,
        imageItem: TypedItem?,
        maximumBytes: Int,
        request: CaptureRequest,
        outputFormat: ClipboardImageFormat
    ) async -> FileCaptureResult {
        let fileCaptureTask = Task.detached(priority: .userInitiated) {
            ClipboardImageConversionFileCapture.captureImageFile(
                file.url,
                maximumBytes: maximumBytes,
                outputFormat: outputFormat
            )
        }
        let fileCapture = await withTaskCancellationHandler(
            operation: { await fileCaptureTask.value },
            onCancel: { fileCaptureTask.cancel() }
        )
        guard isCurrent(request) else { return .stale }
        switch fileCapture {
        case let .image(data, matchesOutputFormat):
            return .outcome(
                .image(
                    ClipboardImageConversionImage(
                        source: .data(data),
                        preserveOriginalEncoding: matchesOutputFormat
                    ),
                    materializedByteCount: data.count,
                    representation: nil
                )
            )
        case let .nonImage(sourceByteCount):
            guard request.requireImageFileContents || imageItem == nil else {
                return .usePayload(materializedByteCount: sourceByteCount)
            }
            return .outcome(
                .skipped(
                    .invalidImage,
                    representation: nil,
                    materializedByteCount: sourceByteCount
                )
            )
        case .stale:
            return .stale
        case .tooLarge, .unavailable:
            guard request.requireImageFileContents || imageItem == nil else {
                return .usePayload(materializedByteCount: 0)
            }
            return .outcome(
                .skipped(
                    fileSkipReason(for: fileCapture),
                    representation: nil,
                    materializedByteCount: 0
                )
            )

        }
    }

    static func fileSkipReason(
        for result: ClipboardImageFileCaptureResult
    ) -> ClipboardImageConversionSkipReason {
        switch result {
        case .nonImage:
            return .invalidImage
        case .tooLarge:
            return .failed
        case .unavailable:
            return .unavailable
        default:
            preconditionFailure("Only failed file captures have a skip reason")
        }
    }

    static func capturePayload(
        _ imageItem: TypedItem?,
        maximumBytes: Int,
        request: CaptureRequest,
        outputFormat: ClipboardImageFormat,
        alreadyMaterializedByteCount: Int = 0
    ) async -> ItemCaptureResult {
        guard let imageItem, maximumBytes > 0 else {
            return .outcome(
                .skipped(
                    .failed,
                    representation: nil,
                    materializedByteCount: alreadyMaterializedByteCount
                )
            )
        }
        let readResult = await request.payloadReader.readData(
            from: imageItem.item,
            forType: imageItem.type,
            maximumBytes: maximumBytes
        )
        guard isCurrent(request) else { return .stale }
        switch readResult {
        case let .data(data):
            return await capturePayloadData(
                data,
                imageItem: imageItem,
                maximumBytes: maximumBytes,
                request: request,
                outputFormat: outputFormat,
                alreadyMaterializedByteCount: alreadyMaterializedByteCount
            )
        case .missing:
            return .outcome(
                payloadSkip(
                    .failed,
                    imageItem: imageItem,
                    materializedByteCount: alreadyMaterializedByteCount
                )
            )
        case let .tooLarge(byteCount):
            return .outcome(
                payloadSkip(
                    .failed,
                    imageItem: imageItem,
                    materializedByteCount: alreadyMaterializedByteCount + byteCount
                )
            )
        case .cancelled:
            return .stale
        case .timedOut, .failed, .unavailable:
            return .outcome(
                payloadSkip(
                    .unavailable,
                    imageItem: imageItem,
                    materializedByteCount: alreadyMaterializedByteCount
                )
            )
        }
    }

    static func capturePayloadData(
        _ data: Data,
        imageItem: TypedItem,
        maximumBytes: Int,
        request: CaptureRequest,
        outputFormat: ClipboardImageFormat,
        alreadyMaterializedByteCount: Int = 0
    ) async -> ItemCaptureResult {
        let materializedByteCount = alreadyMaterializedByteCount + data.count
        let representation = PasteboardSnapshot.MaterializedRepresentation(
            itemIndex: imageItem.itemIndex,
            type: imageItem.type,
            data: data
        )
        guard data.count <= maximumBytes else {
            return .outcome(
                .skipped(
                    .failed,
                    representation: representation,
                    materializedByteCount: materializedByteCount
                )
            )
        }
        let inspectionTask = Task.detached(priority: .userInitiated) {
            ClipboardImageConversionPasteboardCapture.matchesOutputFormat(
                for: data,
                outputFormat: outputFormat
            )
        }
        let matchesOutputFormat = await withTaskCancellationHandler(
            operation: { await inspectionTask.value },
            onCancel: { inspectionTask.cancel() }
        )
        guard isCurrent(request) else { return .stale }
        guard let matchesOutputFormat else {
            return .outcome(
                .skipped(
                    .invalidImage,
                    representation: representation,
                    materializedByteCount: materializedByteCount
                )
            )
        }
        return .outcome(
            .image(
                ClipboardImageConversionImage(
                    source: .data(data),
                    preserveOriginalEncoding: matchesOutputFormat
                        && UTType(imageItem.type.rawValue)?.conforms(to: outputFormat.uniformType) == true
                ),
                materializedByteCount: materializedByteCount,
                representation: representation
            )
        )
    }

    static func payloadSkip(
        _ reason: ClipboardImageConversionSkipReason,
        imageItem: TypedItem,
        materializedByteCount: Int = 0
    ) -> ItemOutcome {
        .skipped(
            reason,
            representation: .init(itemIndex: imageItem.itemIndex, type: imageItem.type, data: nil),
            materializedByteCount: materializedByteCount
        )
    }

    static func isCurrent(_ request: CaptureRequest) -> Bool {
        !Task.isCancelled && request.pasteboard.changeCount == request.sourceChangeCount
    }
}

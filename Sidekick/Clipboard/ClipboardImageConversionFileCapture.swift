import AppKit
import ImageIO
import UniformTypeIdentifiers

enum ClipboardImageFileCaptureResult: Sendable {
    case image(Data, matchesOutputFormat: Bool)
    case nonImage(sourceByteCount: Int)
    case tooLarge
    case unavailable
    case stale
}

@MainActor
enum ClipboardImageConversionFileCapture {
    struct ScannedFile {
        let itemIndex: Int
        let url: URL
    }

    struct ScannedFiles {
        let files: [ScannedFile]
        let materializedRepresentations: [PasteboardSnapshot.MaterializedRepresentation]
        let excludedImageItemIndexes: Set<Int>
        let skippedItemReasons: [Int: ClipboardImageConversionSkipReason]
    }

    enum ScanResult {
        case files(ScannedFiles)
        case terminal(ClipboardImageConversionCapture)
    }

    private struct ScanRequest {
        let pasteboard: any PasteboardAccess
        let items: [NSPasteboardItem]
        let sourceChangeCount: Int
        let fileURLReader: any PasteboardFileURLReading
        let requireImageFileContents: Bool
    }

    private enum FileItemResult {
        case file(URL, PasteboardSnapshot.MaterializedRepresentation, excluded: Bool)
        case ambiguous(URL, PasteboardSnapshot.MaterializedRepresentation)
        case representation(PasteboardSnapshot.MaterializedRepresentation, excluded: Bool)
        case skipped(
            PasteboardSnapshot.MaterializedRepresentation,
            reason: ClipboardImageConversionSkipReason,
            excludedImage: Bool
        )
        case terminal(ClipboardImageConversionCapture)
    }

    private enum ImageFileInspectionResult: Sendable {
        case image(Data, matchesOutputFormat: Bool)
        case failure(ClipboardImageFileCaptureResult)
    }

    static func scan(
        pasteboard: any PasteboardAccess,
        items: [NSPasteboardItem],
        sourceChangeCount: Int,
        fileURLReader: any PasteboardFileURLReading,
        requireImageFileContents: Bool
    ) async -> ScanResult {
        let request = ScanRequest(
            pasteboard: pasteboard,
            items: items,
            sourceChangeCount: sourceChangeCount,
            fileURLReader: fileURLReader,
            requireImageFileContents: requireImageFileContents
        )
        var accumulator = ScanAccumulator()

        for (itemIndex, item) in items.enumerated() {
            guard PasteboardTypePolicy.containsFileURL(
                in: item,
                maximumTypesPerItem: PasteboardSnapshotPolicy.maximumTypesPerItem
            ) else {
                continue
            }
            let result = await scanFileURL(item, itemIndex: itemIndex, request: request)
            if let terminal = accumulator.append(result) {
                return .terminal(terminal)
            }
        }
        return .files(accumulator.scannedFiles)
    }

    private struct ScanAccumulator {
        private var files: [ScannedFile] = []
        private var materializedRepresentations: [PasteboardSnapshot.MaterializedRepresentation] = []
        private var excludedImageItemIndexes = Set<Int>()
        private var skippedItemReasons: [Int: ClipboardImageConversionSkipReason] = [:]

        mutating func append(_ result: FileItemResult) -> ClipboardImageConversionCapture? {
            switch result {
            case let .file(url, representation, excluded):
                materializedRepresentations.append(representation)
                files.append(ScannedFile(itemIndex: representation.itemIndex, url: url))
                if excluded { excludedImageItemIndexes.insert(representation.itemIndex) }
            case let .ambiguous(url, representation):
                materializedRepresentations.append(representation)
                files.append(ScannedFile(itemIndex: representation.itemIndex, url: url))
            case let .representation(representation, excluded):
                materializedRepresentations.append(representation)
                if excluded { excludedImageItemIndexes.insert(representation.itemIndex) }
            case let .skipped(representation, reason, excludedImage):
                materializedRepresentations.append(representation)
                if excludedImage { excludedImageItemIndexes.insert(representation.itemIndex) }
                skippedItemReasons[representation.itemIndex] = reason
            case let .terminal(result):
                return result
            }
            return nil
        }

        var scannedFiles: ScannedFiles {
            ScannedFiles(
                files: files,
                materializedRepresentations: materializedRepresentations,
                excludedImageItemIndexes: excludedImageItemIndexes,
                skippedItemReasons: skippedItemReasons
            )
        }
    }

    private static func scanFileURL(
        _ item: NSPasteboardItem,
        itemIndex: Int,
        request: ScanRequest
    ) async -> FileItemResult {
        let readResult = await request.fileURLReader.readFileURLData(
            from: item,
            maximumBytes: PasteboardSnapshot.maximumFileURLBytes,
            timeout: PasteboardSnapshot.maximumFileURLReadDuration
        )
        guard !Task.isCancelled,
              request.pasteboard.changeCount == request.sourceChangeCount else {
            return .terminal(.stale)
        }
        switch readResult {
        case let .data(data):
            return await scanFileURLData(data, itemIndex: itemIndex, request: request)
        case .missing:
            return missingFileURLResult(itemIndex: itemIndex, request: request)
        case .tooLarge:
            return .skipped(
                fileURLRepresentation(itemIndex),
                reason: .failed,
                excludedImage: false
            )
        case .timedOut:
            guard !request.requireImageFileContents,
                  request.items.contains(where: { item in
                      item.types.contains { PasteboardTypePolicy.isImage($0) }
                  }) else {
                return .terminal(.stale)
            }
            return .skipped(
                fileURLRepresentation(itemIndex),
                reason: .unavailable,
                excludedImage: false
            )
        case .cancelled:
            return .terminal(.stale)
        case .unavailable:
            return .skipped(
                fileURLRepresentation(itemIndex),
                reason: .unavailable,
                excludedImage: false
            )
        case .failed:
            return .skipped(
                fileURLRepresentation(itemIndex),
                reason: .failed,
                excludedImage: false
            )
        }
    }

    private static func fileURLRepresentation(
        _ itemIndex: Int,
        data: Data? = nil
    ) -> PasteboardSnapshot.MaterializedRepresentation {
        PasteboardSnapshot.MaterializedRepresentation(
            itemIndex: itemIndex,
            type: .fileURL,
            data: data
        )
    }

    private static func missingFileURLResult(
        itemIndex: Int,
        request: ScanRequest
    ) -> FileItemResult {
        let representation = fileURLRepresentation(itemIndex)
        return request.requireImageFileContents
            ? .skipped(representation, reason: .unavailable, excludedImage: false)
            : .representation(representation, excluded: false)
    }

    private static func scanFileURLData(
        _ data: Data,
        itemIndex: Int,
        request: ScanRequest
    ) async -> FileItemResult {
        guard !Task.isCancelled,
              request.pasteboard.changeCount == request.sourceChangeCount else {
            return .terminal(.stale)
        }
        let representation = fileURLRepresentation(itemIndex, data: data)
        let isDirectory = await isDirectoryFileURL(data)
        guard !Task.isCancelled,
              request.pasteboard.changeCount == request.sourceChangeCount else {
            return .terminal(.stale)
        }
        if isDirectory {
            return .representation(representation, excluded: true)
        }
        guard let url = PasteboardTypePolicy.url(from: data, localOnly: true) else {
            return request.requireImageFileContents
                ? .skipped(representation, reason: .unavailable, excludedImage: false)
                : .representation(representation, excluded: false)
        }
        if request.requireImageFileContents {
            return .file(url, representation, excluded: true)
        }
        if PasteboardTypePolicy.isImage(url: url) {
            return .file(url, representation, excluded: false)
        }
        if UTType(filenameExtension: url.pathExtension) == nil {
            return .ambiguous(url, representation)
        }
        return .representation(representation, excluded: false)
    }

    private static func isDirectoryFileURL(_ data: Data) async -> Bool {
        guard let url = PasteboardTypePolicy.url(from: data, localOnly: true) else { return false }
        if url.hasDirectoryPath { return true }
        return await isDirectory(url)
    }

    nonisolated private static func isDirectory(_ url: URL) async -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    nonisolated static func captureImageFile(
        _ fileURL: URL,
        maximumBytes: Int,
        outputFormat: ClipboardImageFormat
    ) -> ClipboardImageFileCaptureResult {
        switch inspectImageFile(fileURL, maximumBytes: maximumBytes, outputFormat: outputFormat) {
        case let .image(data, matchesOutputFormat):
            return .image(data, matchesOutputFormat: matchesOutputFormat)
        case let .failure(result):
            return result
        }
    }

    nonisolated private static func inspectImageFile(
        _ fileURL: URL,
        maximumBytes: Int,
        outputFormat: ClipboardImageFormat
    ) -> ImageFileInspectionResult {
        do {
            let data = try ClipboardImageConversionFileService.sourceData(
                fileURL,
                maximumBytes: maximumBytes,
                isCancelled: { Task.isCancelled }
            )
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetCount(source) > 0,
                  let sourceType = CGImageSourceGetType(source) as String?,
                  let contentType = UTType(sourceType),
                  contentType.conforms(to: .image) else {
                return .failure(.nonImage(sourceByteCount: data.count))
            }
            return .image(data, matchesOutputFormat: contentType.conforms(to: outputFormat.uniformType))
        } catch is CancellationError {
            return .failure(.stale)
        } catch let error as ClipboardImageConversionError {
            switch error {
            case .invalidImage: return .failure(.nonImage(sourceByteCount: 0))
            case .tooLarge: return .failure(.tooLarge)
            case .cannotEncode, .cannotWrite, .cannotCreateFilename: return .failure(.unavailable)
            }
        } catch {
            return .failure(.unavailable)
        }
    }
}

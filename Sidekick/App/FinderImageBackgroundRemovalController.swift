import BEN3Kit
import Dispatch
import Foundation
import OSLog

struct FinderImageBackgroundRemovalBatchResult: Sendable, Equatable {
    let succeededCount: Int
    let failedCount: Int
}

@MainActor
final class FinderImageBackgroundRemovalController {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.lycaennaa.sidekick",
        category: "FinderBackgroundRemovalController"
    )

    enum FeedbackKind: Equatable {
        case started
        case progress
        case finished
    }

    typealias StatusHandler = @MainActor (String, String?, FeedbackKind) -> Void
    typealias ProgressHandler = FinderImageBackgroundRemovalProcessor.ProgressHandler
    typealias Processor = @Sendable ([URL], URL?, @escaping ProgressHandler) async throws -> FinderImageBackgroundRemovalBatchResult
    nonisolated static let defaultProcessor: Processor = { imageURLs, modelURL, progressHandler in
        try await FinderImageBackgroundRemovalProcessor.process(
            imageURLs,
            modelURL,
            progressHandler: progressHandler
        )
    }

    private let statusHandler: StatusHandler
    private let processor: Processor
    private let modelURLProvider: @MainActor () -> URL?
    private var activeRequestID: UUID?
    private var lastDownloadMarker: String?
    private var activeProcessingTask: Task<Void, Never>?
    var taskForTermination: Task<Void, Never>? { activeProcessingTask }

    private let requestDirectoryURL: URL?

    init(
        statusHandler: @escaping StatusHandler,
        modelURLProvider: @escaping @MainActor () -> URL?,
        processor: @escaping Processor = FinderImageBackgroundRemovalController.defaultProcessor,
        requestDirectoryURL: URL? = nil
    ) {
        self.statusHandler = statusHandler
        self.modelURLProvider = modelURLProvider
        self.processor = processor
        self.requestDirectoryURL = requestDirectoryURL
    }

    func handle(_ requestURLs: [URL]) {
        Self.logger.info("Received \(requestURLs.count, privacy: .public) background-removal URL(s)")
        let requests = requestURLs.compactMap {
            FinderImageBackgroundRemovalRequestURL.request(
                from: $0,
                requestDirectoryURL: requestDirectoryURL
            )
        }
        guard !requests.isEmpty else {
            Self.logger.error("No valid image requests were found in the Finder URL(s)")
            return
        }
        if requests.count != requestURLs.count {
            Self.logger.error("Some Finder URL(s) could not be parsed as image requests")
        }

        var seenPaths = Set<String>()
        let imageURLs = requests
            .flatMap(\.imageURLs)
            .filter { seenPaths.insert($0.path).inserted }
        guard !imageURLs.isEmpty else {
            Self.logger.error("Parsed Finder requests contained no unique image paths")
            return
        }
        guard activeRequestID == nil else {
            Self.logger.error("Rejected a new request because another background-removal batch is running")
            statusHandler(
                "Background removal is already running",
                imageURLs.count == 1 ? imageURLs[0].lastPathComponent : "\(imageURLs.count) images",
                .progress
            )
            return
        }

        let requestID = UUID()
        activeRequestID = requestID
        lastDownloadMarker = nil
        let modelURL = modelURLProvider()
        if let modelURL {
            Self.logger.info("Using Settings-selected BEN3 model \(modelURL.lastPathComponent, privacy: .private)")
        } else {
            Self.logger.info("No existing BEN3 model is selected in Settings; using automatic model resolution")
        }
        Self.logger.info("Starting batch for \(imageURLs.count, privacy: .public) image(s)")
        statusHandler(
            "Starting background removal",
            imageURLs.count == 1 ? imageURLs[0].lastPathComponent : "\(imageURLs.count) images",
            .started
        )

        activeProcessingTask = Task { @MainActor [self] in
            defer {
                if activeRequestID == requestID {
                    activeRequestID = nil
                    activeProcessingTask = nil
                }
            }
            let progressHandler: ProgressHandler = { [self] progress in
                Task { @MainActor [self] in
                    guard activeRequestID == requestID else { return }
                    reportProgress(progress)
                }
            }
            do {
                let result = try await processor(imageURLs, modelURL, progressHandler)
                guard activeRequestID == requestID else { return }
                Self.logger.info(
                    "Batch finished: succeeded=\(result.succeededCount, privacy: .public), failed=\(result.failedCount, privacy: .public)"
                )
                if result.failedCount == 0 {
                    let savedImages = result.succeededCount == 1
                        ? "1 image saved"
                        : "\(result.succeededCount) images saved"
                    statusHandler(
                        result.succeededCount == 1 ? "Background removed" : "Backgrounds removed",
                        savedImages,
                        .finished
                    )
                } else if result.succeededCount == 0 {
                    statusHandler("Could not remove backgrounds", "\(result.failedCount) images failed", .finished)
                } else {
                    statusHandler(
                        "Background removal finished",
                        "\(result.succeededCount) of \(imageURLs.count) images saved",
                        .finished
                    )
                }
            } catch {
                guard activeRequestID == requestID else { return }
                Self.logger.error("Background-removal batch failed: \(error.localizedDescription, privacy: .private)")
                statusHandler("Could not remove backgrounds", error.localizedDescription, .finished)
            }
        }
    }

    private func reportProgress(_ progress: FinderImageBackgroundRemovalProcessor.Progress) {
        switch progress {
        case .preparingModel:
            statusHandler("Preparing BEN3 model", nil, .progress)
        case .downloadingModel(let downloadProgress):
            let percent = downloadProgress.fractionCompleted.map { Int($0 * 100) }
            let marker = percent.map { "percent-\($0)" }
                ?? "bytes-\(downloadProgress.bytesReceived / 5_000_000)"
            guard marker != lastDownloadMarker else { return }
            lastDownloadMarker = marker

            let received = ByteCountFormatter.string(
                fromByteCount: downloadProgress.bytesReceived,
                countStyle: .file
            )
            let footer: String
            if let totalBytes = downloadProgress.totalBytes {
                let total = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
                footer = percent.map { "\(received) of \(total) · \($0)%" } ?? "\(received) of \(total)"
            } else {
                footer = "\(received) downloaded"
            }
            statusHandler("Downloading BEN3 model", footer, .progress)
        case .loadingModel(let modelName):
            statusHandler("Loading BEN3 model", modelName, .progress)
        case .processingImage(let index, let total, let fileName):
            let title = total == 1 ? "Removing background" : "Removing background \(index) of \(total)"
            statusHandler(title, fileName, .progress)
        }
    }
}

enum FinderImageBackgroundRemovalProcessor {
    nonisolated private static let logger = Logger(
        subsystem: "com.lycaennaa.sidekick",
        category: "FinderBackgroundRemovalProcessor"
    )

    typealias ProgressHandler = @Sendable (Progress) -> Void

    enum Progress: Sendable {
        case preparingModel
        case downloadingModel(BEN3ModelStore.DownloadProgress)
        case loadingModel(String)
        case processingImage(index: Int, total: Int, fileName: String)
    }

    enum ProcessingError: LocalizedError {
        case modelIsNotARegularBEN3File

        var errorDescription: String? {
            switch self {
            case .modelIsNotARegularBEN3File:
                "The selected model is not a regular .ben3 file. Choose a valid model in Settings."
            }
        }
    }

    nonisolated static func process(
        _ inputURLs: [URL],
        _ modelURL: URL?,
        progressHandler: @escaping ProgressHandler
    ) async throws -> FinderImageBackgroundRemovalBatchResult {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<FinderImageBackgroundRemovalBatchResult, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(
                        returning: try processSynchronously(
                            inputURLs,
                            modelURL: modelURL,
                            progressHandler: progressHandler
                        )
                    )
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    nonisolated static func isRegularBEN3ModelFile(_ url: URL) -> Bool {
        guard url.isFileURL,
              url.pathExtension.caseInsensitiveCompare("ben3") == .orderedSame,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey]) else {
            return false
        }
        return values.isRegularFile == true
    }

    nonisolated private static func processSynchronously(
        _ inputURLs: [URL],
        modelURL: URL?,
        progressHandler: @escaping ProgressHandler
    ) throws -> FinderImageBackgroundRemovalBatchResult {
        Self.logger.info("Processor began with \(inputURLs.count, privacy: .public) selected image(s)")
        let validImageURLs = inputURLs.filter(FinderImageBackgroundRemovalOutput.isRegularImageFile)
        var failedCount = inputURLs.count - validImageURLs.count
        if failedCount > 0 {
            Self.logger.error("\(failedCount, privacy: .public) selected item(s) are no longer regular image files")
        }
        guard !validImageURLs.isEmpty else {
            Self.logger.error("No selected inputs remained valid image files")
            return FinderImageBackgroundRemovalBatchResult(succeededCount: 0, failedCount: failedCount)
        }

        let resolvedModelURL: URL
        let hasSecurityScopedModelAccess: Bool
        if let modelURL {
            Self.logger.info("Validating Settings-selected model \(modelURL.lastPathComponent, privacy: .private)")
            guard isRegularBEN3ModelFile(modelURL) else {
                Self.logger.error("The Settings-selected model failed .ben3 regular-file validation")
                throw ProcessingError.modelIsNotARegularBEN3File
            }
            hasSecurityScopedModelAccess = modelURL.startAccessingSecurityScopedResource()
            Self.logger.info("Security-scoped model access started=\(hasSecurityScopedModelAccess, privacy: .public)")
            resolvedModelURL = modelURL
        } else {
            hasSecurityScopedModelAccess = false
            Self.logger.info("Resolving the automatic BEN3 model")
            progressHandler(.preparingModel)
            resolvedModelURL = try BEN3ModelStore.resolveModelURL(
                precision: .fp16,
                progressHandler: { progressHandler(.downloadingModel($0)) }
            )
            Self.logger.info("Automatic model resolved: \(resolvedModelURL.lastPathComponent, privacy: .private)")
        }
        defer {
            if hasSecurityScopedModelAccess {
                modelURL?.stopAccessingSecurityScopedResource()
                Self.logger.info("Security-scoped model access stopped")
            }
        }

        Self.logger.info("Loading BEN3 model \(resolvedModelURL.lastPathComponent, privacy: .private)")
        progressHandler(.loadingModel(resolvedModelURL.lastPathComponent))
        let engine = try BEN3Engine(checkpointURL: resolvedModelURL, precision: .fp16)
        Self.logger.info("BEN3 model loaded; beginning image inference")

        var succeededCount = 0
        for (index, inputURL) in validImageURLs.enumerated() {
            Self.logger.info(
                "Processing image \(index + 1, privacy: .public) of \(validImageURLs.count, privacy: .public): \(inputURL.lastPathComponent, privacy: .private)"
            )
            progressHandler(.processingImage(
                index: index + 1,
                total: validImageURLs.count,
                fileName: inputURL.lastPathComponent
            ))
            do {
                let temporaryURL = inputURL.deletingLastPathComponent()
                    .appendingPathComponent(".sidekick-background-removal-\(UUID().uuidString).png")
                defer { try? FileManager.default.removeItem(at: temporaryURL) }
                _ = try engine.process(
                    inputPath: inputURL.path,
                    outputPath: temporaryURL.path,
                    mode: .cutout(background: nil, decontaminate: true)
                )
                let savedURL = try FinderImageBackgroundRemovalOutput.commitTemporaryOutput(
                    at: temporaryURL,
                    for: inputURL
                )
                succeededCount += 1
                Self.logger.info("Output committed: \(savedURL.lastPathComponent, privacy: .private)")
            } catch {
                failedCount += 1
                Self.logger.error("Image processing or output save failed")
                Self.logger.error("Failed image: \(inputURL.lastPathComponent, privacy: .private)")
                Self.logger.error("Failure reason: \(error.localizedDescription, privacy: .private)")
            }
        }
        Self.logger.info(
            "Processor completed: succeeded=\(succeededCount, privacy: .public), failed=\(failedCount, privacy: .public)"
        )
        return FinderImageBackgroundRemovalBatchResult(
            succeededCount: succeededCount,
            failedCount: failedCount
        )
    }
}

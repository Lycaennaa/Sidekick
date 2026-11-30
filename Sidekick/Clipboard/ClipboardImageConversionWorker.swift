import Foundation

nonisolated final class ClipboardImageConversionWorker: Sendable {
    enum Result: Sendable {
        case success([URL], skippedImageCount: Int)
        case failure(ClipboardImageConversionFailure)
        case cancelled
    }

    private enum ConversionResult: Sendable {
        case success([URL], skippedImageCount: Int, generatedURLs: [URL], discardedURLs: [URL])
        case failure(ClipboardImageConversionFailure, generatedURLs: [URL])
        case cancelled(generatedURLs: [URL])
    }

    typealias Completion = @MainActor @Sendable (Result) -> Void
    typealias Cleanup = @MainActor @Sendable (URL) -> Void
    typealias Convert = @Sendable (
        ClipboardImageConversionImage,
        URL,
        ClipboardImageFormat,
        Double,
        @Sendable () -> Bool
    ) throws -> URL
    private struct Work: Sendable {
        let images: [ClipboardImageConversionImage]
        let skippedImageCount: Int
        let outputDirectory: URL
        let format: ClipboardImageFormat
        let quality: Double
        let cleanup: Cleanup
        let completion: Completion
    }
    private enum ImageResult {
        case converted(URL, byteCount: Int)
        case discarded(URL, ClipboardImageConversionFailure)
        case failed(ClipboardImageConversionFailure)
        case cancelled(URL?)
    }

    private struct BatchProgress {
        var successfulURLs: [URL] = []
        var generatedURLs: [URL] = []
        var discardedURLs: [URL] = []
        var skippedCount: Int
        var totalOutputBytes = 0
        var firstFailure: ClipboardImageConversionFailure?

        mutating func record(_ result: ImageResult) -> Bool {
            switch result {
            case let .converted(url, byteCount):
                generatedURLs.append(url)
                let remainingAggregateBytes = PasteboardSnapshotPolicy.maximumBytes - totalOutputBytes
                guard byteCount <= ClipboardImageConversionPolicy.maximumOutputBytes,
                      byteCount <= remainingAggregateBytes else {
                    discardedURLs.append(url)
                    skippedCount += 1
                    firstFailure = firstFailure ?? .conversion(.tooLarge)
                    return true
                }
                successfulURLs.append(url)
                totalOutputBytes += byteCount
            case let .discarded(url, failure):
                generatedURLs.append(url)
                discardedURLs.append(url)
                skippedCount += 1
                firstFailure = firstFailure ?? failure
            case let .failed(failure):
                skippedCount += 1
                firstFailure = firstFailure ?? failure
            case let .cancelled(url):
                if let url {
                    generatedURLs.append(url)
                }
                return false
            }
            return true
        }

        func result() -> ConversionResult {
            guard !successfulURLs.isEmpty else {
                return .failure(firstFailure ?? .conversion(.invalidImage), generatedURLs: generatedURLs)
            }
            return .success(
                successfulURLs,
                skippedImageCount: skippedCount,
                generatedURLs: generatedURLs,
                discardedURLs: discardedURLs
            )
        }
    }

    private let coordinator: ClipboardBackgroundWorkCoordinator<Work, ConversionResult>
    private let convert: Convert

    init(
        convert: @escaping Convert = { image, outputDirectory, format, quality, isCancelled in
            try ClipboardImageConversionTranscoder.convert(
                image,
                outputDirectory: outputDirectory,
                format: format,
                quality: quality,
                isCancelled: isCancelled
            )
        }
    ) {
        self.convert = convert
        coordinator = ClipboardBackgroundWorkCoordinator(
            label: "com.lycaennaa.sidekick.clipboard-image-conversion"
        )
    }

    convenience init(
        convert: @escaping @Sendable (ClipboardImageSource, URL) throws -> URL
    ) {
        self.init(convert: { image, outputDirectory, _, _, _ in
            try convert(image.source, outputDirectory)
        })
    }

    func enqueue(
        images: [ClipboardImageConversionImage],
        skippedImageCount: Int = 0,
        outputDirectory: URL,
        format: ClipboardImageFormat = .webP,
        quality: Double = ClipboardImageConversionPolicy.quality,
        cleanup: @escaping Cleanup,
        completion: @escaping Completion
    ) {
        let work = Work(
            images: images,
            skippedImageCount: skippedImageCount,
            outputDirectory: outputDirectory,
            format: format,
            quality: quality,
            cleanup: cleanup,
            completion: completion
        )
        coordinator.enqueue(
            work,
            operation: { [convert] work, isCancelled in
                Self.convertBatch(work: work, convert: convert, isCancelled: isCancelled)
            },
            onResult: { work, result in
                switch result {
                case let .success(urls, skippedImageCount, _, discardedURLs):
                    discardedURLs.forEach(work.cleanup)
                    work.completion(.success(urls, skippedImageCount: skippedImageCount))
                case let .failure(failure, generatedURLs):
                    generatedURLs.forEach(work.cleanup)
                    work.completion(.failure(failure))
                case let .cancelled(generatedURLs):
                    generatedURLs.forEach(work.cleanup)
                    work.completion(.cancelled)
                }
            },
            onCancelled: { work in
                work.completion(.cancelled)
            },
            onDiscarded: { work, result in
                Self.generatedURLs(in: result).forEach(work.cleanup)
            }
        )
    }

    private static func convertBatch(
        work: Work,
        convert: Convert,
        isCancelled: @Sendable () -> Bool
    ) -> ConversionResult {
        var progress = BatchProgress(skippedCount: work.skippedImageCount)
        for image in work.images {
            let result = convertImage(
                image,
                work: work,
                convert: convert,
                isCancelled: isCancelled
            )
            guard progress.record(result) else {
                return .cancelled(generatedURLs: progress.generatedURLs)
            }
        }
        return progress.result()
    }

    private static func convertImage(
        _ image: ClipboardImageConversionImage,
        work: Work,
        convert: Convert,
        isCancelled: @Sendable () -> Bool
    ) -> ImageResult {
        guard !isCancelled() else { return .cancelled(nil) }
        do {
            let cancellationCheck = isCancelled
            let url = try convert(image, work.outputDirectory, work.format, work.quality, cancellationCheck)
            guard !isCancelled() else { return .cancelled(url) }
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = attributes[.size] as? NSNumber else {
                return .discarded(url, .conversion(.cannotWrite))
            }
            return .converted(url, byteCount: size.intValue)
        } catch is CancellationError {
            return .cancelled(nil)
        } catch {
            return .failed(Self.failure(for: error))
        }
    }

    private static func generatedURLs(in result: ConversionResult) -> [URL] {
        switch result {
        case let .success(_, _, generatedURLs, _),
             let .failure(_, generatedURLs),
             let .cancelled(generatedURLs):
            return generatedURLs
        }
    }
    private static func failure(for error: any Error) -> ClipboardImageConversionFailure {
        if let conversionError = error as? ClipboardImageConversionError {
            return .conversion(conversionError)
        }

        let description = error.localizedDescription
        return .unexpected(description.isEmpty ? String(describing: error) : description)
    }

    func cancelAll() {
        coordinator.cancelAll()
    }
}

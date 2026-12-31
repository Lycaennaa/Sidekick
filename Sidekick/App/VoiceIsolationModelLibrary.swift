import Foundation
import VoiceIsolatorMetal

/// `.wvi` weight blob Sidekick can load.
enum VoiceIsolationModelLibrary {
    nonisolated     static let ggufFilename = "voice-isolator-realtime-f32.gguf"

    /// Official GGUF conversion of the Inworld Voice Isolator realtime model.
    nonisolated     static let ggufURLString = "https://huggingface.co/Etherll/voice-isolator-GGUF/resolve/main/voice-isolator-realtime-f32.gguf"

    /// Expected exact byte length of the official GGUF checkpoint.
    nonisolated     static let ggufByteCount: Int64 = 232_808_896

    enum VoiceIsolationModelError: LocalizedError {
        case invalidDownloadURL
        case downloadFailed(String)
        case sizeMismatch(expected: Int64, actual: Int64)
        case conversionFailed(String)

        var errorDescription: String? {
            switch self {
            case .invalidDownloadURL:
                "The voice isolation model download URL is invalid."
            case .downloadFailed(let detail):
                "Could not download the voice isolation model: \(detail)"
            case .sizeMismatch(let expected, let actual):
                "The downloaded voice isolation model is \(actual) bytes, expected \(expected). Delete it and try again."
            case .conversionFailed(let detail):
                "Could not convert the downloaded voice isolation model: \(detail)"
            }
        }
    }
    /// Returns `url` when it is a complete GGUF checkpoint (exact byte
    /// count), so a download interrupted after the transfer can resume
    /// straight into conversion instead of re-fetching 232 MB.
    nonisolated     static func completeGGUF(at url: URL) -> URL? {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber),
              size.int64Value == ggufByteCount else {
            return nil
        }
        return url
    }

    /// Downloads the GGUF checkpoint to `destination` via a delegate-driven
    /// `URLSession`, reporting progress as bytes arrive. The delegate
    /// accumulates into a shared `DownloadTaskState` and forwards to the
    /// handler from `URLSession/downloadTask`; the final check moves the
    /// temp file into place.
    nonisolated     static func downloadGGUF(
        to destination: URL,
        progressHandler: (@Sendable (MLModelLibrary.DownloadProgress) -> Void)? = nil,
        control: ModelDownloadControl? = nil
    ) async throws -> URL {
        guard let ggufURL = URL(string: ggufURLString),
              ggufURL.scheme?.lowercased() == "https" else {
            throw VoiceIsolationModelError.invalidDownloadURL
        }
        let state = DownloadTaskState(progressHandler: progressHandler)
        let session = URLSession(
            configuration: .default,
            delegate: state,
            delegateQueue: nil
        )
        defer { session.invalidateAndCancel() }
        let task = session.downloadTask(with: ggufURL)
        if let control { await control.attach(task: task) }
        task.resume()
        let (temporaryURL, response) = try await state.awaitCompletion()
        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode) else {
            try? FileManager.default.removeItem(at: temporaryURL)
            throw VoiceIsolationModelError.downloadFailed("Unexpected HTTP response.")
        }
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: temporaryURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        if fileSize != ggufByteCount {
            try? FileManager.default.removeItem(at: temporaryURL)
            throw VoiceIsolationModelError.sizeMismatch(expected: ggufByteCount, actual: fileSize)
        }
        if let control {
            if !(await control.isActive) {
                try? FileManager.default.removeItem(at: temporaryURL)
                throw VoiceIsolationModelError.downloadFailed("Download stopped.")
            }
        }
        try FileManager.default.moveItem(at: temporaryURL, to: destination)
        return destination
    }

    /// Delegate for the GGUF download task.
    ///
    /// Invariant: `progressHandler` is immutable; all mutable state
    /// (`bytesReceived`, `totalBytes`) is guarded by `lock`, which is the
    /// only synchronization boundary. Delegate callbacks arrive on the
    /// session's delegate queue, so no other isolation is needed. The
    /// handler is invoked outside the lock to avoid re-entrancy.
    /// Lock-guarded byte counters for a single download.
    ///
    /// Invariant: all mutable state lives behind `lock`; `update` is the
    /// only access path. Delegate callbacks arrive on the session's
    /// delegate queue, so no other isolation is needed.
    /// Lock-guarded byte counters for a single download.
    ///
    /// All mutable state lives behind `lock`; `update` is the only access
    /// path. The class is `Sendable` only in the sense that the lock is
    /// the single synchronization boundary: the handler is immutable and
    /// `lock` guards every read/write of the counters.
    nonisolated private final class DownloadCounters: @unchecked Sendable {
        private let lock = NSLock()
        private var bytesReceived: Int64 = 0
        private var totalBytes: Int64?

        /// Records the latest byte counts and returns the progress report.
        func update(bytesReceived: Int64, totalBytes: Int64?) -> MLModelLibrary.DownloadProgress {
            lock.withLock {
                self.bytesReceived = bytesReceived
                self.totalBytes = totalBytes
                return MLModelLibrary.DownloadProgress(
                    phase: .downloading,
                    bytesReceived: bytesReceived,
                    totalBytes: totalBytes
                )
            }
        }
    }

    private final class DownloadTaskState: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let progressHandler: (@Sendable (MLModelLibrary.DownloadProgress) -> Void)?
        private let counters = DownloadCounters()
        private let completionLock = NSLock()
        private var completion: CheckedContinuation<(URL, URLResponse), Error>?
        private var pendingResult: Result<(URL, URLResponse), Error>?
        private var hasCompleted = false

        init(progressHandler: (@Sendable (MLModelLibrary.DownloadProgress) -> Void)?) {
            self.progressHandler = progressHandler
        }

        /// Awaits the download task's completion. Must be called after the
        /// task is resumed; the delegate resumes the continuation.
        func awaitCompletion() async throws -> (URL, URLResponse) {
            try await withCheckedThrowingContinuation { continuation in
                let pendingResult: Result<(URL, URLResponse), Error>? = completionLock.withLock {
                    if hasCompleted {
                        defer { self.pendingResult = nil }
                        return self.pendingResult
                    }
                    self.completion = continuation
                    return nil
                }
                if let pendingResult {
                    continuation.resume(with: pendingResult)
                }
            }
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            let progress = counters.update(
                bytesReceived: totalBytesWritten,
                totalBytes: totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
            )
            progressHandler?(progress)
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {
            finish(.success((location, downloadTask.response ?? URLResponse())))
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            didCompleteWithError error: Error?
        ) {
            if let error {
                finish(.failure(error))
            }
        }
        private func finish(_ result: Result<(URL, URLResponse), Error>) {
            let continuation = completionLock.withLock {
                () -> CheckedContinuation<(URL, URLResponse), Error>? in
                guard !hasCompleted else { return nil }
                hasCompleted = true
                guard let completion else {
                    pendingResult = result
                    return nil
                }
                self.completion = nil
                return completion
            }
            continuation?.resume(with: result)
        }

    }

    /// Converts a downloaded GGUF checkpoint into a `.wvi` weight blob at the given precision.
    nonisolated     static func convertGGUF(_ ggufURL: URL, to wviURL: URL, precision: WeightPrecision) throws {
        do {
            _ = try WeightPacker.convert(ggufURL: ggufURL, to: wviURL, precision: precision)
        } catch {
            throw VoiceIsolationModelError.conversionFailed(error.localizedDescription)
        }
    }
}

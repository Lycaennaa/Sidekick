import Foundation

/// Error shared by model downloads: the user stopped the download
/// before it finished. BEN3's synchronous downloader cannot be
/// interrupted mid-transfer, so its stop takes effect when the
/// transfer returns; the GGUF download throws the same error from
/// its post-transfer check.
enum ModelDownloadError: LocalizedError {
    case stopped

    var errorDescription: String? { "Download stopped." }
}

/// Handle to a single in-flight model download, used by the Settings view
/// for pause/resume/stop and by the app delegate to stop downloads at quit.
///
/// Invariant: every state transition is serialized on the actor, so
/// pause/resume/stop/markFinished cannot interleave. The underlying
/// `URLSessionDownloadTask` (when present) is touched only inside
/// `attach`/`pause`/`resume`/`stop`, and the actor guarantees at most one
/// of those runs at a time. State lives only in `state` and `task`.
///
/// Pause is only meaningful while bytes are being transferred. Once the
/// transfer finishes, the remaining work (BEN3 repack, voice-isolation
/// conversion) runs synchronously off the main actor and cannot be
/// interrupted; pause/stop during that phase are no-ops.

actor ModelDownloadControl {
    enum State: Equatable, Sendable {
        case running
        case paused
        case finished
        case stopped
    }

    private var state: State = .running
    private var task: URLSessionDownloadTask?

    /// Whether the download is currently paused.
    var isPaused: Bool { state == .paused }

    /// Whether the download is still in flight.
    var isActive: Bool { state == .running || state == .paused }

    /// Attaches the underlying `URLSessionDownloadTask` for pause/stop.
    func attach(task: URLSessionDownloadTask) {
        guard state == .running || state == .paused else { return }
        self.task = task
    }

    /// Marks the download finished. Called from the completion path.
    func markFinished() {
        if state == .running || state == .paused { state = .finished }
    }

    /// Pauses the transfer, keeping the partial file for resume. No-op
    /// once finished or stopped.
    func pause() {
        guard state == .running, let task else { return }
        state = .paused
        task.suspend()
    }

    /// Resumes a paused transfer from where it stopped.
    func resume() {
        guard state == .paused, let task else { return }
        state = .running
        task.resume()
    }

    /// Stops the download and discards its partial file. The underlying
    /// task is cancelled here; the caller deletes any staging file.
    func stop() {
        guard state == .running || state == .paused else { return }
        state = .stopped
        let task = self.task
        self.task = nil
        task?.cancel()
    }
}


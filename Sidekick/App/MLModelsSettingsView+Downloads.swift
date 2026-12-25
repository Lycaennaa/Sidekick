import AppKit

extension MLModelsSettingsView {
    /// Pauses or resumes the in-flight download for the given row.
    private func togglePause(_ control: ModelDownloadControl?, pauseButton: NSButton?) {
        guard let control, let pauseButton else { return }
        Task { @MainActor [weak self] in
            if await control.isPaused {
                await control.resume()
                pauseButton.title = "Pause"
            } else {
                await control.pause()
                pauseButton.title = "Resume"
            }
            self?.refreshPauseButtonState(control: control, pauseButton: pauseButton)
        }
    }

    @objc func toggleBEN3Pause() {
        togglePause(ben3DownloadControl, pauseButton: ben3PauseButton)
    }

    @objc func toggleVoiceIsolationPause() {
        togglePause(voiceIsolationDownloadControl, pauseButton: voiceIsolationPauseButton)
    }

    @objc func stopBEN3Download() {
        stopDownload(ben3DownloadControl, statusLabel: ben3StatusLabel)
    }

    @objc func stopVoiceIsolationDownload() {
        stopDownload(voiceIsolationDownloadControl, statusLabel: voiceIsolationStatusLabel)
    }

    private func stopDownload(_ control: ModelDownloadControl?, statusLabel: NSTextField?) {
        guard let control else { return }
        Task { @MainActor [weak self] in
            await control.stop()
            if let statusLabel {
                statusLabel.stringValue = "Download stopped."
            }
            // Clear only this row's handle; the other row may still be
            // downloading independently.
            if self?.ben3DownloadControl === control {
                self?.ben3DownloadControl = nil
                self?.setDownloadControlsVisible(false, pause: self?.ben3PauseButton, stop: self?.ben3StopButton)
            }
            if self?.voiceIsolationDownloadControl === control {
                self?.voiceIsolationDownloadControl = nil
                self?.setDownloadControlsVisible(false, pause: self?.voiceIsolationPauseButton, stop: self?.voiceIsolationStopButton)
            }
        }
    }

    /// Stops any in-flight downloads. Called from `applicationWillTerminate`
    /// so quitting never leaves a partial model or staging file behind.
    func stopActiveDownloads() {
        for control in [ben3DownloadControl, voiceIsolationDownloadControl] {
            guard let control else { continue }
            Task { await control.stop() }
        }
    }

    func setDownloadControlsVisible(_ visible: Bool, pause: NSButton?, stop: NSButton?) {
        pause?.isHidden = !visible
        stop?.isHidden = !visible
    }

    private func refreshPauseButtonState(control: ModelDownloadControl, pauseButton: NSButton?) {
        guard let pauseButton else { return }
        Task { @MainActor in
            pauseButton.title = await control.isPaused ? "Resume" : "Pause"
        }
    }

    func downloadStatus(
        _ button: NSButton,
        indicator: NSProgressIndicator,
        statusLabel: NSTextField,
        initialStatus: String,
        download: @escaping @MainActor () async throws -> Void
    ) {
        button.isEnabled = false
        indicator.isHidden = false
        indicator.isIndeterminate = true
        indicator.startAnimation(nil)
        statusLabel.stringValue = initialStatus
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await download()
                indicator.stopAnimation(nil)
                indicator.isHidden = true
                statusLabel.stringValue = ""
                refresh()
            } catch {
                indicator.stopAnimation(nil)
                indicator.isHidden = true
                statusLabel.stringValue = "Download failed: \(error.localizedDescription)"
                button.isEnabled = true
            }
        }
    }

    /// Updates the row's indicator and status line from a progress report.
    /// A known total shows a determinate bar and byte counts; an unknown
    /// total keeps the spinner. The conversion phase is indeterminate.
    func showDownloadProgress(
        _ progress: MLModelLibrary.DownloadProgress,
        indicator: NSProgressIndicator?,
        statusLabel: NSTextField?
    ) {
        guard let indicator, let statusLabel else { return }
        indicator.isHidden = false
        switch progress.phase {
        case .downloading:
            if let fraction = progress.fractionCompleted {
                indicator.isIndeterminate = false
                indicator.doubleValue = fraction * 100
                statusLabel.stringValue = "Downloading… \(formattedBytes(progress.bytesReceived)) of \(formattedBytes(progress.totalBytes ?? 0))"
            } else {
                indicator.isIndeterminate = true
                indicator.startAnimation(nil)
                statusLabel.stringValue = "Downloading… \(formattedBytes(progress.bytesReceived))"
            }
        case .converting:
            indicator.isIndeterminate = true
            indicator.startAnimation(nil)
            statusLabel.stringValue = "Converting model…"
        }
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

}

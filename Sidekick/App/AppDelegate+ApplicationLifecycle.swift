import AppKit

extension AppDelegate {
    func applicationDidBecomeActive(_ notification: Notification) {
        twitchNotificationController?.retryAuthorizationIfNeeded()
        textSelectionController?.refreshAccessibilityAuthorization()
        finderOpenTrashAlertMonitor?.refreshAccessibilityAuthorization()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !applicationTerminationPending else { return .terminateLater }
        let captureTask = screenshotCaptureTask
        let waitForScreenshot = captureTask != nil && (
            screenshotCaptureController?.hasPendingPasteboardMutation == true
                || screenshotCaptureController?.hasPendingSavePreparation == true
        )
        let discordTask = toolsWindowController?.cancelDiscordOperationForTermination()
        let voiceIsolationTask = finderVoiceIsolationActionController.taskForTermination

        if let captureTask {
            screenshotCaptureRequestID = nil
            screenshotCaptureController?.terminate()
            captureTask.cancel()
            if !waitForScreenshot {
                screenshotCaptureTask = nil
            }
        }
        guard waitForScreenshot || discordTask != nil || voiceIsolationTask != nil else { return .terminateNow }

        applicationTerminationPending = true
        isTerminating = true
        stopGlobalHotKeys()
        Task { @MainActor [weak self, sender, captureTask, discordTask, voiceIsolationTask] in
            if waitForScreenshot, let captureTask {
                await captureTask.value
            }
            _ = await discordTask?.value
            await voiceIsolationTask?.value
            guard let self else {
                sender.reply(toApplicationShouldTerminate: true)
                return
            }
            self.screenshotCaptureTask = nil
            self.applicationTerminationPending = false
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func stopGlobalHotKeys() {
        clipboardImageConversionHotKey?.stop()
        clipboardMarkdownHotKey?.stop()
        screenshotSaveAndClipboardHotKey?.stop()
        appLauncherFeature?.stop()
        finderCutPasteShortcutController?.stop()
    }

    func applicationWillTerminate(_ notification: Notification) {
        isTerminating = true
        stopGlobalHotKeys()
        finderOpenTrashAlertMonitor?.stop()
        textSelectionController?.stop()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        temporaryVolumeFeature?.stop()
        musicAutoLaunchController?.stop()
        macArtifactCleanupCoordinator?.stop()
        microphoneToastController?.stop()
        clipboardUtilityImageWorker.cancelAll()
        if let clipboardTokenizer {
            Task {
                await clipboardTokenizer.shutdown()
            }
        }
        screenshotCaptureRequestID = nil
        screenshotCaptureTask?.cancel()
        screenshotCaptureTask = nil
        screenshotCaptureController?.terminate()
        clipboardMarkdownController?.terminate()
        clipboardAutoImageConversionController?.terminate()
        clipboardImageConversionController?.terminate()
        clipboardImagePreviewOpener?.terminate()
        clipboardToastController?.terminate()
        clipboardClearURLsController?.terminate()
        toastPresentationCoordinator?.hideAll()
        twitchNotificationController?.terminate()
        autoQuitController?.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showTools()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

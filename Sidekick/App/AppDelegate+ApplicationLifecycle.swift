import AppKit

extension AppDelegate {
    func applicationDidBecomeActive(_ notification: Notification) {
        twitchNotificationController?.retryAuthorizationIfNeeded()
        textSelectionController?.refreshAccessibilityAuthorization()
        finderOpenTrashAlertMonitor?.refreshAccessibilityAuthorization()
        clipboardHistoryFeature?.refreshPermissionStatus()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        applicationShouldTerminate(reply: { shouldTerminate in
            sender.reply(toApplicationShouldTerminate: shouldTerminate)
        })
    }

    func applicationShouldTerminate(
        reply: @escaping @MainActor (Bool) -> Void
    ) -> NSApplication.TerminateReply {
        guard !applicationTerminationPending else { return .terminateLater }
        let captureTask = screenshotCaptureTask
        let waitForScreenshot = captureTask != nil && (
            screenshotCaptureController?.hasPendingPasteboardMutation == true
                || screenshotCaptureController?.hasPendingSavePreparation == true
        )
        let discordTask = toolsWindowController?.cancelDiscordOperationForTermination()
        let voiceIsolationTask = finderVoiceIsolationActionController.taskForTermination
        let imageBackgroundRemovalTask = finderImageBackgroundRemovalRequestHandler?.taskForTermination

        if let captureTask {
            screenshotCaptureRequestID = nil
            screenshotCaptureController?.terminate()
            captureTask.cancel()
            if !waitForScreenshot {
                screenshotCaptureTask = nil
            }
        }
        guard waitForScreenshot
                || discordTask != nil
                || voiceIsolationTask != nil
                || imageBackgroundRemovalTask != nil else {
            return .terminateNow
        }

        applicationTerminationPending = true
        isTerminating = true
        stopGlobalHotKeys()
        Task { @MainActor [weak self] in
            if waitForScreenshot, let captureTask {
                await captureTask.value
            }
            _ = await discordTask?.value
            await voiceIsolationTask?.value
            await imageBackgroundRemovalTask?.value
            guard let self else {
                reply(true)
                return
            }
            self.screenshotCaptureTask = nil
            self.applicationTerminationPending = false
            reply(true)
        }
        return .terminateLater
    }

    private func stopGlobalHotKeys() {
        clipboardImageConversionHotKey?.stop()
        clipboardMarkdownHotKey?.stop()
        screenshotSaveAndClipboardHotKey?.stop()
        appLauncherFeature?.stop()
        clipboardHistoryFeature?.stop()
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
        clearURLsInstallTask?.cancel()
        clearURLsInstallTask = nil
        screenshotCaptureTask?.cancel()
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

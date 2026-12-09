import AppKit
import CoreGraphics

extension AppDelegate {
    func installScreenshotCapture() {
        screenshotCaptureController = ScreenshotCaptureController(
            settings: settings,
            metadataRegistry: screenshotClipboardMetadataRegistry,
            onCopied: { [weak self] in
                self?.presentScreenshotCopiedToast()
            },
            onPixelValueCopied: { [weak self] in
                self?.presentPixelValueCopiedToast()
            },
            onFailure: { [weak self] failure in
                self?.handleScreenshotCaptureFailure(failure)
            },
            onSavedAndCopied: { [weak self] url in
                self?.presentScreenshotSavedCopiedToast(url)
            }
        )
        screenshotSaveAndClipboardHotKey = makeScreenshotSaveAndCopyHotKey(
            settings.screenshotSaveAndCopyShortcut
        )
    }
    private func recordScreenshotCopyToastContext(savedURL: URL?) -> ScreenshotCopyToastContext {
        let context = ScreenshotCopyToastContext(
            sourceChangeCount: NSPasteboard.general.changeCount,
            savedURL: savedURL
        )
        screenshotCopyToastContext = context
        return context
    }

    private func presentScreenshotCopiedToast() {
        let copyContext = recordScreenshotCopyToastContext(savedURL: nil)
        let model = ToastModel(
            generation: utilityToastGeneration,
            presentationStyle: .image,
            summary: "Screenshot copied.",
            detail: nil,
            icon: NSImage(systemSymbolName: "camera", accessibilityDescription: "Screenshot"),
            footer: nil
        )
        toastPresentationCoordinator?.presentScreenshot(
            model,
            duration: settings.toastDuration,
            onDismiss: { [weak self] _ in
                guard let self, self.screenshotCopyToastContext == copyContext else { return }
                self.screenshotCopyToastContext = copyContext.markingDismissed()
            }
        )
    }

    private func presentScreenshotSavedCopiedToast(_ url: URL) {
        let copyContext = recordScreenshotCopyToastContext(savedURL: url)
        let model = ToastModel(
            generation: utilityToastGeneration,
            presentationStyle: .image,
            summary: "Screenshot saved and copied.",
            detail: url.lastPathComponent,
            icon: NSImage(systemSymbolName: "camera", accessibilityDescription: "Screenshot"),
            footer: nil
        )
        toastPresentationCoordinator?.presentScreenshot(
            model,
            duration: settings.toastDuration,
            onDismiss: { [weak self] _ in
                guard let self, self.screenshotCopyToastContext == copyContext else { return }
                self.screenshotCopyToastContext = copyContext.markingDismissed()
            }
        )
    }

    private func presentPixelValueCopiedToast() {
        presentUtilityToast("Copied pixel data to clipboard.", style: .image, symbolName: "eyedropper")
    }

    func startScreenshotSaveAndClipboardHotKey() {
        guard settings.screenshotCaptureEnabled,
              !isScreenshotSaveAndCopyHotKeyRecording else {
            screenshotSaveAndClipboardHotKey?.stop()
            return
        }
        guard screenshotSaveAndClipboardHotKey?.start() == noErr else {
            guard restoreDefaultScreenshotSaveAndCopyHotKey() else {
                presentScreenshotShortcutUnavailableToast()
                return
            }
            return
        }
    }

    func stopScreenshotCapture() {
        screenshotCaptureController?.cancelActiveRequest()
        screenshotCaptureTask?.cancel()
    }

    func updateScreenshotSaveAndCopyHotKey(_ shortcut: GlobalHotKey.Shortcut) -> Bool {
        guard !shortcut.conflictsWithApplicationMenuShortcut else { return false }
        guard !shortcut.hasSameChord(as: .clipboardImageConversion),
              !shortcut.hasSameChord(as: .cleanMarkdown) else {
            return false
        }
        if screenshotSaveAndClipboardHotKey?.hasShortcut(shortcut) == true {
            settings.screenshotSaveAndCopyShortcut = shortcut
            return true
        }
        let replacement = makeScreenshotSaveAndCopyHotKey(shortcut)
        guard replacement.start() == noErr else { return false }
        screenshotSaveAndClipboardHotKey?.stop()
        screenshotSaveAndClipboardHotKey = replacement
        settings.screenshotSaveAndCopyShortcut = shortcut
        return true
    }

    func setScreenshotSaveAndCopyHotKeyRecording(_ isRecording: Bool) {
        guard isScreenshotSaveAndCopyHotKeyRecording != isRecording else { return }
        isScreenshotSaveAndCopyHotKeyRecording = isRecording
        if isRecording {
            screenshotSaveAndClipboardHotKey?.stop()
            clipboardImageConversionHotKey?.stop()
            clipboardMarkdownHotKey?.stop()
            return
        }
        guard !isTerminating else { return }
        syncImageConversionHotKey()
        syncMarkdownHotKey()
        startScreenshotSaveAndClipboardHotKey()
    }

    private func restoreDefaultScreenshotSaveAndCopyHotKey() -> Bool {
        let defaultShortcut = GlobalHotKey.Shortcut.screenshotSaveAndClipboard
        guard screenshotSaveAndClipboardHotKey?.hasShortcut(defaultShortcut) != true else { return false }
        let replacement = makeScreenshotSaveAndCopyHotKey(defaultShortcut)
        guard replacement.start() == noErr else { return false }
        screenshotSaveAndClipboardHotKey?.stop()
        screenshotSaveAndClipboardHotKey = replacement
        settings.screenshotSaveAndCopyShortcut = defaultShortcut
        presentUtilityToast(
            "Screenshot shortcut became unavailable; restored ⌘⌥⇧5.",
            style: .image,
            symbolName: "camera"
        )
        return true
    }

    private func presentScreenshotShortcutUnavailableToast() {
        presentUtilityToast(
            "Screenshot shortcut unavailable; use the status menu.",
            style: .image,
            symbolName: "camera.badge.exclamationmark"
        )
    }

    private func makeScreenshotSaveAndCopyHotKey(_ shortcut: GlobalHotKey.Shortcut) -> GlobalHotKey {
        GlobalHotKey(shortcut: shortcut) { [weak self] in
            self?.captureScreenshotToClipboard(mode: .saveAndCopy)
        }
    }

    func captureScreenshotToClipboard(
        cursorOverride: Bool? = nil,
        mode: ScreenshotCaptureMode = .copy
    ) {
        guard !isTerminating,
              !applicationTerminationPending,
              settings.screenshotCaptureEnabled,
              let controller = screenshotCaptureController,
              screenshotCaptureTask == nil else { return }
        let requestID = UUID()
        screenshotCaptureRequestID = requestID
        screenshotCaptureTask = Task { @MainActor [weak self, controller] in
            await controller.copyActiveDisplayToClipboard(cursorOverride: cursorOverride, mode: mode)
            guard let self, self.screenshotCaptureRequestID == requestID else { return }
            self.screenshotCaptureTask = nil
            self.screenshotCaptureRequestID = nil
        }
    }

    private func handleScreenshotCaptureFailure(_ failure: ScreenshotCaptureController.Failure) {
        let message = ScreenshotCaptureFailurePresentation.message(
            for: failure,
            screenRecordingAllowed: { CGPreflightScreenCaptureAccess() }
        )
        presentUtilityToast(
            message,
            style: .image,
            symbolName: "camera.badge.exclamationmark"
        )
    }
}

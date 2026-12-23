import AppKit

extension AppDelegate {
    func installClipboardHistoryFeature() {
        let feature = ClipboardHistoryFeature(settings: settings, pollHub: pasteboardPollHub)
        feature.onNotice = { [weak self] message in
            self?.presentUtilityToast(
                message,
                style: .generic,
                symbolName: "doc.on.clipboard"
            )
        }
        feature.onPermissionStateChange = { [weak self] in
            self?.toolsWindowController?.refreshSettings()
        }
        clipboardHistoryFeature = feature
    }

    func setClipboardHistoryShortcutRecording(_ isRecording: Bool) {
        guard isClipboardHistoryShortcutRecording != isRecording else { return }
        isClipboardHistoryShortcutRecording = isRecording
        if isRecording {
            suspendGlobalHotKeysForShortcutRecording()
        } else {
            resumeGlobalHotKeysAfterShortcutRecording()
        }
    }
}

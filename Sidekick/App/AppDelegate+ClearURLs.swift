import AppKit

extension AppDelegate {
    func installClearURLsController() {
        // Rule decode + regex compilation happens off the main thread
        // (loadBundled awaits a detached task); keep launch unblocked.
        // The task is owned so termination can cancel it.
        clearURLsInstallTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let rules = try await ClearURLsRuleSet.loadBundled()
                guard !self.isTerminating else { return }
                let cleaner = ClearURLsURLCleaner(ruleSet: rules)
                self.clipboardClearURLsController = try await ClipboardClearURLsController(
                    settings: self.settings,
                    rules: rules,
                    pollHub: self.pasteboardPollHub,
                    onResult: { [weak self] result in
                        self?.handleClearURLsResult(result)
                    }
                )
                guard !self.isTerminating else { return }
                self.browserLinkRoutingController = BrowserLinkRoutingController(
                    settings: self.settings,
                    cleaner: cleaner
                )
                self.syncClearURLsClipboardCleaner()
            } catch {
                self.clearURLsInstallFailed = true
                self.presentUtilityToast(
                    "ClearURLs rules unavailable",
                    style: .text,
                    symbolName: "link.badge.xmark"
                )
            }
            self.clearURLsInstallTask = nil
        }
    }

    func syncClearURLsClipboardCleaner() {
        clipboardClearURLsController?.applySettings()
    }

    func handleClearURLsResult(_ result: ClipboardClearURLsResult) {
        switch result {
        case let .cleaned(changeCount):
            clipboardToastController?.dismissCurrentToast()
            clipboardToastController?.acknowledgeClipboardChange(changeCount)
        case .failed, .replacementFailed:
            presentUtilityToast(
                "Couldn’t clean clipboard",
                style: .text,
                symbolName: "link.badge.exclamationmark"
            )
        case .restoreFailed:
            presentUtilityToast(
                "Couldn’t restore clipboard",
                style: .text,
                symbolName: "link.badge.exclamationmark"
            )
        case .unchanged, .noText, .stale:
            break
        }
    }
}

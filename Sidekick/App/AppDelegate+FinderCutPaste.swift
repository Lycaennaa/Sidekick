import AppKit

extension AppDelegate {
    func installFinderCutPasteShortcutController() {
        let controller = FinderCutPasteShortcutController(
            onCutStarted: { [weak self] baselineChangeCount in
                self?.clipboardAutoImageConversionController?
                    .expectFinderFileCutCopy(after: baselineChangeCount)
            },
            onCutPasteboardReady: { [weak self] changeCount in
                self?.clipboardAutoImageConversionController?
                    .acknowledgeFinderFileCut(changeCount: changeCount)
                self?.clipboardToastController?.markClipboardChangeAsCut(changeCount)
            },
            onCutCancelled: { [weak self] baselineChangeCount in
                self?.clipboardAutoImageConversionController?
                    .cancelFinderFileCutCopy(after: baselineChangeCount)
            },
            onAccessibilityUnavailable: { [weak self] in
                self?.presentUtilityToast(
                    "Finder file cut needs Accessibility access. Enable Sidekick in System Settings → Privacy & Security → Accessibility.",
                    style: .text,
                    symbolName: "hand.raised"
                )
            },
            onAutomationUnavailable: { [weak self] in
                self?.presentUtilityToast(
                    "Finder file cut needs Automation access to verify the selected items. " +
                        "Enable Sidekick in System Settings → Privacy & Security → Automation, then try ⌘X again.",
                    style: .text,
                    symbolName: "hand.raised"
                )
            },
            onCutSelectionLimitExceeded: { [weak self] in
                let itemLimit = FinderCutPasteSelectionReader.maximumSelectedItemCount
                self?.presentUtilityToast(
                    "Finder copied this selection. Sidekick can move up to \(itemLimit) items per cut; Finder will copy the selection when you paste.",
                    style: .text,
                    symbolName: "scissors"
                )
            }
        )
        finderCutPasteShortcutController = controller
        controller.start()
    }
}

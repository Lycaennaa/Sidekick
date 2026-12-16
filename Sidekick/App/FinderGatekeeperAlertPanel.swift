import AppKit
import OSLog

nonisolated enum FinderGatekeeperAlertAction: Equatable {
    case bypass
    case moveToTrash
    case done
}

nonisolated struct FinderGatekeeperAlertCopy: Equatable {
    let title: String
    let details: String
    let warning: String

    init(applicationName: String, locatedAutomatically: Bool = false) {
        title = "“\(applicationName)” Was Not Opened"
        details = """
        Gatekeeper couldn’t confirm that the app is free of known malware.
        Its developer signature or notarization may be missing or unverifiable.
        The warning doesn’t prove the app is malicious, and it doesn’t prove it’s safe.
        """
        let lookupNote = locatedAutomatically
            ? "Sidekick found one exact app match by name. It will act only on that app."
            : ""
        warning = """
        Bypassing removes this app’s download quarantine flag and opens it.
        Continue only if you trust its source and have verified the download.
        Sidekick can’t scan the app or verify its contents.
        \(lookupNote)
        """
    }
}

@MainActor
enum FinderGatekeeperAlertPresenter {
    private struct PendingPresentation {
        let copy: FinderGatekeeperAlertCopy
        let completion: @MainActor (FinderGatekeeperAlertAction) -> Void
    }

    private static let maximumQueuedPresentations = 8
    private static var pendingPresentations: [PendingPresentation] = []
    private static var isPresenting = false

    static func present(
        _ copy: FinderGatekeeperAlertCopy,
        completion: @escaping @MainActor (FinderGatekeeperAlertAction) -> Void
    ) {
        FinderOpenTrashAlertReader.logger.info("Sidekick native Gatekeeper alert presentation requested")
        guard pendingPresentations.count < maximumQueuedPresentations else {
            FinderOpenTrashAlertReader.logger.error("Sidekick native Gatekeeper alert queue is full")
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Sidekick couldn’t show another app warning"
            alert.informativeText = "Close the current Sidekick prompt, then try opening the app again."
            alert.addButton(withTitle: "Done")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            completion(.done)
            return
        }

        pendingPresentations.append(PendingPresentation(copy: copy, completion: completion))
        FinderOpenTrashAlertReader.logger.debug(
            "Sidekick native Gatekeeper alert queued (pending: \(pendingPresentations.count, privacy: .public))"
        )
        presentNextIfNeeded()
    }

    static func action(for response: NSApplication.ModalResponse) -> FinderGatekeeperAlertAction {
        switch response {
        case .alertFirstButtonReturn:
            .bypass
        case .alertSecondButtonReturn:
            .moveToTrash
        default:
            .done
        }
    }

    private static func presentNextIfNeeded() {
        guard !isPresenting, !pendingPresentations.isEmpty else { return }
        isPresenting = true
        defer { isPresenting = false }

        while !pendingPresentations.isEmpty {
            let presentation = pendingPresentations.removeFirst()
            let action = showNativeAlert(presentation.copy)
            let actionName: String
            switch action {
            case .bypass:
                actionName = "bypass"
            case .moveToTrash:
                actionName = "Move to Trash"
            case .done:
                actionName = "Done"
            }
            FinderOpenTrashAlertReader.logger.info(
                "Sidekick native Gatekeeper alert finished with action: \(actionName, privacy: .public)"
            )
            presentation.completion(action)
        }
    }

    private static func showNativeAlert(_ copy: FinderGatekeeperAlertCopy) -> FinderGatekeeperAlertAction {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = copy.title
        alert.informativeText = "\(copy.details)\n\n\(copy.warning)"
        alert.addButton(withTitle: "Bypass Gatekeeper & Open")
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Done")
        alert.buttons.last?.keyEquivalent = "\r"

        FinderOpenTrashAlertReader.logger.debug("Ordering native Gatekeeper warning alert front")
        NSApp.activate(ignoringOtherApps: true)
        return action(for: alert.runModal())
    }
}
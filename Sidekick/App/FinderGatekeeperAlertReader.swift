import AppKit
import ApplicationServices
import Foundation
import os

@MainActor
enum FinderGatekeeperAlertReader {
    private static let maximumLoggedProcesses = 8
    private static var lastLoggedOutcomeByProcess: [pid_t: String] = [:]

    static func dismissGatekeeperWarning(
        in processIdentifier: pid_t,
        isGatekeeperProcess: @escaping @MainActor (pid_t) -> Bool
    ) -> FinderGatekeeperWarning? {
        guard AXIsProcessTrusted() else {
            logInspection("Accessibility permission is not trusted", in: processIdentifier)
            return nil
        }

        var lastPressStatus: Int32?
        for _ in 1...3 {
            guard isGatekeeperProcess(processIdentifier) else {
                logInspection("Dialog owner failed Apple code-signature verification", in: processIdentifier)
                return nil
            }

            var budget = FinderAccessibilityMessageBudget()
            guard let dialog = FinderAccessibilityDialogReader.dialog(
                in: processIdentifier,
                budget: &budget
            ) else {
                logInspection("Dialog text and Done/OK controls were not readable", in: processIdentifier)
                return nil
            }
            guard FinderOpenTrashAlertMatcher.hasGatekeeperWarningSignature(dialogText: dialog.text) else {
                logInspection("Dialog did not contain a Gatekeeper warning signature", in: processIdentifier)
                return nil
            }
            guard let gatekeeperApplicationName = FinderOpenTrashAlertMatcher
                .gatekeeperApplicationName(dialogText: dialog.text) else {
                logInspection("Gatekeeper dialog detected but its app name could not be read", in: processIdentifier)
                return nil
            }

            let applicationURLCandidates = dialog.applicationURLs
            var seenApplicationPaths = Set<String>()
            var matchingApplicationURLs: [URL] = []
            for candidateURL in applicationURLCandidates {
                let applicationURL = candidateURL.standardizedFileURL
                guard applicationURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame,
                      FinderRunningApplicationLookup.isApplicationBundle(applicationURL) else {
                    continue
                }
                let applicationPath = FinderRunningApplicationLookup.normalizedPath(applicationURL)
                guard seenApplicationPaths.insert(applicationPath).inserted else { continue }

                let bundle = Bundle(url: applicationURL)
                let applicationNames = [
                    bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
                    bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String,
                    applicationURL.deletingPathExtension().lastPathComponent,
                    applicationURL.lastPathComponent
                ].compactMap { $0 }
                if FinderOpenTrashAlertMatcher.matchesGatekeeperWarning(
                    dialogText: dialog.text,
                    applicationNames: applicationNames
                ) {
                    matchingApplicationURLs.append(applicationURL)
                }
            }

            let targetApplicationURL = matchingApplicationURLs.count == 1
                ? matchingApplicationURLs.first
                : nil
            if matchingApplicationURLs.count > 1 {
                logInspection(
                    "Multiple app URLs matched the Gatekeeper dialog; automatic name lookup will follow",
                    in: processIdentifier
                )
            } else if targetApplicationURL == nil {
                logInspection(
                    "Gatekeeper dialog detected without a matching app URL (AX URL candidates: \(dialog.applicationURLs.count)); automatic name lookup will follow",
                    in: processIdentifier
                )
            }

            guard let doneButton = dialog.doneButton ?? dialog.okButton else {
                logInspection(
                    "Gatekeeper warning recognized but its Done/OK control was not readable",
                    in: processIdentifier
                )
                return nil
            }
            guard isGatekeeperProcess(processIdentifier) else {
                logInspection("Gatekeeper process identity changed before dialog dismissal", in: processIdentifier)
                return nil
            }

            let pressResult = AXUIElementPerformAction(doneButton, kAXPressAction as CFString)
            guard pressResult == .success else {
                lastPressStatus = pressResult.rawValue
                continue
            }

            lastLoggedOutcomeByProcess.removeValue(forKey: processIdentifier)
            FinderOpenTrashAlertReader.logger.info(
                "Native Gatekeeper warning dismissed; handing off to Sidekick (app path available: \(targetApplicationURL != nil, privacy: .public))"
            )
            return FinderGatekeeperWarning(
                applicationName: (gatekeeperApplicationName as NSString).deletingPathExtension,
                dialogText: dialog.text,
                applicationURL: targetApplicationURL
            )
        }

        if let lastPressStatus {
            logInspection(
                "Done button press failed after 3 attempts with AX status \(lastPressStatus)",
                in: processIdentifier
            )
        }
        return nil
    }

    private static func logInspection(_ outcome: String, in processIdentifier: pid_t) {
        guard lastLoggedOutcomeByProcess[processIdentifier] != outcome else { return }
        if lastLoggedOutcomeByProcess[processIdentifier] == nil,
           lastLoggedOutcomeByProcess.count >= maximumLoggedProcesses,
           let oldestProcessIdentifier = lastLoggedOutcomeByProcess.keys.first {
            lastLoggedOutcomeByProcess.removeValue(forKey: oldestProcessIdentifier)
        }
        lastLoggedOutcomeByProcess[processIdentifier] = outcome
        FinderOpenTrashAlertReader.logger.debug(
            "Gatekeeper inspection (pid: \(processIdentifier, privacy: .public)): \(outcome, privacy: .public)"
        )
    }
}

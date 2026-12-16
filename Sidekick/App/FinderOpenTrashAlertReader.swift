import AppKit
import ApplicationServices
import Foundation
import OSLog

@MainActor
enum FinderOpenTrashAlertReader {
    static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.lycaennaa.sidekick",
        category: "Gatekeeper"
    )

    static func dismissOpenAppTrashAlert(
        in processIdentifier: pid_t,
        selectedApplicationURL: URL?
    ) -> URL? {
        guard AXIsProcessTrusted() else { return nil }
        for _ in 1...3 {
            var budget = FinderAccessibilityMessageBudget()
            guard let dialog = FinderAccessibilityDialogReader.dialog(
                in: processIdentifier,
                budget: &budget
            ) else {
                return nil
            }
            guard let target = Self.targetApplication(
                matching: dialog.text,
                selectedApplicationURL: selectedApplicationURL
            ), let okButton = dialog.okButton else {
                return nil
            }
            let pressResult = AXUIElementPerformAction(okButton, kAXPressAction as CFString)
            if pressResult == .success {
                return target.url
            }
        }
        return nil
    }
    private static func targetApplication(
        matching dialogText: String,
        selectedApplicationURL: URL?
    ) -> (url: URL, application: NSRunningApplication)? {
        if let selectedApplicationURL {
            guard selectedApplicationURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame,
                  FinderRunningApplicationLookup.isApplicationBundle(selectedApplicationURL),
                  let application = FinderRunningApplicationLookup
                    .applications(at: selectedApplicationURL).first,
                  alertMatches(
                    dialogText: dialogText,
                    applicationURL: selectedApplicationURL,
                    runningApplication: application
                  ) else {
                return nil
            }
            return (selectedApplicationURL.standardizedFileURL, application)
        }

        var matchingApplications: [String: (url: URL, application: NSRunningApplication)] = [:]
        for application in NSWorkspace.shared.runningApplications {
            guard !application.isTerminated,
                  let applicationURL = application.bundleURL,
                  FinderRunningApplicationLookup.isApplicationBundle(applicationURL),
                  alertMatches(
                    dialogText: dialogText,
                    applicationURL: applicationURL,
                    runningApplication: application
                  ) else {
                continue
            }
            let standardizedURL = applicationURL.standardizedFileURL
            let path = FinderRunningApplicationLookup.normalizedPath(standardizedURL)
            matchingApplications[path] = (standardizedURL, application)
        }

        guard matchingApplications.count == 1,
              let match = matchingApplications.values.first else {
            return nil
        }
        return match
    }

    private static func alertMatches(
        dialogText: String,
        applicationURL: URL,
        runningApplication: NSRunningApplication
    ) -> Bool {
        let names = [
            runningApplication.localizedName,
            applicationURL.deletingPathExtension().lastPathComponent,
            applicationURL.lastPathComponent
        ].compactMap { $0 }
        return FinderOpenTrashAlertMatcher.matches(
            dialogText: dialogText,
            applicationNames: names
        )
    }

}
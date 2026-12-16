import AppKit
import Foundation
import OSLog

@MainActor
final class FinderGatekeeperAlertController {
    typealias Action = FinderGatekeeperAlertAction
    typealias AlertPresenter = @MainActor (
        _ copy: FinderGatekeeperAlertCopy,
        _ completion: @escaping @MainActor (Action) -> Void
    ) -> Void
    typealias QuarantineRemoval = @Sendable (
        _ applicationURL: URL,
        _ identity: FinderApplicationBundleIdentity
    ) throws -> Void
    typealias Recycle = @MainActor (URL) throws -> URL?
    typealias OpenApplication = @MainActor (
        _ applicationURL: URL,
        _ completion: @escaping @MainActor (Error?) -> Void
    ) -> Void
    typealias ErrorPresenter = @MainActor (String) -> Void
    typealias LocateApplications = @MainActor (_ bundleFileName: String) async -> [URL]?
    typealias ActionCompletion = @MainActor (Action, URL?) -> Void

    private let presentAlert: AlertPresenter
    private let removeQuarantine: QuarantineRemoval
    private let recycle: Recycle
    private let openApplication: OpenApplication
    private let presentError: ErrorPresenter
    private let locateApplications: LocateApplications
    private let actionCompleted: ActionCompletion
    private var pendingBypassOperations: [String: UUID] = [:]
    private var activeWarningIdentifier = UUID()
    private var applicationLookupTask: Task<Void, Never>?
    init(
        presentAlert: @escaping AlertPresenter = FinderGatekeeperAlertPresenter.present,
        removeQuarantine: QuarantineRemoval? = nil,
        recycle: @escaping Recycle = FinderGatekeeperAlertController.recycle,
        openApplication: @escaping OpenApplication = FinderGatekeeperAlertController.open,
        presentError: @escaping ErrorPresenter = FinderGatekeeperAlertController.showError,
        locateApplications: @escaping LocateApplications = FinderGatekeeperAlertController.locateApplications,
        actionCompleted: @escaping ActionCompletion = { _, _ in }
    ) {
        self.presentAlert = presentAlert
        let remover = FinderGatekeeperQuarantineRemover()
        self.removeQuarantine = removeQuarantine ?? { applicationURL, identity in
            try remover.removeQuarantine(from: applicationURL, expecting: identity)
        }
        self.recycle = recycle
        self.openApplication = openApplication
        self.presentError = presentError
        self.locateApplications = locateApplications
        self.actionCompleted = actionCompleted
    }


    func handle(_ warning: FinderGatekeeperWarning) {
        let warningIdentifier = beginWarningLookup()
        if let applicationURL = warning.applicationURL?.standardizedFileURL {
            guard FinderRunningApplicationLookup.isApplicationBundle(applicationURL),
                  let identity = FinderApplicationBundleIdentity.capture(at: applicationURL),
                  Self.matchesGatekeeperWarning(warning, applicationURL: applicationURL) else {
                FinderOpenTrashAlertReader.logger.error(
                    "Gatekeeper controller could not verify the app identified by the warning"
                )
                presentError("Sidekick couldn’t verify the app named in Gatekeeper’s warning. Nothing was changed.")
                return
            }
            presentWarning(
                warning,
                applicationURL: applicationURL,
                identity: identity,
                locatedAutomatically: false,
                warningIdentifier: warningIdentifier
            )
            return
        }

        guard let bundleFileName = Self.bundleFileName(for: warning.applicationName) else {
            presentError("Sidekick couldn’t read a valid app name from Gatekeeper’s warning. Nothing was changed.")
            return
        }

        FinderOpenTrashAlertReader.logger.info(
            "Gatekeeper app path is unavailable; locating by exact filename"
        )
        let locateApplications = self.locateApplications
        applicationLookupTask = Task { @MainActor [weak self] in
            let candidates = await locateApplications(bundleFileName)
            guard let self,
                  !Task.isCancelled,
                  self.activeWarningIdentifier == warningIdentifier else {
                return
            }
            self.applicationLookupTask = nil

            var matchingApplications: [URL] = []
            var seenPaths = Set<String>()
            for candidate in candidates ?? [] {
                let applicationURL = candidate.standardizedFileURL
                guard applicationURL.isFileURL,
                      applicationURL.lastPathComponent.caseInsensitiveCompare(bundleFileName) == .orderedSame,
                      FinderRunningApplicationLookup.isApplicationBundle(applicationURL),
                      Self.matchesGatekeeperWarning(warning, applicationURL: applicationURL) else {
                    continue
                }
                let path = FinderRunningApplicationLookup.normalizedPath(applicationURL)
                if seenPaths.insert(path).inserted {
                    matchingApplications.append(applicationURL)
                }
            }

            guard matchingApplications.count == 1,
                  let applicationURL = matchingApplications.first else {
                FinderOpenTrashAlertReader.logger.error(
                    "Gatekeeper app lookup did not identify one matching application"
                )
                self.presentError(
                    "Sidekick couldn’t identify one exact matching app. Nothing was changed."
                )
                return
            }
            guard let identity = FinderApplicationBundleIdentity.capture(at: applicationURL) else {
                self.presentError("Sidekick couldn’t verify the app named in Gatekeeper’s warning. Nothing was changed.")
                return
            }

            FinderOpenTrashAlertReader.logger.info("Gatekeeper app matched by name; presenting Sidekick alert")
            self.presentWarning(
                warning,
                applicationURL: applicationURL,
                identity: identity,
                locatedAutomatically: true,
                warningIdentifier: warningIdentifier
            )
        }
    }

    private func presentWarning(
        _ warning: FinderGatekeeperWarning,
        applicationURL: URL,
        identity: FinderApplicationBundleIdentity,
        locatedAutomatically: Bool,
        warningIdentifier: UUID
    ) {
        let copy = FinderGatekeeperAlertCopy(
            applicationName: warning.applicationName,
            locatedAutomatically: locatedAutomatically
        )
        presentAlert(copy) { [weak self] action in
            guard let self, self.activeWarningIdentifier == warningIdentifier else { return }
            guard action != .done else {
                FinderOpenTrashAlertReader.logger.info("Gatekeeper panel action selected: Done")
                self.actionCompleted(.done, nil)
                return
            }
            self.perform(action, for: applicationURL, identity: identity)
        }
    }

    private func beginWarningLookup() -> UUID {
        applicationLookupTask?.cancel()
        applicationLookupTask = nil
        let identifier = UUID()
        activeWarningIdentifier = identifier
        return identifier
    }

    private static func locateApplications(named bundleFileName: String) async -> [URL]? {
        await GatekeeperApplicationLocator().locateApplications(named: bundleFileName)
    }

    private static func bundleFileName(for applicationName: String) -> String? {
        let fileName = applicationName.lowercased().hasSuffix(".app")
            ? applicationName
            : "\(applicationName).app"
        guard !applicationName.isEmpty,
              URL(fileURLWithPath: fileName).lastPathComponent == fileName else {
            return nil
        }
        return fileName
    }

    private static func matchesGatekeeperWarning(
        _ warning: FinderGatekeeperWarning,
        applicationURL: URL
    ) -> Bool {
        let bundle = Bundle(url: applicationURL)
        let applicationNames = [
            bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
            bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String,
            applicationURL.deletingPathExtension().lastPathComponent,
            applicationURL.lastPathComponent
        ].compactMap { $0 }
        return FinderOpenTrashAlertMatcher.matchesGatekeeperWarning(
            dialogText: warning.dialogText,
            applicationNames: applicationNames
        )
    }

    private func perform(
        _ action: Action,
        for applicationURL: URL,
        identity: FinderApplicationBundleIdentity
    ) {
        guard action != .done else {
            FinderOpenTrashAlertReader.logger.info("Gatekeeper panel action selected: Done")
            actionCompleted(.done, nil)
            return
        }
        guard isCurrentApplication(applicationURL, identity: identity) else {
            FinderOpenTrashAlertReader.logger.error("Gatekeeper action stopped because the selected app changed")
            presentError("The selected app changed. Sidekick left it untouched.")
            return
        }

        switch action {
        case .bypass:
            FinderOpenTrashAlertReader.logger.info("Gatekeeper panel action selected: bypass")
            bypassGatekeeper(for: applicationURL, identity: identity)
        case .moveToTrash:
            FinderOpenTrashAlertReader.logger.info("Gatekeeper panel action selected: Move to Trash")
            moveToTrash(applicationURL)
        case .done:
            break
        }
    }

    private func bypassGatekeeper(
        for applicationURL: URL,
        identity: FinderApplicationBundleIdentity
    ) {
        FinderOpenTrashAlertReader.logger.info("Removing app quarantine attribute for Gatekeeper bypass")
        let key = FinderRunningApplicationLookup.normalizedPath(applicationURL)
        guard pendingBypassOperations[key] == nil else {
            FinderOpenTrashAlertReader.logger.debug("Gatekeeper bypass already in progress")
            return
        }
        let operationIdentifier = UUID()
        pendingBypassOperations[key] = operationIdentifier
        let removeQuarantine = self.removeQuarantine

        Task { @MainActor [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try removeQuarantine(applicationURL, identity)
                }.value
            } catch {
                FinderOpenTrashAlertReader.logger.error("Removing app quarantine attribute failed")
                guard let self,
                      self.pendingBypassOperations[key] == operationIdentifier else {
                    return
                }
                self.pendingBypassOperations.removeValue(forKey: key)
                guard !Task.isCancelled else { return }
                self.presentError(error.localizedDescription)
                return
            }

            guard let self,
                  !Task.isCancelled,
                  self.pendingBypassOperations[key] == operationIdentifier else {
                return
            }
            guard self.isCurrentApplication(applicationURL, identity: identity) else {
                self.pendingBypassOperations.removeValue(forKey: key)
                self.presentError("The selected app changed. Sidekick did not open it.")
                return
            }
            self.pendingBypassOperations.removeValue(forKey: key)
            FinderOpenTrashAlertReader.logger.info("Quarantine attribute removed; requesting app launch")
            self.openApplication(applicationURL) { [weak self] error in
                guard let self else { return }
                if let error {
                    FinderOpenTrashAlertReader.logger.error("App launch failed after Gatekeeper bypass")
                    let message = "Sidekick removed the quarantine flag but couldn’t open the app: "
                        + error.localizedDescription
                    self.presentError(message)
                    return
                }
                FinderOpenTrashAlertReader.logger.info("App launch requested successfully after Gatekeeper bypass")
                self.actionCompleted(.bypass, nil)
            }
        }
    }

    private func moveToTrash(_ applicationURL: URL) {
        FinderOpenTrashAlertReader.logger.info("Moving selected app to Trash")
        guard FinderRunningApplicationLookup.applications(at: applicationURL).isEmpty else {
            presentError("The app is now running. Close it before moving it to the Trash.")
            return
        }

        do {
            let trashedURL = try recycle(applicationURL)
            FinderOpenTrashAlertReader.logger.info("Selected app moved to Trash")
            actionCompleted(.moveToTrash, trashedURL)
        } catch {
            FinderOpenTrashAlertReader.logger.error("Moving selected app to Trash failed")
            presentError("macOS couldn’t move the app to the Trash: \(error.localizedDescription)")
        }
    }

    private func isCurrentApplication(
        _ applicationURL: URL,
        identity: FinderApplicationBundleIdentity
    ) -> Bool {
        FinderRunningApplicationLookup.isApplicationBundle(applicationURL)
            && FinderApplicationBundleIdentity.capture(at: applicationURL) == identity
    }

    private static func recycle(_ applicationURL: URL) throws -> URL? {
        var trashedURL: NSURL?
        try FileManager.default.trashItem(at: applicationURL, resultingItemURL: &trashedURL)
        return trashedURL as URL?
    }

    private static func open(
        _ applicationURL: URL,
        completion: @escaping @MainActor (Error?) -> Void
    ) {
        NSWorkspace.shared.openApplication(
            at: applicationURL,
            configuration: NSWorkspace.OpenConfiguration()
        ) { _, error in
            Task { @MainActor in
                completion(error)
            }
        }
    }


    private static func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Sidekick couldn’t complete that action"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
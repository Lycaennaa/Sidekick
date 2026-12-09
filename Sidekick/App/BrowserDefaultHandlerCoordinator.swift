import AppKit

@MainActor
final class BrowserDefaultHandlerCoordinator {
    static let schemes = ["http", "https"]

    private let settings: AppSettings
    private let workspace: any LinkRoutingWorkspace

    private var operationID: UUID?
    private var operationFallbackPaths: (http: String?, https: String?)?
    private var enableStartDefaultApplicationPaths: (http: String?, https: String?)?
    private var schemesChangedByEnableOperation: Set<String> = []
    private var transitionTargetEnabled = false
    private var transitionDescription: String?
    private var stateMessage: String?

    var onStateChange: (() -> Void)?

    init(settings: AppSettings, workspace: any LinkRoutingWorkspace) {
        self.settings = settings
        self.workspace = workspace
    }

    var isChanging: Bool {
        operationID != nil
    }

    var isEnabling: Bool {
        isChanging && transitionTargetEnabled
    }

    var isRoutingEnabled: Bool {
        settings.linkRoutingEnabled
    }

    var statusDescription: String {
        if let transitionDescription {
            return transitionDescription
        }
        if let stateMessage {
            return stateMessage
        }
        if settings.linkRoutingEnabled {
            let changedSchemes = Self.schemes.filter { !isSidekickDefault(for: $0) }
            if changedSchemes.isEmpty {
                return "Sidekick is the default for HTTP and HTTPS. Choose a browser for each link."
            }
            let schemes = changedSchemes.joined(separator: " and ").uppercased()
            return "\(schemes) now use another browser. Sidekick will preserve that choice."
        }

        let stillDefaultSchemes = Self.schemes.filter { isSidekickDefault(for: $0) }
        if !stillDefaultSchemes.isEmpty {
            if stillDefaultSchemes.allSatisfy({ fallbackPath(for: $0) != nil }) {
                return "Sidekick remains the default. Links go directly to the saved browser without a picker."
            }
            return "Sidekick remains the default, but no saved browser is available for every link."
        }
        return "Off. Turn on link routing to choose a browser for external links."
    }

    func setEnabled(_ enabled: Bool) {
        guard operationID == nil else { return }
        guard enabled != settings.linkRoutingEnabled else {
            notifyStateChange()
            return
        }
        if enabled {
            beginEnable()
        } else {
            beginDisable()
        }
    }

    private func beginEnable() {
        stateMessage = nil
        if let error = workspace.registerSidekickApplication() {
            let details = error as NSError
            stateMessage = "Launch Services could not register Sidekick.app: \(error.localizedDescription) (\(details.domain), code \(details.code))."
            notifyStateChange()
            return
        }

        let unregisteredSchemes = Self.schemes.filter { scheme in
            !workspace.applicationURLs(forScheme: scheme).contains {
                Self.sameApplicationURL($0, workspace.sidekickApplicationURL)
            }
        }
        guard unregisteredSchemes.isEmpty else {
            let schemes = unregisteredSchemes.map { $0.uppercased() }.joined(separator: " and ")
            let applicationPath = workspace.sidekickApplicationURL.path
            stateMessage = "macOS does not list this Sidekick copy as a \(schemes) handler. " +
                "This copy is at \(applicationPath). Move Sidekick.app to /Applications, open it there, and retry."
            notifyStateChange()
            return
        }

        let previousHTTPDefaultURL = workspace.defaultApplicationURL(forScheme: "http")
        let previousHTTPSDefaultURL = workspace.defaultApplicationURL(forScheme: "https")
        enableStartDefaultApplicationPaths = (
            http: previousHTTPDefaultURL?.standardizedFileURL.path,
            https: previousHTTPSDefaultURL?.standardizedFileURL.path
        )
        schemesChangedByEnableOperation.removeAll()
        let previousHTTPPath = previousApplicationPath(for: "http", currentURL: previousHTTPDefaultURL)
        let previousHTTPSPath = previousApplicationPath(for: "https", currentURL: previousHTTPSDefaultURL)
        settings.setLinkRouting(
            enabled: false,
            previousHTTPPath: previousHTTPPath,
            previousHTTPSPath: previousHTTPSPath
        )
        operationFallbackPaths = (previousHTTPPath, previousHTTPSPath)

        let id = UUID()
        operationID = id
        transitionTargetEnabled = true
        transitionDescription = "Requesting permission to make Sidekick the default browser…"
        notifyStateChange()
        enableNextScheme(at: 0, operationID: id)
    }

    private func previousApplicationPath(for scheme: String, currentURL: URL?) -> String? {
        guard let currentURL else {
            return fallbackPath(for: scheme)
        }
        if isSidekickURL(currentURL) {
            return fallbackPath(for: scheme)
        }
        return currentURL.path
    }

    private func enableNextScheme(at index: Int, operationID id: UUID) {
        guard self.operationID == id else { return }
        guard fallbackPathsMatchOperation else {
            finishTransition(
                operationID: id,
                message: "The saved browser changed while routing was being enabled."
            )
            return
        }
        guard enableDefaultsMatchOperation else {
            beginRestoreAfterEnableFailure(
                operationID: id,
                message: "A newer default browser choice was preserved."
            )
            return
        }
        guard index < Self.schemes.count else {
            guard Self.schemes.allSatisfy({ isSidekickDefault(for: $0) }) else {
                beginRestoreAfterEnableFailure(
                    operationID: id,
                    message: "Sidekick could not become the default for both HTTP and HTTPS."
                )
                return
            }
            settings.setLinkRouting(
                enabled: true,
                previousHTTPPath: settings.linkRoutingPreviousHTTPApplicationPath,
                previousHTTPSPath: settings.linkRoutingPreviousHTTPSApplicationPath
            )
            finishTransition(operationID: id, message: nil)
            return
        }

        let scheme = Self.schemes[index]
        if isSidekickDefault(for: scheme) {
            enableNextScheme(at: index + 1, operationID: id)
            return
        }

        transitionDescription = "Requesting permission for \(scheme.uppercased()) links…"
        notifyStateChange()
        workspace.setDefaultApplication(at: workspace.sidekickApplicationURL, forScheme: scheme) {
            [weak self] error in
            guard let self, self.operationID == id else { return }
            guard self.fallbackPathsMatchOperation else {
                self.finishTransition(
                    operationID: id,
                    message: "The saved browser changed while routing was being enabled."
                )
                return
            }
            let resolvedHandlerURL = self.workspace.defaultApplicationURL(forScheme: scheme)
            if let resolvedHandlerURL,
               Self.sameApplicationURL(resolvedHandlerURL, self.workspace.sidekickApplicationURL) {
                self.schemesChangedByEnableOperation.insert(scheme)
            }
            if error == nil,
               let resolvedHandlerURL,
               self.isOtherSidekickCopy(at: resolvedHandlerURL) {
                self.beginRestoreAfterEnableFailure(
                    operationID: id,
                    message: self.defaultChangeFailureMessage(for: scheme, error: nil)
                )
                return
            }
            guard self.enableDefaultsMatchOperation else {
                self.beginRestoreAfterEnableFailure(
                    operationID: id,
                    message: "A newer default browser choice was preserved."
                )
                return
            }
            guard error == nil, self.isSidekickDefault(for: scheme) else {
                let reason = self.defaultChangeFailureMessage(for: scheme, error: error)
                self.beginRestoreAfterEnableFailure(operationID: id, message: reason)
                return
            }
            self.schemesChangedByEnableOperation.insert(scheme)
            self.enableNextScheme(at: index + 1, operationID: id)
        }
    }

    private func defaultChangeFailureMessage(for scheme: String, error: Error?) -> String {
        let applicationPath = workspace.sidekickApplicationURL.path
        if let error {
            let details = error as NSError
            return "macOS refused the \(scheme.uppercased()) default change: " +
                "\(error.localizedDescription) (\(details.domain), code \(details.code)). Sidekick is at \(applicationPath)."
        }

        let currentHandlerURL = workspace.defaultApplicationURL(forScheme: scheme)
        if let currentHandlerURL {
            let currentPath = currentHandlerURL.path
            if isOtherSidekickCopy(at: currentHandlerURL) {
                return "macOS resolved the \(scheme.uppercased()) handler to another Sidekick copy at " +
                    "\(currentPath), while this running copy is at \(applicationPath). Both copies use the " +
                    "same bundle identifier, which macOS uses to identify URL handlers. Install and launch " +
                    "one Sidekick copy, then retry."
            }
            return "macOS returned no error, but Launch Services resolves \(scheme.uppercased()) " +
                "to \(currentPath). This Sidekick copy is at \(applicationPath). Check System " +
                "Settings > Desktop & Dock > Default web browser, then retry."
        }

        return "macOS returned no error, but no current handler could be resolved for " +
            "\(scheme.uppercased()). Sidekick is at \(applicationPath). Check System Settings > " +
            "Desktop & Dock > Default web browser, then retry."
    }

    private func isOtherSidekickCopy(at applicationURL: URL) -> Bool {
        guard !Self.sameApplicationURL(applicationURL, workspace.sidekickApplicationURL),
              let currentBundleIdentifier = workspace.bundleIdentifier(forApplicationAt: applicationURL),
              let sidekickBundleIdentifier = workspace.bundleIdentifier(
                forApplicationAt: workspace.sidekickApplicationURL
              ) else {
            return false
        }
        return currentBundleIdentifier.caseInsensitiveCompare(sidekickBundleIdentifier) == .orderedSame
    }

    private func beginRestoreAfterEnableFailure(operationID id: UUID, message: String) {
        guard self.operationID == id else { return }
        operationFallbackPaths = nil
        enableStartDefaultApplicationPaths = nil
        transitionTargetEnabled = false
        transitionDescription = "Routing was not enabled. Restoring the previous browser where possible…"
        stateMessage = message
        settings.setLinkRouting(
            enabled: false,
            previousHTTPPath: settings.linkRoutingPreviousHTTPApplicationPath,
            previousHTTPSPath: settings.linkRoutingPreviousHTTPSApplicationPath
        )
        restoreNextScheme(at: 0, operationID: id, onlyEnableChanges: true)
    }

    private func beginDisable() {
        operationFallbackPaths = nil
        enableStartDefaultApplicationPaths = nil
        schemesChangedByEnableOperation.removeAll()
        let id = UUID()
        operationID = id
        transitionTargetEnabled = false
        transitionDescription = "Restoring the previous browser where possible…"
        stateMessage = nil
        settings.setLinkRouting(
            enabled: false,
            previousHTTPPath: settings.linkRoutingPreviousHTTPApplicationPath,
            previousHTTPSPath: settings.linkRoutingPreviousHTTPSApplicationPath
        )
        notifyStateChange()
        restoreNextScheme(at: 0, operationID: id, onlyEnableChanges: false)
    }

    private func restoreNextScheme(at index: Int, operationID id: UUID, onlyEnableChanges: Bool) {
        guard self.operationID == id else { return }
        guard index < Self.schemes.count else {
            finishTransition(operationID: id, message: stateMessage)
            return
        }

        let scheme = Self.schemes[index]
        guard isSidekickDefault(for: scheme) else {
            updateFallbackPath(nil, for: scheme)
            restoreNextScheme(at: index + 1, operationID: id, onlyEnableChanges: onlyEnableChanges)
            return
        }

        if onlyEnableChanges && !schemesChangedByEnableOperation.contains(scheme) {
            restoreNextScheme(at: index + 1, operationID: id, onlyEnableChanges: onlyEnableChanges)
            return
        }

        guard let savedPath = fallbackPath(for: scheme) else {
            if stateMessage == nil {
                stateMessage = "Sidekick is still the default for \(scheme.uppercased()); there is no saved browser to restore."
            }
            restoreNextScheme(at: index + 1, operationID: id, onlyEnableChanges: onlyEnableChanges)
            return
        }

        let savedApplicationURL = URL(fileURLWithPath: savedPath, isDirectory: true)
        transitionDescription = "Restoring \(scheme.uppercased()) links…"
        notifyStateChange()
        workspace.setDefaultApplication(at: savedApplicationURL, forScheme: scheme) { [weak self] error in
            guard let self, self.operationID == id else { return }
            guard self.fallbackPath(for: scheme) == savedPath else {
                self.restoreNextScheme(at: index + 1, operationID: id, onlyEnableChanges: onlyEnableChanges)
                return
            }

            let currentURL = self.workspace.defaultApplicationURL(forScheme: scheme)
            if let currentURL, !self.isSidekickURL(currentURL) {
                self.updateFallbackPath(nil, for: scheme)
                if !Self.sameApplicationURL(currentURL, savedApplicationURL) {
                    self.stateMessage = "A newer default browser choice was preserved."
                }
            } else if self.isSidekickURL(currentURL) {
                let reason = error?.localizedDescription
                    ?? "Links will continue to go directly to the saved browser."
                self.stateMessage = "macOS kept Sidekick as the default. \(reason)"
            }
            self.restoreNextScheme(at: index + 1, operationID: id, onlyEnableChanges: onlyEnableChanges)
        }
    }

    private func finishTransition(operationID id: UUID, message: String?) {
        guard self.operationID == id else { return }
        operationID = nil
        operationFallbackPaths = nil
        enableStartDefaultApplicationPaths = nil
        schemesChangedByEnableOperation.removeAll()
        transitionDescription = nil
        transitionTargetEnabled = false
        stateMessage = message
        notifyStateChange()
    }

    private var fallbackPathsMatchOperation: Bool {
        guard let expected = operationFallbackPaths else { return true }
        return settings.linkRoutingPreviousHTTPApplicationPath == expected.http
            && settings.linkRoutingPreviousHTTPSApplicationPath == expected.https
    }

    private var enableDefaultsMatchOperation: Bool {
        guard let expected = enableStartDefaultApplicationPaths else { return true }
        return Self.schemes.allSatisfy { scheme in
            if schemesChangedByEnableOperation.contains(scheme) {
                return isSidekickDefault(for: scheme)
            }
            let expectedPath = scheme == "http" ? expected.http : expected.https
            let currentPath = workspace.defaultApplicationURL(forScheme: scheme)?.standardizedFileURL.path
            return currentPath == expectedPath
        }
    }

    private func fallbackPath(for scheme: String) -> String? {
        switch scheme {
        case "http":
            settings.linkRoutingPreviousHTTPApplicationPath
        case "https":
            settings.linkRoutingPreviousHTTPSApplicationPath
        default:
            nil
        }
    }

    private func updateFallbackPath(_ path: String?, for scheme: String) {
        let httpPath = scheme == "http" ? path : settings.linkRoutingPreviousHTTPApplicationPath
        let httpsPath = scheme == "https" ? path : settings.linkRoutingPreviousHTTPSApplicationPath
        settings.setLinkRouting(
            enabled: settings.linkRoutingEnabled,
            previousHTTPPath: httpPath,
            previousHTTPSPath: httpsPath
        )
    }

    func fallbackApplicationURL(for scheme: String) -> URL? {
        guard let path = fallbackPath(for: scheme) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    func isSidekickDefault(for scheme: String) -> Bool {
        guard let currentURL = workspace.defaultApplicationURL(forScheme: scheme) else { return false }
        return isSidekickURL(currentURL)
    }

    private func isSidekickURL(_ url: URL?) -> Bool {
        guard let url else { return false }
        return Self.sameApplicationURL(url, workspace.sidekickApplicationURL)
    }

    private static func sameApplicationURL(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.standardizedFileURL.path == rhs.standardizedFileURL.path
    }


    private func notifyStateChange() {
        onStateChange?()
    }

}
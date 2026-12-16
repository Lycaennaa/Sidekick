import AppKit
import Foundation
import Security
import os

@MainActor
enum FinderGatekeeperProcessIdentity {
    private static let gatekeeperRequirement = requirement(
        for: "com.apple.coreservices.uiagent"
    )

    static func isAuthenticatedGatekeeperAgent(processIdentifier: pid_t) -> Bool {
        guard let gatekeeperRequirement else { return false }
        return isSignedProcess(processIdentifier, requirement: gatekeeperRequirement)
    }

    static func isAppleSignedProcess(
        _ processIdentifier: pid_t,
        identifier: String
    ) -> Bool {
        guard let requirement = requirement(for: identifier) else { return false }
        return isSignedProcess(processIdentifier, requirement: requirement)
    }

    private static func requirement(for identifier: String) -> SecRequirement? {
        let text = "anchor apple and identifier = \"\(identifier)\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else {
            return nil
        }
        return requirement
    }

    private static func isSignedProcess(
        _ processIdentifier: pid_t,
        requirement: SecRequirement
    ) -> Bool {
        let attributes = [
            kSecGuestAttributePid as String: NSNumber(value: processIdentifier)
        ] as CFDictionary
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess,
              let code else {
            return false
        }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}

@MainActor
final class FinderGatekeeperAlertMonitor {
    private static let coreServicesUIAgentBundleIdentifier = "com.apple.coreservices.uiagent"

    typealias WarningHandler = (FinderGatekeeperWarning) -> Void
    typealias ProcessIdentifierProvider = () -> pid_t?
    typealias WarningReader = (pid_t) -> FinderGatekeeperWarning?
    typealias ProcessVerifier = @MainActor (pid_t) -> Bool

    private let workspace: NSWorkspace
    private let onWarning: WarningHandler
    private let gatekeeperProcessIdentifier: ProcessIdentifierProvider
    private let frontmostProcessIdentifier: ProcessIdentifierProvider
    private let readWarning: WarningReader
    private let isGatekeeperProcess: ProcessVerifier
    private var lastLoggedCandidateState: String?
    private(set) var isHandlingWarning = false

    init(
        workspace: NSWorkspace = .shared,
        onWarning: @escaping WarningHandler,
        gatekeeperProcessIdentifier: ProcessIdentifierProvider? = nil,
        frontmostProcessIdentifier: ProcessIdentifierProvider? = nil,
        isGatekeeperProcess: ProcessVerifier? = nil,
        readWarning: WarningReader? = nil
    ) {
        self.workspace = workspace
        self.onWarning = onWarning
        self.gatekeeperProcessIdentifier = gatekeeperProcessIdentifier ?? {
            workspace.runningApplications.first {
                Self.isGatekeeperUIAgent(bundleIdentifier: $0.bundleIdentifier)
                    && !$0.isTerminated
            }?.processIdentifier
        }
        self.frontmostProcessIdentifier = frontmostProcessIdentifier ?? {
            guard let application = workspace.frontmostApplication,
                  !application.isTerminated,
                  Self.isGatekeeperUIAgent(bundleIdentifier: application.bundleIdentifier) else {
                return nil
            }
            return application.processIdentifier
        }
        let processVerifier = isGatekeeperProcess ?? { processIdentifier in
            workspace.runningApplications.contains {
                $0.processIdentifier == processIdentifier
                    && Self.isGatekeeperUIAgent(bundleIdentifier: $0.bundleIdentifier)
                    && !$0.isTerminated
            } && FinderGatekeeperProcessIdentity.isAuthenticatedGatekeeperAgent(
                processIdentifier: processIdentifier
            )
        }
        self.isGatekeeperProcess = processVerifier
        self.readWarning = readWarning ?? { processIdentifier in
            FinderGatekeeperAlertReader.dismissGatekeeperWarning(
                in: processIdentifier,
                isGatekeeperProcess: processVerifier
            )
        }
    }

    static func isGatekeeperUIAgent(bundleIdentifier: String?) -> Bool {
        bundleIdentifier == coreServicesUIAgentBundleIdentifier
    }

    func inspect(
        finderProcessIdentifier: pid_t?,
        finderHasFocusedDialog: Bool
    ) -> Bool {
        guard !isHandlingWarning else { return true }
        let gatekeeperProcessID = gatekeeperProcessIdentifier()
        let frontmostProcessID = frontmostProcessIdentifier()
        let candidateProcessIdentifiers = [gatekeeperProcessID, frontmostProcessID].compactMap { $0 }
        let candidateDescription = candidateProcessIdentifiers
            .map { String($0) }
            .joined(separator: ",")
        let candidateState = "gatekeeperPID=\(gatekeeperProcessID.map { String($0) } ?? "none") "
            + "frontmostPID=\(frontmostProcessID.map { String($0) } ?? "none") "
            + "candidates=[\(candidateDescription)] "
            + "finderAttached=\(finderProcessIdentifier.map { String($0) } ?? "none") "
            + "finderDialog=\(finderHasFocusedDialog)"
        if lastLoggedCandidateState != candidateState {
            lastLoggedCandidateState = candidateState
            FinderOpenTrashAlertReader.logger.debug(
                "Gatekeeper poll state: \(candidateState, privacy: .public)"
            )
        }

        var inspectedProcessIdentifiers = Set<pid_t>()
        for processIdentifier in candidateProcessIdentifiers {
            guard inspectedProcessIdentifiers.insert(processIdentifier).inserted else { continue }
            if inspect(processIdentifier: processIdentifier) {
                return true
            }
        }
        return false
    }

    func inspect(processIdentifier: pid_t) -> Bool {
        guard !isHandlingWarning,
              isGatekeeperProcess(processIdentifier),
              let warning = readWarning(processIdentifier) else {
            return isHandlingWarning
        }
        isHandlingWarning = true
        defer { isHandlingWarning = false }
        FinderOpenTrashAlertReader.logger.info("Native Gatekeeper warning dismissed; handing off to Sidekick")
        onWarning(warning)
        return true
    }
}

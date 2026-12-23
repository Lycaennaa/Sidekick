import AppKit
import ApplicationServices
import Foundation
import os

@MainActor
final class FinderOpenTrashAlertMonitor {
    private let workspace: NSWorkspace
    private let onOpenTrashAlert: @MainActor @Sendable (URL) -> Void
    private let gatekeeperMonitor: FinderGatekeeperAlertMonitor
    private lazy var selectionMonitor = FinderSelectionObservationMonitor(workspace: workspace) { [weak self] in
        self?.accessibilityDidChange()
    }

    private var isStarted = false
    private var isHandlingAlert = false
    private var alertPollingTask: Task<Void, Never>?
    private var alertPollingGeneration: UInt64 = 0
    private let alertHandoff = FinderOpenTrashAlertHandoff()

    var isObservingFinder: Bool { selectionMonitor.isObservingFinder }
    var currentFinderProcessIdentifier: pid_t? { selectionMonitor.currentFinderProcessIdentifier }
    var cachedApplicationURL: URL? { selectionMonitor.cachedApplicationURL }

    init(
        workspace: NSWorkspace = .shared,
        onOpenTrashAlert: @escaping @MainActor @Sendable (URL) -> Void,
        onGatekeeperWarning: @escaping (FinderGatekeeperWarning) -> Void
    ) {
        self.workspace = workspace
        self.onOpenTrashAlert = onOpenTrashAlert
        gatekeeperMonitor = FinderGatekeeperAlertMonitor(
            workspace: workspace,
            onWarning: onGatekeeperWarning
        )
    }

    func cacheSelectedApplication(at applicationURL: URL) {
        selectionMonitor.cacheSelectedApplication(at: applicationURL)
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        FinderOpenTrashAlertReader.logger.info("Finder app alert monitor started")
        selectionMonitor.start()
        startAlertPolling()
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        alertHandoff.cancel()
        isHandlingAlert = false
        stopAlertPolling()
        selectionMonitor.stop()
    }

    func refreshAccessibilityAuthorization() {
        selectionMonitor.refreshAccessibilityAuthorization()
    }

    private func accessibilityDidChange() {
        guard !isHandlingAlert,
              !gatekeeperMonitor.isHandlingWarning,
              isStarted,
              let processIdentifier = currentFinderProcessIdentifier else {
            return
        }
        if gatekeeperMonitor.inspect(processIdentifier: processIdentifier) {
            return
        }

        guard let applicationURL = cachedApplicationURL,
              let matchedApplicationURL = FinderOpenTrashAlertReader.dismissOpenAppTrashAlert(
                in: processIdentifier,
                selectedApplicationURL: applicationURL
              ) else {
            return
        }
        handleFinderAlert(matchedApplicationURL)
    }

    private func startAlertPolling() {
        guard alertPollingTask == nil else { return }
        alertPollingGeneration &+= 1
        let generation = alertPollingGeneration
        alertPollingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
                guard let self,
                      !Task.isCancelled,
                      self.isStarted,
                      self.alertPollingGeneration == generation else {
                    return
                }
                self.pollFocusedFinderDialog()
            }
        }
    }

    private func stopAlertPolling() {
        alertPollingGeneration &+= 1
        alertPollingTask?.cancel()
        alertPollingTask = nil
    }

    func pollFocusedFinderDialog() {
        guard !isHandlingAlert,
              !gatekeeperMonitor.isHandlingWarning,
              isStarted else {
            return
        }
        if currentFinderProcessIdentifier == nil, AXIsProcessTrusted() {
            refreshAccessibilityAuthorization()
        }

        // The AX observer already reports window/sheet creation through
        // accessibilityDidChange(); the poll is only a fallback for
        // observers that failed to attach. When the observer is live
        // and Finder is not frontmost, no dialog can be waiting on us,
        // so skip the AX reads instead of waking every second.
        guard !selectionMonitor.isObservingFinder
                || workspace.frontmostApplication?.bundleIdentifier
                    == FinderSelectionObservationMonitor.finderBundleIdentifier else {
            return
        }

        let finderProcessIdentifier = currentFinderProcessIdentifier
        let finderHasFocusedDialog = finderProcessIdentifier.map {
            FinderAccessibilityDialogReader.hasFocusedDialog(in: $0)
        } ?? false
        selectionMonitor.prepareForAlertInspection(
            finderIsFrontmost: workspace.frontmostApplication?.bundleIdentifier
                == FinderSelectionObservationMonitor.finderBundleIdentifier,
            finderHasFocusedDialog: finderHasFocusedDialog
        )

        if gatekeeperMonitor.inspect(
            finderProcessIdentifier: finderProcessIdentifier,
            finderHasFocusedDialog: finderHasFocusedDialog
        ) {
            return
        }

        guard let finderProcessIdentifier, finderHasFocusedDialog else { return }
        let selectedApplicationURL = cachedApplicationURL
        guard let matchedApplicationURL = FinderOpenTrashAlertReader.dismissOpenAppTrashAlert(
            in: finderProcessIdentifier,
            selectedApplicationURL: selectedApplicationURL
        ) else {
            return
        }
        if cachedApplicationURL == nil {
            selectionMonitor.cacheMatchedApplication(at: matchedApplicationURL)
        }
        handleFinderAlert(matchedApplicationURL)
    }


    private func handleFinderAlert(_ applicationURL: URL) {
        guard !isHandlingAlert,
              let processIdentifier = currentFinderProcessIdentifier else {
            return
        }
        isHandlingAlert = true
        alertHandoff.waitForDialogToClose(
            for: applicationURL,
            processIdentifier: processIdentifier,
            isCurrent: { [weak self] in
                guard let self else { return false }
                return self.isStarted
                    && self.isHandlingAlert
                    && self.currentFinderProcessIdentifier == processIdentifier
            },
            onOpen: onOpenTrashAlert,
            onFinished: { [weak self] in
                self?.isHandlingAlert = false
            }
        )
    }
}

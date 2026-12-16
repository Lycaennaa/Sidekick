import AppKit
import Foundation

@MainActor
final class FinderCloseAndTrashController {
    typealias CompletionHandler = @MainActor (Result<URL, Error>) -> Void
    typealias CurrentApplicationTerminator = @MainActor (_ forceQuit: Bool) -> Void

    private struct FileIdentity: Equatable {
        let volumeNumber: UInt64
        let fileNumber: UInt64

        static func capture(at url: URL) -> FileIdentity? {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeDirectory,
                  let volumeNumber = (attributes[.systemNumber] as? NSNumber)?.uint64Value,
                  let fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value else {
                return nil
            }
            return FileIdentity(volumeNumber: volumeNumber, fileNumber: fileNumber)
        }
    }

    private enum PendingOperationPhase {
        case waitingForTermination(
            applications: [NSRunningApplication],
            observations: [NSKeyValueObservation],
            timeout: DispatchWorkItem
        )
        case recycling(afterSuccess: RecycleSuccessAction)
    }

    private enum RecycleSuccessAction {
        case none
        case terminateCurrentApplication(forceQuit: Bool)
    }

    private struct PendingOperation {
        let identifier: UUID
        let applicationURL: URL
        let identity: FileIdentity
        var phase: PendingOperationPhase
    }

    private enum OperationError: LocalizedError {
        case invalidApplication
        case applicationChanged
        case quitRequestFailed
        case applicationStayedOpen
        case anotherInstanceOpened
        case trashFailed

        var errorDescription: String? {
            switch self {
            case .invalidApplication:
                return "Sidekick couldn’t verify that this is an app bundle. Nothing was moved."
            case .applicationChanged:
                return "The app changed while Sidekick was waiting. Nothing was moved."
            case .quitRequestFailed:
                return "Sidekick couldn’t ask the app to quit. Nothing was moved."
            case .applicationStayedOpen:
                return "The app didn’t close within two minutes. Sidekick left it in place."
            case .anotherInstanceOpened:
                return "The app is still open. Sidekick left it in place."
            case .trashFailed:
                return "macOS couldn’t move the app to the Trash."
            }
        }
    }

    private static let terminationTimeout: TimeInterval = 120

    private let workspace: NSWorkspace
    private let confirmation: FinderCloseAndTrashConfirmationPresenter
    private let completion: CompletionHandler
    private var pendingConfirmations: [String: UUID] = [:]
    private var pendingOperations: [String: PendingOperation] = [:]
    private let currentProcessIdentifier: pid_t
    private let terminateCurrentApplication: CurrentApplicationTerminator

    init(
        workspace: NSWorkspace = .shared,
        confirmation: @escaping FinderCloseAndTrashConfirmationPresenter =
            FinderCloseAndTrashConfirmation.present,
        completion: @escaping CompletionHandler = FinderCloseAndTrashController.report,
        currentProcessIdentifier: pid_t = NSRunningApplication.current.processIdentifier,
        terminateCurrentApplication: @escaping CurrentApplicationTerminator = { forceQuit in
            if forceQuit {
                _ = NSRunningApplication.current.forceTerminate()
            } else {
                NSApp.terminate(nil)
            }
        }
    ) {
        self.workspace = workspace
        self.confirmation = confirmation
        self.completion = completion
        self.currentProcessIdentifier = currentProcessIdentifier
        self.terminateCurrentApplication = terminateCurrentApplication
    }

    func handle(_ requestURLs: [URL]) {
        for requestURL in requestURLs {
            guard let request = FinderCloseAndTrashRequestURL.request(from: requestURL) else {
                continue
            }
            handleApplication(at: request.applicationURL, forceQuit: request.forceQuit)
            return
        }
    }

    private func handleApplication(at applicationURL: URL, forceQuit: Bool) {
        let key = FinderRunningApplicationLookup.normalizedPath(applicationURL)
        guard pendingOperations[key] == nil else { return }
        guard pendingConfirmations[key] == nil else { return }
        guard FinderRunningApplicationLookup.isApplicationBundle(applicationURL),
              let identity = FileIdentity.capture(at: applicationURL) else {
            complete(.failure(OperationError.invalidApplication))
            return
        }

        let runningApplications = FinderRunningApplicationLookup.applications(at: applicationURL)
        let currentApplication = runningApplications.first {
            $0.processIdentifier == currentProcessIdentifier
        }
        let applicationName = runningApplications.first?.localizedName
            ?? Bundle(url: applicationURL)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? applicationURL.deletingPathExtension().lastPathComponent
        let action: FinderCloseAndTrashConfirmationContext.Action =
            forceQuit && !runningApplications.isEmpty ? .forceQuit : .closeNormally
        let context: FinderCloseAndTrashConfirmationContext
        if currentApplication != nil {
            context = .currentApplication(action: action)
        } else if !runningApplications.isEmpty {
            context = .runningApplication(name: applicationName, action: action)
        } else {
            context = .closedApplication(name: applicationName)
        }
        let confirmationIdentifier = UUID()
        pendingConfirmations[key] = confirmationIdentifier

        confirmation(context) { [weak self] didConfirm in
            guard let self,
                  self.pendingConfirmations[key] == confirmationIdentifier else {
                return
            }
            self.pendingConfirmations.removeValue(forKey: key)
            guard didConfirm else { return }
            self.continueAfterConfirmation(
                at: applicationURL,
                key: key,
                identity: identity,
                action: action
            )
        }
    }

    private func continueAfterConfirmation(
        at applicationURL: URL,
        key: String,
        identity: FileIdentity,
        action: FinderCloseAndTrashConfirmationContext.Action
    ) {
        guard FileIdentity.capture(at: applicationURL) == identity,
              FinderRunningApplicationLookup.isApplicationBundle(applicationURL) else {
            complete(.failure(OperationError.applicationChanged))
            return
        }

        let currentApplications = FinderRunningApplicationLookup.applications(at: applicationURL)
        if let currentApplication = currentApplications.first(where: {
            $0.processIdentifier == currentProcessIdentifier
        }) {
            guard currentApplications.count == 1 else {
                complete(.failure(OperationError.anotherInstanceOpened))
                return
            }
            recycleCurrentApplication(
                at: applicationURL,
                key: key,
                identity: identity,
                currentApplication: currentApplication,
                forceQuit: action == .forceQuit
            )
            return
        }

        beginOperation(
            for: applicationURL,
            key: key,
            identity: identity,
            applications: currentApplications,
            forceQuit: action == .forceQuit
        )
    }

    private func recycleCurrentApplication(
        at applicationURL: URL,
        key: String,
        identity: FileIdentity,
        currentApplication: NSRunningApplication,
        forceQuit: Bool
    ) {
        guard pendingOperations[key] == nil,
              currentApplication.processIdentifier == currentProcessIdentifier,
              !currentApplication.isTerminated else {
            complete(.failure(OperationError.applicationChanged))
            return
        }

        let identifier = UUID()
        pendingOperations[key] = PendingOperation(
            identifier: identifier,
            applicationURL: applicationURL,
            identity: identity,
            phase: .recycling(
                afterSuccess: .terminateCurrentApplication(forceQuit: forceQuit)
            )
        )
        recycleOperation(for: key, identifier: identifier)
    }

    private func beginOperation(
        for applicationURL: URL,
        key: String,
        identity: FileIdentity,
        applications: [NSRunningApplication],
        forceQuit: Bool
    ) {
        let identifier = UUID()
        let timeout = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.terminationTimedOut(for: key, identifier: identifier)
            }
        }
        let observations = applications.map { application in
            application.observe(\.isTerminated, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.applicationStateChanged(for: key, identifier: identifier)
                }
            }
        }
        pendingOperations[key] = PendingOperation(
            identifier: identifier,
            applicationURL: applicationURL,
            identity: identity,
            phase: .waitingForTermination(
                applications: applications,
                observations: observations,
                timeout: timeout
            )
        )

        for application in applications where !application.isTerminated {
            let terminationRequested = forceQuit
                ? application.forceTerminate()
                : application.terminate()
            guard terminationRequested || application.isTerminated else {
                finish(
                    for: key,
                    identifier: identifier,
                    with: .failure(OperationError.quitRequestFailed)
                )
                return
            }
        }

        guard !applications.isEmpty else {
            moveToTrash(for: key, identifier: identifier)
            return
        }

        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.terminationTimeout,
            execute: timeout
        )
        applicationStateChanged(for: key, identifier: identifier)
    }

    private func applicationStateChanged(for key: String, identifier: UUID) {
        guard let operation = pendingOperations[key],
              operation.identifier == identifier,
              case .waitingForTermination(let applications, _, _) = operation.phase,
              applications.allSatisfy(\.isTerminated) else {
            return
        }

        guard FinderRunningApplicationLookup.applications(at: operation.applicationURL).isEmpty else {
            finish(
                for: key,
                identifier: identifier,
                with: .failure(OperationError.anotherInstanceOpened)
            )
            return
        }
        moveToTrash(for: key, identifier: identifier)
    }

    private func terminationTimedOut(for key: String, identifier: UUID) {
        guard let operation = pendingOperations[key],
              operation.identifier == identifier,
              case .waitingForTermination(let applications, _, _) = operation.phase else {
            return
        }
        if applications.allSatisfy(\.isTerminated) {
            applicationStateChanged(for: key, identifier: identifier)
        } else {
            finish(
                for: key,
                identifier: identifier,
                with: .failure(OperationError.applicationStayedOpen)
            )
        }
    }

    private func moveToTrash(for key: String, identifier: UUID) {
        guard var operation = pendingOperations[key],
              operation.identifier == identifier,
              case .waitingForTermination(
                let applications,
                let observations,
                let timeout
              ) = operation.phase,
              applications.allSatisfy(\.isTerminated) else {
            return
        }
        guard FileIdentity.capture(at: operation.applicationURL) == operation.identity,
              FinderRunningApplicationLookup.isApplicationBundle(operation.applicationURL),
              FinderRunningApplicationLookup.applications(
                at: operation.applicationURL
              ).isEmpty else {
            finish(
                for: key,
                identifier: identifier,
                with: .failure(OperationError.applicationChanged)
            )
            return
        }

        operation.phase = .recycling(afterSuccess: .none)
        timeout.cancel()
        observations.forEach { $0.invalidate() }
        pendingOperations[key] = operation
        recycleOperation(for: key, identifier: identifier)
    }

    private func recycleOperation(for key: String, identifier: UUID) {
        guard let operation = pendingOperations[key],
              operation.identifier == identifier,
              case .recycling = operation.phase else {
            return
        }
        let applicationURL = operation.applicationURL
        workspace.recycle([applicationURL]) { [weak self] recycledItems, error in
            Task { @MainActor [weak self] in
                guard let self,
                      let operation = self.pendingOperations[key],
                      operation.identifier == identifier,
                      case .recycling(let successAction) = operation.phase else {
                    return
                }
                if let error {
                    self.finish(for: key, identifier: identifier, with: .failure(error))
                    return
                }
                guard let trashedURL = recycledItems[applicationURL] else {
                    self.finish(
                        for: key,
                        identifier: identifier,
                        with: .failure(OperationError.trashFailed)
                    )
                    return
                }

                self.finish(for: key, identifier: identifier, with: .success(trashedURL))
                if case .terminateCurrentApplication(let forceQuit) = successAction {
                    self.terminateCurrentApplication(forceQuit)
                }
            }
        }
    }

    private func finish(
        for key: String,
        identifier: UUID,
        with result: Result<URL, Error>
    ) {
        if let operation = pendingOperations[key],
           operation.identifier == identifier {
            pendingOperations.removeValue(forKey: key)
            if case .waitingForTermination(_, let observations, let timeout) = operation.phase {
                timeout.cancel()
                observations.forEach { $0.invalidate() }
            }
        }
        completion(result)
    }

    private func complete(_ result: Result<URL, Error>) {
        completion(result)
    }

    private static func report(_ result: Result<URL, Error>) {
        guard case .failure(let error) = result else { return }
        let alert = NSAlert()
        alert.messageText = "Couldn’t Move App to Trash"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        alert.runModal()
    }
}

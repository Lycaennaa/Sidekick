import Foundation

@MainActor
final class DiscordInstallerTaskOwner {
    enum TerminationBehavior: Equatable {
        case cancel
        case finish
    }

    struct TerminationRequest {
        let task: Task<Error?, Never>
        let shouldCancelCoordinatorOperation: Bool
    }

    private(set) var task: Task<Error?, Never>?
    private var terminationBehavior = TerminationBehavior.cancel
    var onStateChange: (() -> Void)?

    var isBusy: Bool { task != nil }
    var canCancel: Bool { isBusy && terminationBehavior == .cancel }

    @discardableResult
    func start(
        terminationBehavior: TerminationBehavior = .cancel,
        operation: @escaping @MainActor () async -> Error?
    ) -> Task<Error?, Never> {
        precondition(task == nil)
        self.terminationBehavior = terminationBehavior
        let task = Task { @MainActor [weak self] in
            let result = await operation()
            self?.task = nil
            self?.onStateChange?()
            return result
        }
        self.task = task
        onStateChange?()
        return task
    }

    func run<Value>(
        terminationBehavior: TerminationBehavior = .cancel,
        operation: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
        let resultBox = TaskResultBox<Value>()
        let task = start(terminationBehavior: terminationBehavior) {
            do {
                resultBox.result = .success(try await operation())
                return nil
            } catch {
                resultBox.result = .failure(error)
                return error
            }
        }
        if let error = await task.value {
            throw error
        }
        guard let result = resultBox.result else {
            throw DiscordInstallerTaskOwnerError.finishedWithoutResult
        }
        return try result.get()
    }

    func prepareForTermination() -> TerminationRequest? {
        guard let task else { return nil }
        let shouldCancel = terminationBehavior == .cancel
        if shouldCancel {
            task.cancel()
        }
        return TerminationRequest(
            task: task,
            shouldCancelCoordinatorOperation: shouldCancel
        )
    }

    func cancel() {
        guard canCancel else { return }
        task?.cancel()
    }
}

private enum DiscordInstallerTaskOwnerError: Error {
    case finishedWithoutResult
}

@MainActor
private final class TaskResultBox<Value> {
    var result: Result<Value, Error>?
}
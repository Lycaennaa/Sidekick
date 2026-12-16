import AppKit

@MainActor
final class FinderOpenTrashAlertHandoff {

    private var pendingTask: Task<Void, Never>?
    private var generation: UInt64 = 0

    func cancel() {
        generation &+= 1
        pendingTask?.cancel()
        pendingTask = nil
    }

    func waitForDialogToClose(
        for applicationURL: URL,
        processIdentifier: pid_t,
        isCurrent: @escaping @MainActor () -> Bool,
        onOpen: @escaping @MainActor (URL) -> Void,
        onFinished: @escaping @MainActor () -> Void
    ) {
        cancel()
        generation &+= 1
        let handoffGeneration = generation
        pendingTask = Task { @MainActor [weak self] in
            var alertDismissed = false
            for _ in 0..<20 {
                guard let self,
                      !Task.isCancelled,
                      self.generation == handoffGeneration else {
                    return
                }
                guard isCurrent() else {
                    self.pendingTask = nil
                    onFinished()
                    return
                }
                if !FinderAccessibilityDialogReader.hasFocusedDialog(in: processIdentifier) {
                    alertDismissed = true
                    break
                }
                do {
                    try await Task.sleep(for: .milliseconds(50))
                } catch {
                    return
                }
                guard !Task.isCancelled,
                      self.generation == handoffGeneration else {
                    return
                }
                guard isCurrent() else {
                    self.pendingTask = nil
                    onFinished()
                    return
                }
            }

            guard let self,
                  !Task.isCancelled,
                  self.generation == handoffGeneration else {
                return
            }
            guard isCurrent() else {
                self.pendingTask = nil
                onFinished()
                return
            }
            guard alertDismissed else {
                self.pendingTask = nil
                onFinished()
                return
            }

            do {
                try await Task.sleep(for: .milliseconds(100))
            } catch {
                return
            }
            guard !Task.isCancelled,
                  self.generation == handoffGeneration else {
                return
            }
            guard isCurrent() else {
                self.pendingTask = nil
                onFinished()
                return
            }

            self.pendingTask = nil
            onOpen(applicationURL)
            guard self.generation == handoffGeneration,
                  isCurrent() else {
                return
            }
            onFinished()
        }
    }
}
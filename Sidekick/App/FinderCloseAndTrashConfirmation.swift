import AppKit

typealias FinderCloseAndTrashConfirmationCompletion = @MainActor (Bool) -> Void
typealias FinderCloseAndTrashConfirmationPresenter = @MainActor (
    _ context: FinderCloseAndTrashConfirmationContext,
    _ completion: @escaping FinderCloseAndTrashConfirmationCompletion
) -> Void

enum FinderCloseAndTrashConfirmationContext {
    enum Action: Equatable {
        case closeNormally
        case forceQuit
    }

    case currentApplication(action: Action)
    case runningApplication(name: String, action: Action)
    case closedApplication(name: String)

    struct Copy {
        let message: String
        let details: String
        let actionTitle: String
    }

    var copy: Copy {
        switch self {
        case .currentApplication(action: .closeNormally):
            return Copy(
                message: "Move Sidekick to Trash and Quit?",
                details: "Sidekick will move its app bundle to the Trash, then quit.",
                actionTitle: "Move to Trash and Quit"
            )
        case .currentApplication(action: .forceQuit):
            return Copy(
                message: "Force Quit and Move Sidekick to Trash?",
                details: "Sidekick will move its app bundle to the Trash first, then be force quit. Unsaved changes may be lost.",
                actionTitle: "Force Quit and Move to Trash"
            )
        case .runningApplication(let name, .closeNormally):
            return Copy(
                message: "Close and Move \(name) to Trash?",
                details: "Sidekick will ask the app to quit normally. If it asks you to save changes, the app will move to the Trash only after it closes.",
                actionTitle: "Close and Move to Trash"
            )
        case .runningApplication(let name, .forceQuit):
            return Copy(
                message: "Force Quit and Move \(name) to Trash?",
                details: "Sidekick will force quit the app, then move it to the Trash. Unsaved changes may be lost.",
                actionTitle: "Force Quit and Move to Trash"
            )
        case .closedApplication(let name):
            return Copy(
                message: "Move \(name) to Trash?",
                details: "The app is already closed. Sidekick will move it to the Trash.",
                actionTitle: "Move to Trash"
            )
        }
    }
}

@MainActor
enum FinderCloseAndTrashConfirmation {
    private struct PendingPresentation {
        let context: FinderCloseAndTrashConfirmationContext
        let completion: FinderCloseAndTrashConfirmationCompletion
    }

    private static var activePanel: FinderCloseAndTrashConfirmationPanel?
    private static let maximumQueuedPresentations = 8
    private static var pendingPresentations: [PendingPresentation] = []

    static func present(
        _ context: FinderCloseAndTrashConfirmationContext,
        completion: @escaping FinderCloseAndTrashConfirmationCompletion
    ) {
        if activePanel == nil {
            presentNextIfNeeded()
        }
        guard pendingPresentations.count < maximumQueuedPresentations else {
            activePanel?.showQueueLimitReached()
            completion(false)
            return
        }
        pendingPresentations.append(
            PendingPresentation(context: context, completion: completion)
        )
        presentNextIfNeeded()
    }

    private static func presentNextIfNeeded() {
        guard activePanel == nil, !pendingPresentations.isEmpty else { return }
        let request = pendingPresentations.removeFirst()
        let copy = request.context.copy
        let panel = FinderCloseAndTrashConfirmationPanel(
            message: copy.message,
            details: copy.details,
            actionTitle: copy.actionTitle
        ) { confirmed in
            Self.activePanel = nil
            request.completion(confirmed)
            Self.presentNextIfNeeded()
        }
        activePanel = panel
        panel.present()
    }
}

@MainActor
private final class FinderCloseAndTrashConfirmationPanel: NSPanel, NSWindowDelegate {
    private var didFinish = false
    private var timeoutTask: Task<Void, Never>?
    private let completion: @MainActor (Bool) -> Void
    private let queueLimitNoticeLabel = NSTextField(
        labelWithString: "The prompt queue is full. This request was ignored."
    )

    init(
        message: String,
        details: String,
        actionTitle: String,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        self.completion = completion
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 260),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )

        title = "Sidekick"
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        delegate = self

        let titleLabel = NSTextField(labelWithString: message)
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.maximumNumberOfLines = 0
        titleLabel.lineBreakMode = .byWordWrapping

        let detailsLabel = NSTextField(wrappingLabelWithString: details)
        detailsLabel.maximumNumberOfLines = 0
        detailsLabel.lineBreakMode = .byWordWrapping

        let timeoutLabel = NSTextField(labelWithString: "This prompt closes automatically in 10 seconds.")
        timeoutLabel.font = .systemFont(ofSize: 12)
        timeoutLabel.textColor = .secondaryLabelColor

        queueLimitNoticeLabel.font = .systemFont(ofSize: 12)
        queueLimitNoticeLabel.textColor = .secondaryLabelColor
        queueLimitNoticeLabel.maximumNumberOfLines = 0
        queueLimitNoticeLabel.lineBreakMode = .byWordWrapping
        queueLimitNoticeLabel.isHidden = true
        let cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"

        let actionButton = NSButton(title: actionTitle, target: self, action: #selector(confirm))
        actionButton.bezelStyle = .rounded
        actionButton.keyEquivalent = "\r"

        let buttonRow = NSStackView(views: [NSView(), cancelButton, actionButton])
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.distribution = .fill
        buttonRow.spacing = 8
        buttonRow.views.first?.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let contentStack = NSStackView(
            views: [titleLabel, detailsLabel, queueLimitNoticeLabel, timeoutLabel, buttonRow]
        )
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.distribution = .fill
        contentStack.spacing = 12

        let content = NSView()
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            contentStack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            contentStack.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            contentStack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            buttonRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor)
        ])
        contentView = content
    }

    func showQueueLimitReached() {
        queueLimitNoticeLabel.isHidden = false
    }

    func present() {
        center()
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        timeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(10))
            } catch {
                return
            }
            self?.finish(confirmed: false, closeWindow: true)
        }
    }

    @objc private func confirm() {
        finish(confirmed: true, closeWindow: true)
    }

    @objc private func cancel() {
        finish(confirmed: false, closeWindow: true)
    }

    func windowWillClose(_ notification: Notification) {
        finish(confirmed: false, closeWindow: false)
    }

    private func finish(confirmed: Bool, closeWindow: Bool) {
        guard !didFinish else { return }
        didFinish = true
        timeoutTask?.cancel()
        timeoutTask = nil
        if closeWindow {
            close()
        }
        completion(confirmed)
    }
}

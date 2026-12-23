import AppKit

/// Pause / resume / clean-now controls for clipboard toasts. Owns its own
/// disclosure state and derives paused state from the controller status
/// closure, never from a private flag.
@MainActor
final class ClipboardPauseSettingsView: NSView {
    private let settings: AppSettings
    private let onPauseClipboardToasts: (TimeInterval?) -> Void
    private let onResumeClipboardToasts: () -> Void
    private let clipboardToastStatus: () -> ClipboardToastState.Status?
    private let onCleanMarkdownNow: () -> Void
    private let pausePopup = NSPopUpButton()
    private let resumeButton = NSButton(title: "Resume clipboard toasts", target: nil, action: nil)
    private let cleanMarkdownNowButton = NSButton(title: "Clean Markdown Clipboard Now", target: nil, action: nil)
    private var pauseLabel = NSTextField(labelWithString: "")
    private var pauseDisclosureButton: NSButton = NSButton()
    private var pauseBody: NSStackView = NSStackView()
    private var isPauseSectionExpanded = false

    init(
    settings: AppSettings,
    onPauseClipboardToasts: @escaping (TimeInterval?) -> Void,
    onResumeClipboardToasts: @escaping () -> Void,
    clipboardToastStatus: @escaping () -> ClipboardToastState.Status?,
    onCleanMarkdownNow: @escaping () -> Void
    ) {
        self.settings = settings
        self.onPauseClipboardToasts = onPauseClipboardToasts
        self.onResumeClipboardToasts = onResumeClipboardToasts
        self.clipboardToastStatus = clipboardToastStatus
        self.onCleanMarkdownNow = onCleanMarkdownNow
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let view = buildView()
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func refresh() {
        refreshPauseControls()
    }

    private func refreshPauseControls() {
        pausePopup.isEnabled = settings.clipboardToastAvailable
        let isPaused = clipboardToastStatus() == .paused
        resumeButton.isEnabled = isPaused
        pauseLabel.stringValue = isPaused ? "Clipboard toasts are paused" : ""
        cleanMarkdownNowButton.isEnabled = settings.markdownCleanupAvailable
    }

    @objc private func selectPause(_ sender: NSPopUpButton) {
        let interval = (sender.selectedItem?.representedObject as? NSNumber)?.doubleValue
        onPauseClipboardToasts(interval)
        refreshPauseControls()
    }

    @objc private func resumeClipboardToasts() {
        onResumeClipboardToasts()
        refreshPauseControls()
    }

    @objc private func cleanMarkdownNow() {
        guard settings.markdownCleanupAvailable else { return }
        onCleanMarkdownNow()
    }
    private func buildView() -> NSView {
        let title = NSTextField(labelWithString: "Pause clipboard toasts")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.alignment = .left
        let detail = NSTextField(
        wrappingLabelWithString: "Temporarily hide clipboard toast notifications."
        )
        detail.textColor = .secondaryLabelColor
        detail.alignment = .left
        let labels = NSStackView(views: [title, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 4
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let disclosure = NSButton()
        disclosure.bezelStyle = .disclosure
        disclosure.target = self
        disclosure.action = #selector(togglePauseSection)
        disclosure.setAccessibilityLabel("Toggle Pause clipboard toasts section")
        pauseDisclosureButton = disclosure
        let header = NSStackView(views: [disclosure, labels])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        header.setContentHuggingPriority(.defaultLow, for: .horizontal)
        pausePopup.target = self
        pausePopup.action = #selector(selectPause(_:))
        pausePopup.setAccessibilityLabel("Pause clipboard toasts")
        for option in ClipboardPauseOptions.all {
            pausePopup.addItem(withTitle: option.title)
            pausePopup.lastItem?.representedObject = option.interval.map(NSNumber.init(value:))
        }
        pausePopup.selectItem(at: 0)
        resumeButton.target = self
        resumeButton.action = #selector(resumeClipboardToasts)
        cleanMarkdownNowButton.target = self
        cleanMarkdownNowButton.action = #selector(cleanMarkdownNow)
        pauseLabel.textColor = .secondaryLabelColor
        let body = NSStackView(views: [pausePopup, pauseLabel, resumeButton, cleanMarkdownNowButton])
        pauseBody = body
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 12
        let stack = NSStackView(views: [header, body])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        updatePauseDisclosure()
        return stack
    }

    @objc private func togglePauseSection() {
        isPauseSectionExpanded.toggle()
        updatePauseDisclosure()
    }

    private func updatePauseDisclosure() {
        pauseDisclosureButton.title = isPauseSectionExpanded ? "▾" : "▸"
        pauseBody.isHidden = !isPauseSectionExpanded
    }
}

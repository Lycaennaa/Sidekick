import AppKit

/// "Don't Show Toast For" exclusion rows: every running app plus saved
/// exclusions, each with a toggle that persists immediately. The list is
/// collapsed by default so the page opens on the header alone.
@MainActor
final class ClipboardExcludedApplicationsView: NSView {
    private let settings: AppSettings
    private var exclusionRowsStack = NSStackView()
    private var disclosureButton = NSButton()
    private var isExpanded = false

    init(settings: AppSettings) {
        self.settings = settings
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

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // init runs before the view is attached, so the visibility-gated
        // running-app scan is skipped there. Re-sync once attached so a
        // first sidebar visit shows the same rows as a present() refresh.
        guard window != nil else { return }
        refresh()
    }

    func refresh() {
        let excluded = settings.excludedToastApplicationBundleIdentifiers
        var applicationsByBundleIdentifier: [String: String] = [:]
        // Defer the running-app scan until the page is on screen; it runs
        // from init and on every settings change otherwise.
        if window?.isVisible == true {
            for application in NSWorkspace.shared.runningApplications
            where application.activationPolicy != .prohibited {
                guard let bundleIdentifier = application.bundleIdentifier else { continue }
                applicationsByBundleIdentifier[bundleIdentifier] = application.localizedName
                ?? Self.applicationName(for: bundleIdentifier)
            }
        }
        // Saved exclusions are always surfaced, even before the first scan,
        // so a saved-but-not-running app stays visible and toggleable.
        for bundleIdentifier in excluded where applicationsByBundleIdentifier[bundleIdentifier] == nil {
            applicationsByBundleIdentifier[bundleIdentifier] = Self.applicationName(for: bundleIdentifier)
        }

        for subview in exclusionRowsStack.arrangedSubviews {
            exclusionRowsStack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }
        for (bundleIdentifier, name) in applicationsByBundleIdentifier.sorted(by: {
            $0.value.localizedCaseInsensitiveCompare($1.value) == .orderedAscending
        }) {
            let row = makeExcludedApplicationRow(bundleIdentifier: bundleIdentifier, name: name)
            exclusionRowsStack.addArrangedSubview(row)
        }
        if exclusionRowsStack.arrangedSubviews.isEmpty {
            let emptyLabel = NSTextField(wrappingLabelWithString: "No running apps.")
            emptyLabel.textColor = .secondaryLabelColor
            exclusionRowsStack.addArrangedSubview(emptyLabel)
        }

    }

    private func makeExcludedApplicationRow(bundleIdentifier: String, name: String) -> NSView {
        let titleLabel = NSTextField(labelWithString: name)
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.alignment = .left
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let toggle = NSSwitch()
        toggle.state = settings.excludedToastApplicationBundleIdentifiers.contains(bundleIdentifier) ? .on : .off
        toggle.target = self
        toggle.action = #selector(toggleExcludedApplication(_:))
        toggle.setAccessibilityLabel("Don't show toast for \(name)")
        toggle.identifier = NSUserInterfaceItemIdentifier(bundleIdentifier)
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = NSStackView(views: [titleLabel, toggle])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 18
        return row
    }

    @objc private func toggleExcludedApplication(_ sender: NSSwitch) {
        guard let bundleIdentifier = sender.identifier?.rawValue else { return }
        var excluded = settings.excludedToastApplicationBundleIdentifiers
        if excluded.contains(bundleIdentifier) {
            excluded.remove(bundleIdentifier)
        } else {
            excluded.insert(bundleIdentifier)
        }
        settings.excludedToastApplicationBundleIdentifiers = excluded
    }

    private static func applicationName(for bundleIdentifier: String) -> String {
        guard let applicationURL = NSWorkspace.shared.urlForApplication(
        withBundleIdentifier: bundleIdentifier
        ) else {
            return bundleIdentifier
        }
        let bundle = Bundle(url: applicationURL)
        return bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
        ?? applicationURL.deletingPathExtension().lastPathComponent
    }

    private func buildView() -> NSView {
        let title = NSTextField(wrappingLabelWithString: "Don't Show Toast For")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.alignment = .left
        let detail = NSTextField(
            wrappingLabelWithString: "Hide the toast when the app that caused the copy is one of these."
        )
        detail.textColor = .secondaryLabelColor
        detail.alignment = .left
        let labels = NSStackView(views: [title, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 4
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
        disclosureButton.bezelStyle = .disclosure
        disclosureButton.target = self
        disclosureButton.action = #selector(toggleExclusionsSection)
        disclosureButton.setAccessibilityLabel("Toggle Don't Show Toast For list")
        let header = NSStackView(views: [disclosureButton, labels])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        header.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [header, exclusionRowsStack])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        stack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        exclusionRowsStack.orientation = .vertical
        exclusionRowsStack.alignment = .leading
        exclusionRowsStack.spacing = 10
        exclusionRowsStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        exclusionRowsStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            exclusionRowsStack.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            exclusionRowsStack.trailingAnchor.constraint(equalTo: stack.trailingAnchor)
        ])
        updateDisclosure()
        return stack
    }

    @objc private func toggleExclusionsSection() {
        isExpanded.toggle()
        updateDisclosure()
    }

    private func updateDisclosure() {
        disclosureButton.title = isExpanded ? "▾" : "▸"
        exclusionRowsStack.isHidden = !isExpanded
    }
}

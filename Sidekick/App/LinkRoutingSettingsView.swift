import AppKit

@MainActor
final class LinkRoutingSettingsView: NSView {
    private let routingController: BrowserLinkRoutingController?
    private let settings: AppSettings
    private let browserCatalog = BrowserCatalog()
    private let routingSwitch = NSButton(
        checkboxWithTitle: "Route external links through Sidekick",
        target: nil,
        action: nil
    )
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let behaviorLabel = NSTextField(
        wrappingLabelWithString: "Sidekick removes known tracking parameters and expands supported redirects offline before you choose a browser."
    )
    private let browserList = NSStackView()

    init(routingController: BrowserLinkRoutingController?, settings: AppSettings) {
        self.routingController = routingController
        self.settings = settings
        super.init(frame: .zero)
        configureView()
        routingController?.onStateChange = { [weak self] in
            self?.refresh()
        }
        refresh()
        refreshBrowsers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func refresh() {
        guard let routingController else {
            routingSwitch.state = .off
            routingSwitch.isEnabled = false
            statusLabel.stringValue = "Link routing is unavailable because the bundled ClearURLs rules could not be loaded."
            return
        }

        routingSwitch.state = routingController.isRoutingEnabled || routingController.isEnabling ? .on : .off
        routingSwitch.isEnabled = !routingController.isChanging
        statusLabel.stringValue = routingController.statusDescription
    }

    private func configureView() {
        routingSwitch.target = self
        routingSwitch.action = #selector(routingSwitchChanged(_:))
        routingSwitch.font = .systemFont(ofSize: 14, weight: .medium)

        statusLabel.textColor = .secondaryLabelColor
        behaviorLabel.textColor = .secondaryLabelColor

        browserList.orientation = .vertical
        browserList.alignment = .leading
        browserList.spacing = 8

        let browserTitle = NSTextField(labelWithString: "Browsers shown in the picker")
        browserTitle.font = .systemFont(ofSize: 14, weight: .semibold)
        let refreshButton = NSButton(title: "Refresh", target: self, action: #selector(refreshBrowsersClicked))
        refreshButton.bezelStyle = .rounded
        let browserHeader = NSStackView(views: [browserTitle, NSView(), refreshButton])
        browserHeader.orientation = .horizontal
        browserHeader.alignment = .centerY

        let stack = NSStackView(views: [routingSwitch, statusLabel, behaviorLabel, browserHeader, browserList])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            statusLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 620),
            behaviorLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 620),
            browserList.widthAnchor.constraint(lessThanOrEqualToConstant: 620)
        ])
    }

    private func refreshBrowsers() {
        browserList.arrangedSubviews.forEach { view in
            browserList.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let applications = browserCatalog.discover()
        guard !applications.isEmpty else {
            browserList.addArrangedSubview(NSTextField(labelWithString: "No supported browsers were found."))
            return
        }

        for application in applications {
            let checkbox = NSButton(
                checkboxWithTitle: application.name,
                target: self,
                action: #selector(browserVisibilityChanged(_:))
            )
            checkbox.identifier = NSUserInterfaceItemIdentifier(application.bundleIdentifier)
            checkbox.state = settings.isLinkRoutingBrowserVisible(bundleIdentifier: application.bundleIdentifier)
                ? .on
                : .off
            let icon = NSWorkspace.shared.icon(forFile: application.applicationURL.path)
            icon.size = NSSize(width: 24, height: 24)
            checkbox.image = icon
            checkbox.imagePosition = .imageLeading
            checkbox.alignment = .left
            checkbox.setAccessibilityLabel("Show \(application.name) in the browser picker")
            browserList.addArrangedSubview(checkbox)
        }
    }

    @objc private func routingSwitchChanged(_ sender: NSButton) {
        routingController?.setEnabled(sender.state == .on)
    }

    @objc private func browserVisibilityChanged(_ sender: NSButton) {
        guard let bundleIdentifier = sender.identifier?.rawValue else { return }
        settings.setLinkRoutingBrowserVisible(
            sender.state == .on,
            bundleIdentifier: bundleIdentifier
        )
    }

    @objc private func refreshBrowsersClicked() {
        refreshBrowsers()
    }
}

import AppKit

@MainActor
final class BrowserLinkPickerController: NSWindowController, NSWindowDelegate {
    private static let preferredBarWidth: CGFloat = 920
    private static let minimumBarWidth: CGFloat = 480
    private static let browserIconSize: CGFloat = 76
    private static let browserItemHeight: CGFloat = 136
    private static let browserStripHeight: CGFloat = 142
    private static let browserItemWidth: CGFloat = 112
    private static let browserItemGap: CGFloat = 14
    private static let dismissalTimeoutNanoseconds: UInt64 = 5_000_000_000
    static let interactionEventMask: NSEvent.EventTypeMask = [
        .keyDown,
        .leftMouseDown,
        .rightMouseDown,
        .otherMouseDown,
        .scrollWheel
    ]
    private static func barHeight(for links: [URL], width: CGFloat) -> CGFloat {
        let charactersPerLine = max(1, Int((width - 36) / 6.6))
        let longestLineCount = links.map { link in
            min(4, max(1, (link.absoluteString.count + charactersPerLine - 1) / charactersPerLine))
        }.max() ?? 1
        let linkHeight = max(30, CGFloat(longestLineCount) * 14 + 4)
        let hasNavigation = links.count > 1
        let arrangedViewCount = hasNavigation ? 5 : 4
        return 15 + 19 + (hasNavigation ? 24 : 0) + linkHeight
            + browserStripHeight + 28 + CGFloat(arrangedViewCount - 1) * 6 + 13 + 4
    }

    static func panelSize(for links: [URL], applicationCount: Int, visibleFrame: NSRect) -> NSSize {
        let availableWidth = max(1, visibleFrame.width - 32)
        let availableHeight = max(1, visibleFrame.height - 32)
        let browserCountWidth = CGFloat(min(max(applicationCount, 1), 7))
            * (Self.browserItemWidth + Self.browserItemGap) + 52
        let requestedWidth = max(
            Self.minimumBarWidth,
            min(Self.preferredBarWidth, browserCountWidth)
        )
        let width = min(requestedWidth, availableWidth)
        let height = min(Self.barHeight(for: links, width: width), availableHeight)
        return NSSize(width: width, height: height)
    }

    static func panelOrigin(
        near cursor: NSPoint,
        panelSize: NSSize,
        visibleFrame: NSRect,
        gap: CGFloat = 12
    ) -> NSPoint {
        let maximumX = max(visibleFrame.minX, visibleFrame.maxX - panelSize.width)
        let horizontalOrigin = min(max(cursor.x - panelSize.width / 2, visibleFrame.minX), maximumX)
        let belowY = cursor.y - gap - panelSize.height
        let aboveY = cursor.y + gap
        let maximumY = max(visibleFrame.minY, visibleFrame.maxY - panelSize.height)
        let verticalOrigin: CGFloat
        if belowY >= visibleFrame.minY {
            verticalOrigin = belowY
        } else if aboveY + panelSize.height <= visibleFrame.maxY {
            verticalOrigin = aboveY
        } else {
            verticalOrigin = min(max(cursor.y - panelSize.height / 2, visibleFrame.minY), maximumY)
        }
        return NSPoint(x: horizontalOrigin, y: verticalOrigin)
    }

    private let links: [URL]
    private let applications: [BrowserApplication]
    private let destinationChoices: [BrowserDestination]
    private var selections: [BrowserDestination?]
    private var activeLinkIndex = 0
    private var onCompletion: (([BrowserDestination]?) -> Void)?
    private var didComplete = false
    private let waitForDismissalTimeout: @MainActor (UInt64) async throws -> Void

    private let linkPositionLabel = NSTextField(labelWithString: "")
    private let activeLinkLabel = NSTextField(wrappingLabelWithString: "")
    private let selectionStatusLabel = NSTextField(labelWithString: "")
    private let previousLinkButton = NSButton(title: "‹", target: nil, action: nil)
    private let nextLinkButton = NSButton(title: "›", target: nil, action: nil)
    private let openButton = NSButton(title: "Open Links", target: nil, action: nil)
    private var interactionMonitor: Any?
    private var dismissalTask: Task<Void, Never>?

    init(
        links: [URL],
        applications: [BrowserApplication],
        waitForDismissalTimeout: @escaping @MainActor (UInt64) async throws -> Void = {
            try await Task.sleep(nanoseconds: $0)
        },
        onCompletion: @escaping ([BrowserDestination]?) -> Void
    ) {
        self.links = links
        self.applications = applications
        destinationChoices = applications.flatMap(\.destinations)
        selections = Array(repeating: nil, count: links.count)
        self.onCompletion = onCompletion
        self.waitForDismissalTimeout = waitForDismissalTimeout

        let cursor = NSEvent.mouseLocation
        let pointerScreen = NSScreen.screens.first(where: { $0.frame.contains(cursor) }) ?? NSScreen.main
        let visibleFrame = pointerScreen?.visibleFrame ?? NSRect(
            x: cursor.x - 512,
            y: cursor.y - 384,
            width: 1_024,
            height: 768
        )
        let panelSize = Self.panelSize(
            for: links,
            applicationCount: applications.count,
            visibleFrame: visibleFrame
        )
        let panel = BrowserPickerPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.animationBehavior = .utilityWindow
        let origin = Self.panelOrigin(near: cursor, panelSize: panelSize, visibleFrame: visibleFrame)
        panel.setFrameOrigin(origin)

        super.init(window: panel)
        panel.delegate = self
        configureContent(in: panel)
        refreshLinkState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        installInteractionMonitor()
        window?.orderFrontInvisibleInTests(makeKey: true)
        resetDismissalTimeout()
    }

    func windowWillClose(_ notification: Notification) {
        finish(with: nil)
    }

    private func configureContent(in panel: NSPanel) {
        let contentView = PickerSurfaceView(frame: panel.contentView?.bounds ?? .zero)
        contentView.autoresizingMask = [.width, .height]
        panel.contentView = contentView

        let title = NSTextField(labelWithString: links.count > 1 ? "Choose where each link should open" : "Open link with")
        title.font = .systemFont(ofSize: 16, weight: .semibold)
        title.textColor = AppTheme.primaryText


        configureNavigationControls()

        activeLinkLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        activeLinkLabel.textColor = AppTheme.primaryText
        activeLinkLabel.lineBreakMode = .byCharWrapping
        activeLinkLabel.usesSingleLineMode = false
        activeLinkLabel.maximumNumberOfLines = 4
        activeLinkLabel.identifier = NSUserInterfaceItemIdentifier("active-link")
        activeLinkLabel.setAccessibilityLabel("Cleaned destination")
        activeLinkLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        selectionStatusLabel.font = .systemFont(ofSize: 11)
        selectionStatusLabel.textColor = AppTheme.secondaryText

        let browserScrollView = NSScrollView()
        browserScrollView.translatesAutoresizingMaskIntoConstraints = false
        browserScrollView.hasHorizontalScroller = true
        browserScrollView.hasVerticalScroller = false
        browserScrollView.autohidesScrollers = true
        browserScrollView.borderType = .noBorder
        browserScrollView.drawsBackground = false
        browserScrollView.horizontalScrollElasticity = .allowed
        browserScrollView.documentView = makeBrowserStrip()

        let cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancelSelection))
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.setAccessibilityLabel("Cancel link routing")

        openButton.target = self
        openButton.action = #selector(openSelection)
        openButton.keyEquivalent = "\r"
        openButton.isHidden = links.count < 2
        openButton.isEnabled = false

        let footer = NSStackView(views: [cancelButton, NSView(), selectionStatusLabel, openButton])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 10
        footer.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [
            title,
            makeLinkNavigation(),
            activeLinkLabel,
            browserScrollView,
            footer
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 15),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -13),
            title.widthAnchor.constraint(equalTo: stack.widthAnchor),
            linkPositionLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
            activeLinkLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            activeLinkLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 30),
            browserScrollView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            browserScrollView.heightAnchor.constraint(equalToConstant: Self.browserStripHeight),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor),
            openButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 112)
        ])
    }

    private func configureNavigationControls() {
        previousLinkButton.bezelStyle = .rounded
        previousLinkButton.target = self
        previousLinkButton.action = #selector(previousLinkClicked)
        previousLinkButton.setAccessibilityLabel("Previous link")

        nextLinkButton.bezelStyle = .rounded
        nextLinkButton.target = self
        nextLinkButton.action = #selector(nextLinkClicked)
        nextLinkButton.setAccessibilityLabel("Next link")

        linkPositionLabel.font = .systemFont(ofSize: 11, weight: .medium)
        linkPositionLabel.textColor = AppTheme.secondaryText
        linkPositionLabel.alignment = .center
    }

    private func makeLinkNavigation() -> NSView {
        let navigation = NSStackView(views: [previousLinkButton, linkPositionLabel, nextLinkButton])
        navigation.orientation = .horizontal
        navigation.alignment = .centerY
        navigation.spacing = 7
        navigation.isHidden = links.count < 2
        return navigation
    }

    private func makeBrowserStrip() -> NSView {
        let itemCount = max(1, applications.count)
        let width = CGFloat(itemCount) * Self.browserItemWidth
            + CGFloat(itemCount - 1) * Self.browserItemGap
        let strip = PickerStripView(frame: NSRect(x: 0, y: 0, width: width, height: Self.browserItemHeight))

        guard !applications.isEmpty else {
            let message = NSTextField(labelWithString: "No supported browsers are available.")
            message.textColor = AppTheme.secondaryText
            message.frame = NSRect(x: 12, y: 56, width: max(260, width - 24), height: 22)
            strip.addSubview(message)
            return strip
        }

        for (index, application) in applications.enumerated() {
            let itemOriginX = CGFloat(index) * (Self.browserItemWidth + Self.browserItemGap)
            let item = PickerBrowserItemView(frame: NSRect(x: itemOriginX, y: 0, width: Self.browserItemWidth, height: Self.browserItemHeight))
            item.wantsLayer = true

            let defaultDestination = BrowserDestination(browser: application, destination: .browser)
            let iconButton = makeDestinationButton(
                for: defaultDestination,
                destinationIndex: destinationChoices.firstIndex(of: defaultDestination) ?? 0
            )
            let icon = NSWorkspace.shared.icon(forFile: application.applicationURL.path)
            icon.size = NSSize(width: Self.browserIconSize, height: Self.browserIconSize)
            iconButton.image = icon
            iconButton.imagePosition = .imageOnly
            iconButton.imageScaling = .scaleProportionallyUpOrDown
            iconButton.frame = NSRect(
                x: (Self.browserItemWidth - Self.browserIconSize) / 2,
                y: 1,
                width: Self.browserIconSize,
                height: Self.browserIconSize
            )
            iconButton.identifier = NSUserInterfaceItemIdentifier("browser-icon-\(index)")
            iconButton.toolTip = "Open in \(application.name)"
            item.addSubview(iconButton)

            let nameLabel = NSTextField(wrappingLabelWithString: application.name)
            nameLabel.font = .systemFont(ofSize: 11, weight: .medium)
            nameLabel.textColor = AppTheme.primaryText
            nameLabel.alignment = .center
            nameLabel.lineBreakMode = .byWordWrapping
            nameLabel.maximumNumberOfLines = 2
            nameLabel.toolTip = application.name
            nameLabel.frame = NSRect(
                x: 2,
                y: Self.browserIconSize + 5,
                width: Self.browserItemWidth - 4,
                height: 26
            )
            item.addSubview(nameLabel)

            if let privateDestination = application.destinations.first(where: {
                $0.destination == .privateWindow
            }) {
                let privateIndex = destinationChoices.firstIndex(of: privateDestination) ?? 0
                let privateButton = makeDestinationButton(
                    for: privateDestination,
                    destinationIndex: privateIndex
                )
                privateButton.title = "Private"
                privateButton.image = NSImage(
                    systemSymbolName: "eye.slash",
                    accessibilityDescription: "Private"
                )
                privateButton.imagePosition = .imageLeading
                privateButton.image?.size = NSSize(width: 12, height: 12)
                privateButton.controlSize = .small
                privateButton.font = .systemFont(ofSize: 10, weight: .medium)
                privateButton.bezelStyle = .rounded
                privateButton.frame = NSRect(
                    x: 10,
                    y: Self.browserIconSize + 33,
                    width: Self.browserItemWidth - 20,
                    height: 23
                )
                privateButton.toolTip = "Open in \(application.name) Private"
                privateButton.setAccessibilityLabel("\(application.name), Private")
                item.addSubview(privateButton)
            }

            strip.addSubview(item)
        }
        return strip
    }

    private func makeDestinationButton(
        for destination: BrowserDestination,
        destinationIndex: Int
    ) -> NSButton {
        let button = NSButton(title: "", target: self, action: #selector(destinationClicked(_:)))
        button.tag = destinationIndex
        button.identifier = NSUserInterfaceItemIdentifier("browser-destination-\(destinationIndex)")
        button.isBordered = false
        button.setAccessibilityLabel("\(destination.browser.name), \(destination.title)")
        return button
    }

    @objc private func destinationClicked(_ sender: NSButton) {
        chooseDestination(sender.tag)
    }

    @objc private func previousLinkClicked() {
        moveActiveLink(by: -1)
    }

    @objc private func nextLinkClicked() {
        moveActiveLink(by: 1)
    }

    @objc private func cancelSelection() {
        finish(with: nil)
    }
    func cancel() {
        finish(with: nil)
    }

    @objc private func openSelection() {
        guard links.count > 1,
              selections.count == links.count,
              selections.allSatisfy({ $0 != nil }) else {
            return
        }
        finish(with: selections.compactMap { $0 })
    }

    private func chooseDestination(_ index: Int) {
        guard destinationChoices.indices.contains(index),
              selections.indices.contains(activeLinkIndex) else {
            return
        }
        let destination = destinationChoices[index]
        guard links.count > 1 else {
            finish(with: [destination])
            return
        }

        selections[activeLinkIndex] = destination
        if let nextUnassigned = selections.indices.first(where: { selections[$0] == nil }) {
            activeLinkIndex = nextUnassigned
        }
        refreshLinkState()
    }

    private func refreshLinkState() {
        guard links.indices.contains(activeLinkIndex) else {
            activeLinkLabel.stringValue = ""
            selectionStatusLabel.stringValue = ""
            return
        }

        activeLinkLabel.stringValue = links[activeLinkIndex].absoluteString
        previousLinkButton.isEnabled = activeLinkIndex > 0
        nextLinkButton.isEnabled = activeLinkIndex + 1 < links.count

        if links.count > 1 {
            linkPositionLabel.stringValue = "Link \(activeLinkIndex + 1) of \(links.count)"
            let assignedCount = selections.compactMap { $0 }.count
            selectionStatusLabel.stringValue = assignedCount == links.count
                ? "All links assigned"
                : "\(assignedCount) of \(links.count) assigned"
            openButton.isEnabled = assignedCount == links.count
        } else {
            selectionStatusLabel.stringValue = "Choose a browser or Private."
        }
    }

    private func moveActiveLink(by offset: Int) {
        guard links.count > 1 else { return }
        activeLinkIndex = min(max(activeLinkIndex + offset, 0), links.count - 1)
        refreshLinkState()
    }

    private func installInteractionMonitor() {
        guard interactionMonitor == nil else { return }
        interactionMonitor = NSEvent.addLocalMonitorForEvents(
            matching: Self.interactionEventMask
        ) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            self.resetDismissalTimeout()
            guard event.type == .keyDown, self.handleKeyDown(event) else { return event }
            return nil
        }
    }

    private func resetDismissalTimeout() {
        dismissalTask?.cancel()
        let waitForDismissalTimeout = self.waitForDismissalTimeout
        dismissalTask = Task { [weak self] in
            try? await waitForDismissalTimeout(Self.dismissalTimeoutNanoseconds)
            guard !Task.isCancelled, let self else { return }
            self.finish(with: nil)
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 53:
            cancelSelection()
            return true
        case 36, 76:
            openSelection()
            return links.count > 1
        case 123, 126:
            moveActiveLink(by: -1)
            return links.count > 1
        case 124, 125:
            moveActiveLink(by: 1)
            return links.count > 1
        default:
            guard let value = event.charactersIgnoringModifiers?.first?.wholeNumberValue,
                  (1...9).contains(value),
                  destinationChoices.indices.contains(value - 1) else {
                return false
            }
            chooseDestination(value - 1)
            return true
        }
    }

    private func finish(with selection: [BrowserDestination]?) {
        guard !didComplete else { return }
        didComplete = true
        dismissalTask?.cancel()
        dismissalTask = nil
        if let interactionMonitor {
            NSEvent.removeMonitor(interactionMonitor)
            self.interactionMonitor = nil
        }
        let completion = onCompletion
        onCompletion = nil
        window?.close()
        completion?(selection)
    }
}

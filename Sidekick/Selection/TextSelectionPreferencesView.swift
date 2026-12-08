import AppKit

@MainActor
final class TextSelectionPreferencesView: NSView {
    private let settings: AppSettings
    private let wordsButton = NSButton(checkboxWithTitle: "Words", target: nil, action: nil)
    private let charactersButton = NSButton(checkboxWithTitle: "Characters", target: nil, action: nil)
    private let tokensButton = NSButton(checkboxWithTitle: "Tokens", target: nil, action: nil)
    private let actionPreferencesStack = NSStackView()
    private let searchEnginePopUp = NSPopUpButton()
    private let runningApplicationsStack = NSStackView()
    private struct ActionControls {
        let row: NSStackView
        let checkbox: NSButton
        let moveUp: NSButton
        let moveDown: NSButton
    }

    private var actionControls: [TextSelectionAction: ActionControls] = [:]
    private var displayedActionOrder: [TextSelectionAction] = []

    init(settings: AppSettings) {
        self.settings = settings
        super.init(frame: .zero)
        configureControls()
        buildActionControls()
        buildInterface()
        refresh()
        observeRunningApplications()
    }


    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func refresh() {
        wordsButton.state = settings.selectionWordCountsEnabled ? .on : .off
        charactersButton.state = settings.selectionCharacterCountsEnabled ? .on : .off
        tokensButton.state = settings.selectionTokenCountsEnabled ? .on : .off
        searchEnginePopUp.selectItem(withTitle: settings.selectionSearchEngine.title)
        refreshActionPreferences()
    }

    private func configureControls() {
        wordsButton.identifier = NSUserInterfaceItemIdentifier("TextSelection.Words")
        wordsButton.target = self
        wordsButton.action = #selector(wordCountChanged)
        charactersButton.identifier = NSUserInterfaceItemIdentifier("TextSelection.Characters")
        charactersButton.target = self
        charactersButton.action = #selector(characterCountChanged)
        tokensButton.identifier = NSUserInterfaceItemIdentifier("TextSelection.Tokens")
        tokensButton.target = self
        tokensButton.action = #selector(tokenCountChanged)

        actionPreferencesStack.orientation = .vertical
        actionPreferencesStack.alignment = .leading
        actionPreferencesStack.spacing = 4
        actionPreferencesStack.identifier = NSUserInterfaceItemIdentifier("TextSelection.ActionPreferences")

        for engine in TextSelectionSearchEngine.allCases {
            searchEnginePopUp.addItem(withTitle: engine.title)
            searchEnginePopUp.lastItem?.representedObject = engine.rawValue
        }
        searchEnginePopUp.target = self
        searchEnginePopUp.action = #selector(searchEngineChanged)

        runningApplicationsStack.orientation = .vertical
        runningApplicationsStack.alignment = .leading
        runningApplicationsStack.spacing = 6
        runningApplicationsStack.identifier = NSUserInterfaceItemIdentifier("TextSelection.RunningApplications")
    }

    private func buildInterface() {
        let featureDescription = NSTextField(
            wrappingLabelWithString: "After you release a text selection in another app, " +
                "Sidekick shows a compact toolbar with local counts and actions like Copy, Cut, Search, " +
                "or opening a selected path in Finder."
        )
        featureDescription.textColor = .secondaryLabelColor
        let heading = NSTextField(labelWithString: "Selection Counts")
        heading.font = .systemFont(ofSize: 16, weight: .semibold)
        let explanation = NSTextField(
            wrappingLabelWithString: "Choose which local counts appear beside a text selection."
        )
        explanation.textColor = .secondaryLabelColor

        let metrics = NSStackView(views: [wordsButton, charactersButton, tokensButton])
        metrics.orientation = .horizontal
        metrics.alignment = .centerY
        metrics.spacing = 16

        let actionsHeading = NSTextField(labelWithString: "Selection Actions")
        actionsHeading.font = .systemFont(ofSize: 13, weight: .medium)
        let actionsExplanation = NSTextField(
            wrappingLabelWithString: "Choose which actions appear and adjust their order."
        )
        actionsExplanation.textColor = .secondaryLabelColor

        let searchEngineLabel = NSTextField(labelWithString: "Search engine")
        let searchEngineControls = NSStackView(views: [searchEngineLabel, searchEnginePopUp])
        searchEngineControls.orientation = .horizontal
        searchEngineControls.alignment = .centerY
        searchEngineControls.spacing = 10

        let exclusionsHeading = NSTextField(labelWithString: "Exclude popups in open apps")
        exclusionsHeading.font = .systemFont(ofSize: 13, weight: .medium)
        let exclusionExplanation = NSTextField(
            wrappingLabelWithString: "Only apps currently running are listed here."
        )
        exclusionExplanation.textColor = .secondaryLabelColor

        let stack = NSStackView(views: [
            featureDescription,
            heading,
            explanation,
            metrics,
            actionsHeading,
            actionsExplanation,
            actionPreferencesStack,
            searchEngineControls,
            exclusionsHeading,
            exclusionExplanation,
            runningApplicationsStack
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        searchEnginePopUp.widthAnchor.constraint(equalToConstant: 180).isActive = true
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            actionPreferencesStack.widthAnchor.constraint(equalTo: stack.widthAnchor),
            runningApplicationsStack.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    private func buildActionControls() {
        let order = settings.selectionActionOrder
        for action in order {
            let checkbox = NSButton(
                checkboxWithTitle: action.title,
                target: self,
                action: #selector(actionVisibilityChanged(_:))
            )
            checkbox.identifier = NSUserInterfaceItemIdentifier(action.rawValue)

            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let moveUp = NSButton(title: "↑", target: self, action: #selector(moveAction(_:)))
            moveUp.identifier = NSUserInterfaceItemIdentifier(action.rawValue)
            moveUp.tag = -1
            moveUp.toolTip = "Move \(action.title) up"

            let moveDown = NSButton(title: "↓", target: self, action: #selector(moveAction(_:)))
            moveDown.identifier = NSUserInterfaceItemIdentifier(action.rawValue)
            moveDown.tag = 1
            moveDown.toolTip = "Move \(action.title) down"

            let row = NSStackView(views: [checkbox, spacer, moveUp, moveDown])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 6
            actionPreferencesStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: actionPreferencesStack.widthAnchor).isActive = true
            actionControls[action] = ActionControls(
                row: row,
                checkbox: checkbox,
                moveUp: moveUp,
                moveDown: moveDown
            )
        }
        displayedActionOrder = order
    }

    private func refreshActionPreferences() {
        let order = settings.selectionActionOrder
        if order != displayedActionOrder {
            for row in actionPreferencesStack.arrangedSubviews {
                actionPreferencesStack.removeArrangedSubview(row)
            }
            for action in order {
                guard let controls = actionControls[action] else { continue }
                actionPreferencesStack.addArrangedSubview(controls.row)
            }
            displayedActionOrder = order
        }

        let enabledActions = settings.selectionEnabledActions
        for (index, action) in order.enumerated() {
            guard let controls = actionControls[action] else { continue }
            controls.checkbox.state = enabledActions.contains(action) ? .on : .off
            controls.moveUp.isEnabled = index > 0
            controls.moveDown.isEnabled = index < order.count - 1
        }
    }

    func refreshRunningApplications() {
        for view in runningApplicationsStack.arrangedSubviews {
            runningApplicationsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        var applicationsByBundleIdentifier: [String: NSRunningApplication] = [:]
        for application in NSWorkspace.shared.runningApplications {
            guard application.activationPolicy == .regular,
                  let bundleIdentifier = application.bundleIdentifier,
                  bundleIdentifier != Bundle.main.bundleIdentifier else {
                continue
            }
            applicationsByBundleIdentifier[bundleIdentifier] = application
        }
        let applications = applicationsByBundleIdentifier.sorted {
            let firstName = $0.value.localizedName ?? $0.key
            let secondName = $1.value.localizedName ?? $1.key
            return firstName.localizedStandardCompare(secondName) == .orderedAscending
        }

        guard !applications.isEmpty else {
            let emptyLabel = NSTextField(labelWithString: "No other open apps")
            emptyLabel.textColor = .secondaryLabelColor
            runningApplicationsStack.addArrangedSubview(emptyLabel)
            return
        }

        let excludedBundleIdentifiers = settings.excludedSelectionApplicationBundleIdentifiers
        for (bundleIdentifier, application) in applications {
            let title = application.localizedName ?? bundleIdentifier
            let checkbox = NSButton(
                checkboxWithTitle: title,
                target: self,
                action: #selector(applicationExclusionChanged(_:))
            )
            checkbox.identifier = NSUserInterfaceItemIdentifier(bundleIdentifier)
            checkbox.toolTip = bundleIdentifier
            checkbox.state = excludedBundleIdentifiers.contains(bundleIdentifier)
                ? NSControl.StateValue.on
                : NSControl.StateValue.off
            runningApplicationsStack.addArrangedSubview(checkbox)
        }
    }

    private func observeRunningApplications() {
        let notificationCenter = NSWorkspace.shared.notificationCenter
        notificationCenter.addObserver(
            self,
            selector: #selector(runningApplicationsDidChange(_:)),
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil
        )
        notificationCenter.addObserver(
            self,
            selector: #selector(runningApplicationsDidChange(_:)),
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil
        )
    }

    @objc nonisolated private func runningApplicationsDidChange(_ notification: Notification) {
        Task { @MainActor [weak self] in
            self?.refreshRunningApplications()
        }
    }

    @objc private func wordCountChanged() {
        settings.selectionWordCountsEnabled = wordsButton.state == .on
    }

    @objc private func characterCountChanged() {
        settings.selectionCharacterCountsEnabled = charactersButton.state == .on
    }

    @objc private func tokenCountChanged() {
        settings.selectionTokenCountsEnabled = tokensButton.state == .on
    }

    @objc private func actionVisibilityChanged(_ sender: NSButton) {
        guard let rawValue = sender.identifier?.rawValue,
              let action = TextSelectionAction(rawValue: rawValue) else {
            return
        }
        var enabledActions = settings.selectionEnabledActions
        if sender.state == .on {
            enabledActions.insert(action)
        } else {
            enabledActions.remove(action)
        }
        settings.selectionEnabledActions = enabledActions
    }

    @objc private func moveAction(_ sender: NSButton) {
        guard let rawValue = sender.identifier?.rawValue,
              let action = TextSelectionAction(rawValue: rawValue) else {
            return
        }
        var order = settings.selectionActionOrder
        guard let index = order.firstIndex(of: action),
              order.indices.contains(index + sender.tag) else {
            return
        }
        order.swapAt(index, index + sender.tag)
        settings.selectionActionOrder = order
        refreshActionPreferences()
    }

    @objc private func searchEngineChanged() {
        guard let rawValue = searchEnginePopUp.selectedItem?.representedObject as? String,
              let engine = TextSelectionSearchEngine(rawValue: rawValue) else {
            return
        }
        settings.selectionSearchEngine = engine
    }

    @objc private func applicationExclusionChanged(_ sender: NSButton) {
        guard let bundleIdentifier = sender.identifier?.rawValue else { return }
        var excludedBundleIdentifiers = settings.excludedSelectionApplicationBundleIdentifiers
        if sender.state == .on {
            excludedBundleIdentifiers.insert(bundleIdentifier)
        } else {
            excludedBundleIdentifiers.remove(bundleIdentifier)
        }
        settings.excludedSelectionApplicationBundleIdentifiers = excludedBundleIdentifiers
    }
}
import AppKit

@MainActor
final class AutoQuitSettingsView: NSView {
    private let controller: AutoQuitController
    private let settings: AppSettings
    private let musicAutoLaunchView: MusicAutoLaunchSettingsView
    private let enabledSwitch = NSSwitch()
    private let idleSlider = NSSlider(value: AutoQuitPreferences.defaultIdleTimeout, minValue: 900, maxValue: 7200, target: nil, action: nil)
    private let forceDelaySlider = NSSlider(value: AutoQuitPreferences.defaultForceQuitDelay, minValue: 60, maxValue: 1800, target: nil, action: nil)
    private let lastWindowSwitch = NSSwitch()
    private let restartPopup = NSPopUpButton()
    private let launchAtLoginSwitch = NSSwitch()
    private let idleValueLabel = NSTextField(labelWithString: "")
    private let forceDelayValueLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let accessibilityButton = NSButton(title: "Open Accessibility Settings", target: nil, action: nil)
    private let inputMonitoringButton = NSButton(title: "Open Input Monitoring Settings", target: nil, action: nil)
    private let launchErrorLabel = NSTextField(wrappingLabelWithString: "")
    private let rowsStack = NSStackView()
    private let appSectionTitle = NSTextField(labelWithString: "Currently running apps")
    private let optedOutSectionTitle = NSTextField(labelWithString: "Opted out")
    private let optedOutSeparator = NSBox()
    private let optedOutRowsStack = NSStackView()
    private let emptyLabel = NSTextField(labelWithString: "No eligible apps are currently running.")
    private var rowViews: [pid_t: AutoQuitApplicationRowView] = [:]
    private var activeRowIDs: [pid_t] = []
    private var optedOutRowIDs: [pid_t] = []
    private var refreshTimer: Timer?
    private var visibilityObservers: [NSObjectProtocol] = []

    init(controller: AutoQuitController, settings: AppSettings) {
        self.controller = controller
        self.settings = settings
        self.musicAutoLaunchView = MusicAutoLaunchSettingsView(settings: settings)
        super.init(frame: .zero)
        configure()
        refreshControls()
        musicAutoLaunchView.refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopRowRefreshTimer()
        for observer in visibilityObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        visibilityObservers.removeAll()

        guard let window else { return }
        for notification in [
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.didChangeOcclusionStateNotification
        ] {
            observeVisibilityChange(notification, object: window)
        }
        observeVisibilityChange(NSApplication.didHideNotification, object: NSApp)
        observeVisibilityChange(NSApplication.didUnhideNotification, object: NSApp)
        synchronizeRefreshTimer()
    }

    private func observeVisibilityChange(_ name: Notification.Name, object: Any?) {
        let observer = NotificationCenter.default.addObserver(
            forName: name,
            object: object,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.synchronizeRefreshTimer() }
        }
        visibilityObservers.append(observer)
    }

    private var canRefreshRows: Bool {
        guard let window else { return false }
        return window.isVisible
            && !window.isMiniaturized
            && window.occlusionState.contains(.visible)
            && !NSApp.isHidden
    }

    private func synchronizeRefreshTimer() {
        guard canRefreshRows else {
            stopRowRefreshTimer()
            return
        }
        refreshRows()
        startRowRefreshTimer()
    }

    private func startRowRefreshTimer() {
        guard refreshTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshRows() }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
        RunLoop.main.add(timer, forMode: .modalPanel)
        refreshTimer = timer
    }

    private func stopRowRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    func refresh() {
        refreshControls()
        musicAutoLaunchView.refresh()
        if canRefreshRows {
            refreshRows()
        }
    }
    private func refreshControls() {
        enabledSwitch.state = controller.isEnabled ? .on : .off
        idleSlider.doubleValue = controller.idleTimeout
        forceDelaySlider.doubleValue = controller.forceQuitDelay
        lastWindowSwitch.state = controller.lastWindowEnabled ? .on : .off
        restartPopup.selectItem(at: max(0, AutoQuitPreferences.RestartPolicy.allCases.firstIndex(of: controller.restartPolicy) ?? 0))
        launchAtLoginSwitch.state = controller.launchAtLoginEnabled ? .on : .off
        idleSlider.isEnabled = controller.isEnabled
        forceDelaySlider.isEnabled = controller.isEnabled
        lastWindowSwitch.isEnabled = controller.isEnabled
        restartPopup.isEnabled = controller.isEnabled
        statusLabel.stringValue = controller.statusMessage
        accessibilityButton.isHidden = !controller.isEnabled || controller.accessibilityPermissionGranted
        inputMonitoringButton.isHidden = !controller.isEnabled || controller.inputMonitoringPermissionGranted

        launchErrorLabel.stringValue = controller.launchAtLoginError ?? ""
        launchErrorLabel.isHidden = controller.launchAtLoginError == nil
        updateSliderLabels()
    }


    private func configure() {
        translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: "Auto Quit")
        title.font = .systemFont(ofSize: 24, weight: .semibold)
        let detail = NSTextField(wrappingLabelWithString: "Automatically close apps after inactivity or when their last unminimized window closes.")
        detail.textColor = .secondaryLabelColor

        enabledSwitch.target = self
        enabledSwitch.action = #selector(enabledChanged)
        enabledSwitch.setAccessibilityLabel("Enable Auto Quit")

        idleSlider.isContinuous = true
        idleSlider.target = self
        idleSlider.action = #selector(idleTimeoutChanged)
        idleSlider.setAccessibilityLabel("Idle timeout, 15 minutes to 2 hours")

        forceDelaySlider.isContinuous = true
        forceDelaySlider.target = self
        forceDelaySlider.action = #selector(forceDelayChanged)
        forceDelaySlider.setAccessibilityLabel("Force-quit grace period, 1 to 30 minutes")

        lastWindowSwitch.target = self
        lastWindowSwitch.action = #selector(lastWindowChanged)
        lastWindowSwitch.setAccessibilityLabel("Quit apps after their last window closes")

        restartPopup.addItems(withTitles: AutoQuitPreferences.RestartPolicy.allCases.map(\.title))
        restartPopup.target = self
        restartPopup.action = #selector(restartPolicyChanged)
        restartPopup.setAccessibilityLabel("Auto Quit timer behavior after restart")

        launchAtLoginSwitch.target = self
        launchAtLoginSwitch.action = #selector(launchAtLoginChanged)
        launchAtLoginSwitch.setAccessibilityLabel("Launch Sidekick at login")

        accessibilityButton.target = self
        accessibilityButton.action = #selector(openAccessibilitySettings)
        inputMonitoringButton.target = self
        inputMonitoringButton.action = #selector(openInputMonitoringSettings)

        statusLabel.textColor = .secondaryLabelColor
        launchErrorLabel.textColor = .systemRed
        emptyLabel.textColor = .secondaryLabelColor

        let idleRow = makeSliderRow(title: "Idle timeout", valueLabel: idleValueLabel, slider: idleSlider)
        let forceRow = makeSliderRow(title: "Force-quit grace period", valueLabel: forceDelayValueLabel, slider: forceDelaySlider)
        let lastWindowRow = makeControlRow(
            title: "Last-window quitting",
            detail: "Off by default. When enabled, applies to eligible apps unless excluded below.",
            control: lastWindowSwitch
        )
        let restartRow = makeControlRow(
            title: "After Sidekick restarts",
            detail: "Choose whether running apps get fresh timers or resume saved activity timestamps.",
            control: restartPopup
        )
        let loginRow = makeControlRow(
            title: "Launch at login",
            detail: "Start Sidekick in the background when you sign in.",
            control: launchAtLoginSwitch
        )

        let permissionButtons = NSStackView(views: [accessibilityButton, inputMonitoringButton])
        permissionButtons.orientation = .horizontal
        permissionButtons.alignment = .centerY
        permissionButtons.spacing = 10

        appSectionTitle.font = .systemFont(ofSize: 16, weight: .semibold)
        optedOutSectionTitle.font = .systemFont(ofSize: 16, weight: .semibold)
        optedOutSeparator.boxType = .separator
        for stack in [rowsStack, optedOutRowsStack] {
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 0
        }
        let privacyNote = NSTextField(
            wrappingLabelWithString: "Sidekick stores activity timestamps only. It does not record keys, clicks, or input contents. " +
                "Active audio/video and clear Accessibility-visible progress indicators protect an app from both rules."
        )
        privacyNote.textColor = .secondaryLabelColor

        let stack = NSStackView(views: [
            title, detail,
            makeControlRow(title: "Auto Quit", detail: "Off until you enable it. macOS system apps and processes are protected.", control: enabledSwitch),
            statusLabel, permissionButtons,
            idleRow, forceRow, lastWindowRow, restartRow, loginRow, launchErrorLabel,
            separator(), musicAutoLaunchView,
            privacyNote, separator(), appSectionTitle, emptyLabel, rowsStack,
            optedOutSeparator, optedOutSectionTitle, optedOutRowsStack
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.setCustomSpacing(22, after: detail)
        stack.setCustomSpacing(22, after: launchErrorLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            idleSlider.widthAnchor.constraint(greaterThanOrEqualToConstant: 240),
            forceDelaySlider.widthAnchor.constraint(greaterThanOrEqualToConstant: 240),
            rowsStack.widthAnchor.constraint(equalTo: stack.widthAnchor),
            optedOutSeparator.widthAnchor.constraint(equalTo: stack.widthAnchor),
            optedOutRowsStack.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    private func refreshRows() {
        guard canRefreshRows else { return }
        let models = controller.rowModels()
        let activeModels = models.filter { !$0.isFullyOptedOut }
        let optedOutModels = models.filter(\.isFullyOptedOut)
        let activeIDs = activeModels.map(\.processIdentifier)
        let optedOutIDs = optedOutModels.map(\.processIdentifier)
        let currentIDs = Set(models.map(\.processIdentifier))

        let staleIDs = rowViews.keys.filter { !currentIDs.contains($0) }
        for processIdentifier in staleIDs {
            rowViews.removeValue(forKey: processIdentifier)?.removeFromSuperview()
        }
        for model in models {
            let row = rowViews[model.processIdentifier] ?? makeRow(model)
            row.update(model)
            rowViews[model.processIdentifier] = row
        }

        if activeIDs != activeRowIDs || optedOutIDs != optedOutRowIDs {
            rebuildRows(activeModels, in: rowsStack)
            rebuildRows(optedOutModels, in: optedOutRowsStack)
            activeRowIDs = activeIDs
            optedOutRowIDs = optedOutIDs
        }

        emptyLabel.isHidden = !models.isEmpty
        appSectionTitle.isHidden = activeModels.isEmpty
        rowsStack.isHidden = activeModels.isEmpty
        optedOutSeparator.isHidden = optedOutModels.isEmpty
        optedOutSectionTitle.isHidden = optedOutModels.isEmpty
        optedOutRowsStack.isHidden = optedOutModels.isEmpty
    }

    private func rebuildRows(_ models: [AutoQuitApplicationRowModel], in stack: NSStackView) {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for (index, model) in models.enumerated() {
            guard let row = rowViews[model.processIdentifier] else { continue }
            stack.addArrangedSubview(row)

            if index < models.count - 1 {
                let rowSeparator = NSBox()
                rowSeparator.boxType = .separator
                stack.addArrangedSubview(rowSeparator)
            }
        }
    }


    private func makeRow(_ model: AutoQuitApplicationRowModel) -> AutoQuitApplicationRowView {
        let onIdleChange: (String, Bool) -> Void = { [weak self] bundleIdentifier, enabled in
            self?.controller.setIdleQuitting(enabled, for: bundleIdentifier)
        }
        let onLastWindowChange: (String, Bool) -> Void = { [weak self] bundleIdentifier, enabled in
            self?.controller.setLastWindowQuitting(enabled, for: bundleIdentifier)
        }
        let onBothChange: (String, Bool) -> Void = { [weak self] bundleIdentifier, enabled in
            self?.controller.setBothQuitting(enabled, for: bundleIdentifier)
        }
        let onReset: (pid_t) -> Void = { [weak self] processIdentifier in
            self?.controller.resetIdleTimer(processIdentifier: processIdentifier)
        }
        return AutoQuitApplicationRowView(
            model: model,
            onIdleChange: onIdleChange,
            onLastWindowChange: onLastWindowChange,
            onBothChange: onBothChange,
            onReset: onReset
        )
    }

    @objc private func enabledChanged() {
        controller.setEnabled(enabledSwitch.state == .on)
        refresh()
    }

    @objc private func idleTimeoutChanged() {
        controller.setIdleTimeout(idleSlider.doubleValue)
        updateSliderLabels()
    }

    @objc private func forceDelayChanged() {
        controller.setForceQuitDelay(forceDelaySlider.doubleValue)
        updateSliderLabels()
    }

    @objc private func lastWindowChanged() {
        controller.setLastWindowEnabled(lastWindowSwitch.state == .on)
        refresh()
    }

    @objc private func restartPolicyChanged() {
        let index = min(max(0, restartPopup.indexOfSelectedItem), AutoQuitPreferences.RestartPolicy.allCases.count - 1)
        controller.setRestartPolicy(AutoQuitPreferences.RestartPolicy.allCases[index])
    }

    @objc private func launchAtLoginChanged() {
        _ = controller.setLaunchAtLogin(launchAtLoginSwitch.state == .on)
        refresh()
    }

    @objc private func openAccessibilitySettings() {
        openPrivacySettings("Privacy_Accessibility")
    }

    @objc private func openInputMonitoringSettings() {
        openPrivacySettings("Privacy_ListenEvent")
    }

    private func openPrivacySettings(_ pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }

    private func updateSliderLabels() {
        idleValueLabel.stringValue = Self.duration(idleSlider.doubleValue)
        forceDelayValueLabel.stringValue = Self.duration(forceDelaySlider.doubleValue)
    }

    private func makeSliderRow(title: String, valueLabel: NSTextField, slider: NSSlider) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        valueLabel.font = .systemFont(ofSize: 12)
        valueLabel.textColor = .secondaryLabelColor
        let heading = NSStackView(views: [label, valueLabel])
        heading.orientation = .horizontal
        heading.distribution = .equalSpacing
        let stack = NSStackView(views: [heading, slider])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        slider.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([slider.widthAnchor.constraint(equalTo: stack.widthAnchor)])
        return stack
    }

    private func makeControlRow(title: String, detail: String, control: NSView) -> NSView {
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 13, weight: .medium)
        let subheading = NSTextField(wrappingLabelWithString: detail)
        subheading.font = .systemFont(ofSize: 11)
        subheading.textColor = .secondaryLabelColor
        let labels = NSStackView(views: [heading, subheading])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 3
        let row = NSStackView(views: [labels, control])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .equalSpacing
        row.translatesAutoresizingMaskIntoConstraints = false
        labels.widthAnchor.constraint(greaterThanOrEqualToConstant: 250).isActive = true
        return row
    }

    private func separator() -> NSView {
        let box = NSBox()
        box.boxType = .separator
        return box
    }

    private static func duration(_ interval: TimeInterval) -> String {
        let minutes = max(1, Int((interval / 60).rounded()))
        if minutes >= 60 {
            let hours = minutes / 60
            let remaining = minutes % 60
            return remaining == 0 ? "\(hours) hr" : "\(hours) hr \(remaining) min"
        }
        return "\(minutes) min"
    }
}

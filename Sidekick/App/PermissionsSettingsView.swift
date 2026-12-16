import AppKit
import CoreGraphics
import ApplicationServices
import UserNotifications

@MainActor
final class PermissionsSettingsView: NSView {
    private let notificationCenterClientOverride: TwitchNotificationCenterClient?
    private lazy var notificationCenterClient = notificationCenterClientOverride
        ?? TwitchNotificationCenterClient.live(.current())
    private lazy var notificationAuthorization = TwitchNotificationAuthorization(
        notifications: notificationCenterClient
    )
    private(set) var notificationRequestTask: Task<Void, Never>?
    private(set) var notificationRefreshTask: Task<Void, Never>?
    private let screenRecordingStatusLabel = NSTextField(labelWithString: "Checking…")
    private let screenRecordingDetailLabel = NSTextField(
        wrappingLabelWithString: "Screen Recording access is required to capture screenshots."
    )
    private let screenRecordingRequestButton = NSButton(title: "Request Access…", target: nil, action: nil)
    private let screenRecordingSettingsButton = NSButton(title: "Open System Settings…", target: nil, action: nil)
    private let accessibilityStatusLabel = NSTextField(labelWithString: "Checking…")
    private let accessibilityDetailLabel = NSTextField(
        wrappingLabelWithString: "Accessibility access is required for selected text, Finder file cut shortcuts, and Sidekick’s app-in-use Trash prompt."
    )
    private let accessibilityRequestButton = NSButton(title: "Request Access…", target: nil, action: nil)
    private let accessibilitySettingsButton = NSButton(title: "Open System Settings…", target: nil, action: nil)
    private let inputMonitoringStatusLabel = NSTextField(labelWithString: "Checking…")
    private let inputMonitoringDetailLabel = NSTextField(
        wrappingLabelWithString: "Required for Auto Quit to detect inactivity."
    )
    private let inputMonitoringRequestButton = NSButton(title: "Request Access…", target: nil, action: nil)
    private let inputMonitoringSettingsButton = NSButton(title: "Open System Settings…", target: nil, action: nil)
    private let notificationDetailLabel = NSTextField(
        wrappingLabelWithString: "Used for Twitch alerts, Auto Quit notices, and cleanup notifications. Manage this in System Settings."
    )
    private let finderAutomationStatusLabel = NSTextField(labelWithString: "Checking…")
    private let finderAutomationDetailLabel = NSTextField(
        wrappingLabelWithString: "Required to verify Finder’s selected items before moving them."
    )
    private let finderAutomationRequestButton = NSButton(title: "Request Access…", target: nil, action: nil)
    private let finderAutomationSettingsButton = NSButton(title: "Open System Settings…", target: nil, action: nil)
    private let notificationStatusLabel = NSTextField(labelWithString: "Checking…")
    private let notificationRequestButton = NSButton(title: "Request Permission…", target: nil, action: nil)
    private let notificationSettingsButton = NSButton(title: "Open System Settings…", target: nil, action: nil)
    private let notificationErrorLabel = NSTextField(wrappingLabelWithString: "")
    private let systemSettingsErrorLabel = NSTextField(wrappingLabelWithString: "")
    private var notificationAuthorizationStatus: UNAuthorizationStatus?
    private var notificationRequestInProgress = false
    private var notificationGeneration: UInt64 = 0
    private var finderAutomationAuthorizationStatus: FinderCutPasteSelectionReader.AuthorizationStatus?
    private var finderAutomationRequestTask: Task<Void, Never>?
    private var finderAutomationRefreshTask: Task<Void, Never>?
    private var finderAutomationRequestInProgress = false
    private var finderAutomationGeneration: UInt64 = 0

    init(notificationCenterClient: TwitchNotificationCenterClient? = nil) {
        self.notificationCenterClientOverride = notificationCenterClient
        super.init(frame: .zero)
        configureControls()
        buildInterface()
        updateNotificationStatus()
        updateScreenRecordingStatus()
        updateAccessibilityStatus()
        updateInputMonitoringStatus()
        refreshFinderAutomationStatus()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidBecomeActive(_:)),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    deinit {
        notificationRefreshTask?.cancel()
        notificationRequestTask?.cancel()
        finderAutomationRequestTask?.cancel()
        finderAutomationRefreshTask?.cancel()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func refresh() {
        updateScreenRecordingStatus()
        updateAccessibilityStatus()
        updateInputMonitoringStatus()
        refreshFinderAutomationStatus()
        guard !notificationRequestInProgress else { return }
        notificationGeneration &+= 1
        let generation = notificationGeneration
        notificationRefreshTask?.cancel()
        let notificationCenterClient = notificationCenterClient
        notificationRefreshTask = Task { [weak self] in
            let status = await notificationCenterClient.authorizationStatus()
            guard let self,
                  !Task.isCancelled,
                  self.notificationGeneration == generation,
                  !self.notificationRequestInProgress else { return }
            self.notificationAuthorizationStatus = status
            self.notificationErrorLabel.stringValue = ""
            self.updateNotificationStatus()
        }
    }

    @objc private func applicationDidBecomeActive(_ notification: Notification) {
        refresh()
    }

    @objc private func requestScreenRecordingAccess() {
        let isAllowed = CGRequestScreenCaptureAccess()
        updateScreenRecordingStatus()
        screenRecordingDetailLabel.stringValue = isAllowed
            ? "Access granted. macOS may require restarting Sidekick before screen capture works."
            : "Access is still off. If macOS has already asked, enable it in System Settings."
    }

    @objc private func openScreenRecordingSettings() {
        openSystemSettings(
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        )
    }

    @objc private func openAccessibilitySettings() {
        openSystemSettings(
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility"
        )
    }

    @objc private func requestInputMonitoringAccess() {
        _ = CGRequestListenEventAccess()
        updateInputMonitoringStatus()
    }

    @objc private func openInputMonitoringSettings() {
        openSystemSettings(
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
        )
    }

    @objc private func requestFinderAutomationAccess() {
        guard !finderAutomationRequestInProgress else { return }
        finderAutomationRefreshTask?.cancel()
        finderAutomationGeneration &+= 1
        let generation = finderAutomationGeneration
        finderAutomationRequestInProgress = true
        updateFinderAutomationStatus()
        finderAutomationRequestTask = Task { [weak self] in
            let status = await FinderCutPasteSelectionReader.requestAuthorization()
            guard let self,
                  !Task.isCancelled,
                  self.finderAutomationGeneration == generation,
                  self.finderAutomationRequestInProgress else { return }
            self.finderAutomationRequestInProgress = false
            self.finderAutomationAuthorizationStatus = status
            self.updateFinderAutomationStatus()
        }
    }

    @objc private func openFinderAutomationSettings() {
        openSystemSettings(
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
        )
    }

    @objc private func requestNotificationPermission() {
        guard !notificationRequestInProgress,
              notificationAuthorizationStatus == .notDetermined else { return }
        notificationRefreshTask?.cancel()
        notificationGeneration &+= 1
        let generation = notificationGeneration
        notificationRequestInProgress = true
        notificationErrorLabel.stringValue = ""
        updateNotificationStatus()
        let authorization = notificationAuthorization
        let notificationCenterClient = notificationCenterClient

        notificationRequestTask = Task { [weak self] in
            let result = await authorization.requestPermission { [weak self] in
                guard let self else { return false }
                return self.notificationGeneration == generation
                    && self.notificationRequestInProgress
            }
            guard self?.notificationGeneration == generation,
                  self?.notificationRequestInProgress == true else { return }
            if Task.isCancelled {
                guard let self,
                      self.notificationGeneration == generation,
                      self.notificationRequestInProgress else { return }
                self.notificationRequestInProgress = false
                self.notificationErrorLabel.stringValue = "Permission request cancelled."
                self.updateNotificationStatus()
                return
            }

            let status = await notificationCenterClient.authorizationStatus()
            guard let self,
                  self.notificationGeneration == generation,
                  self.notificationRequestInProgress else { return }
            let isCancelled = Task.isCancelled
            self.notificationRequestInProgress = false
            self.notificationAuthorizationStatus = status
            if isCancelled {
                self.notificationErrorLabel.stringValue = "Permission request cancelled."
            } else if result == .requestFailed {
                self.notificationErrorLabel.stringValue = "Request failed. Try again in System Settings."
            }
            self.updateNotificationStatus()
        }
    }

    @objc private func openNotificationSettings() {
        let bundleIdentifier = Bundle.main.bundleIdentifier ?? ""
        openSystemSettings(
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(bundleIdentifier)"
        )
    }

    private func configureControls() {
        screenRecordingStatusLabel.identifier = NSUserInterfaceItemIdentifier("Permissions.ScreenRecording.Status")
        notificationStatusLabel.identifier = NSUserInterfaceItemIdentifier("Permissions.Notifications.Status")
        accessibilityStatusLabel.identifier = NSUserInterfaceItemIdentifier("Permissions.Accessibility.Status")
        accessibilityDetailLabel.identifier = NSUserInterfaceItemIdentifier("Permissions.Accessibility.Detail")
        inputMonitoringStatusLabel.identifier = NSUserInterfaceItemIdentifier("Permissions.InputMonitoring.Status")
        inputMonitoringDetailLabel.identifier = NSUserInterfaceItemIdentifier("Permissions.InputMonitoring.Detail")
        notificationDetailLabel.identifier = NSUserInterfaceItemIdentifier("Permissions.Notifications.Detail")
        finderAutomationStatusLabel.identifier = NSUserInterfaceItemIdentifier("Permissions.Automation.Status")
        notificationErrorLabel.textColor = .systemRed
        notificationErrorLabel.isHidden = true
        systemSettingsErrorLabel.textColor = .systemRed
        systemSettingsErrorLabel.isHidden = true

        screenRecordingRequestButton.target = self
        screenRecordingRequestButton.action = #selector(requestScreenRecordingAccess)
        screenRecordingRequestButton.bezelStyle = .rounded
        screenRecordingRequestButton.identifier = NSUserInterfaceItemIdentifier("Permissions.ScreenRecording.Request")
        screenRecordingSettingsButton.target = self
        screenRecordingSettingsButton.action = #selector(openScreenRecordingSettings)
        screenRecordingSettingsButton.bezelStyle = .rounded
        screenRecordingSettingsButton.identifier = NSUserInterfaceItemIdentifier("Permissions.ScreenRecording.Settings")

        accessibilityRequestButton.target = self
        accessibilityRequestButton.action = #selector(requestAccessibilityPermission)
        accessibilityRequestButton.bezelStyle = .rounded
        accessibilityRequestButton.identifier = NSUserInterfaceItemIdentifier("Permissions.Accessibility.Request")
        accessibilitySettingsButton.target = self
        accessibilitySettingsButton.action = #selector(openAccessibilitySettings)
        accessibilitySettingsButton.bezelStyle = .rounded
        accessibilitySettingsButton.identifier = NSUserInterfaceItemIdentifier("Permissions.Accessibility.Settings")
        inputMonitoringRequestButton.target = self
        inputMonitoringRequestButton.action = #selector(requestInputMonitoringAccess)
        inputMonitoringRequestButton.bezelStyle = .rounded
        inputMonitoringRequestButton.identifier = NSUserInterfaceItemIdentifier("Permissions.InputMonitoring.Request")
        inputMonitoringSettingsButton.target = self
        inputMonitoringSettingsButton.action = #selector(openInputMonitoringSettings)
        inputMonitoringSettingsButton.bezelStyle = .rounded
        inputMonitoringSettingsButton.identifier = NSUserInterfaceItemIdentifier("Permissions.InputMonitoring.Settings")
        finderAutomationRequestButton.target = self
        finderAutomationRequestButton.action = #selector(requestFinderAutomationAccess)
        finderAutomationRequestButton.bezelStyle = .rounded
        finderAutomationRequestButton.identifier = NSUserInterfaceItemIdentifier("Permissions.Automation.Request")
        finderAutomationSettingsButton.target = self
        finderAutomationSettingsButton.action = #selector(openFinderAutomationSettings)
        finderAutomationSettingsButton.bezelStyle = .rounded
        finderAutomationSettingsButton.identifier = NSUserInterfaceItemIdentifier("Permissions.Automation.Settings")

        notificationRequestButton.target = self
        notificationRequestButton.action = #selector(requestNotificationPermission)
        notificationRequestButton.bezelStyle = .rounded
        notificationRequestButton.identifier = NSUserInterfaceItemIdentifier("Permissions.Notifications.Request")
        notificationSettingsButton.target = self
        notificationSettingsButton.action = #selector(openNotificationSettings)
        notificationSettingsButton.bezelStyle = .rounded
        notificationSettingsButton.identifier = NSUserInterfaceItemIdentifier("Permissions.Notifications.Settings")
    }

    private func buildInterface() {
        let heading = NSTextField(labelWithString: "Permissions")
        heading.font = .systemFont(ofSize: 26, weight: .semibold)
        let introduction = NSTextField(
            wrappingLabelWithString: "Sidekick uses these macOS permissions for screenshots, selected text, Auto Quit idle monitoring, " +
                "Finder file cut shortcuts, and notifications."
        )
        let microphoneNote = NSTextField(
            wrappingLabelWithString: """
                Sidekick does not record microphone audio. Its microphone activity indicator reads CoreAudio
                activity state and does not require microphone access.
                """
        )
        microphoneNote.textColor = .secondaryLabelColor

        let separator = NSBox()
        separator.boxType = .separator
        let stack = NSStackView(views: [
            heading,
            introduction,
            makePermissionSection(
                title: "Screen Recording",
                detail: screenRecordingDetailLabel,
                status: screenRecordingStatusLabel,
                buttons: [screenRecordingRequestButton, screenRecordingSettingsButton]
            ),
            separator,
            makePermissionSection(
                title: "Notifications",
                detail: notificationDetailLabel,
                status: notificationStatusLabel,
                buttons: [notificationRequestButton, notificationSettingsButton],
                extraContent: notificationErrorLabel
            ),
            makePermissionSection(
                title: "Accessibility",
                detail: accessibilityDetailLabel,
                status: accessibilityStatusLabel,
                buttons: [accessibilityRequestButton, accessibilitySettingsButton]
            ),

            makePermissionSection(
                title: "Input Monitoring",
                detail: inputMonitoringDetailLabel,
                status: inputMonitoringStatusLabel,
                buttons: [inputMonitoringRequestButton, inputMonitoringSettingsButton]
            ),
            makePermissionSection(
                title: "Finder Automation",
                detail: finderAutomationDetailLabel,
                status: finderAutomationStatusLabel,
                buttons: [finderAutomationRequestButton, finderAutomationSettingsButton]
            ),
            microphoneNote,
            systemSettingsErrorLabel
        ])
        stack.orientation = .vertical
        stack.spacing = 18
        configureSettingsPageStack(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor)
        ])
    }

    private func makePermissionSection(
        title: String,
        detail: NSTextField,
        status: NSTextField,
        buttons: [NSButton],
        extraContent: NSView? = nil
    ) -> NSStackView {
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 16, weight: .semibold)
        status.font = .systemFont(ofSize: 13, weight: .medium)

        let statusAndActions = NSStackView(views: [status] + buttons)
        statusAndActions.orientation = .horizontal
        statusAndActions.alignment = .centerY
        statusAndActions.distribution = .fill
        statusAndActions.spacing = 8

        var rows: [NSView] = [heading, detail, statusAndActions]
        if let extraContent {
            rows.append(extraContent)
        }
        let section = NSStackView(views: rows)
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = 8
        for row in section.arrangedSubviews {
            row.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
        }
        return section
    }

    private func updateScreenRecordingStatus() {
        let isAllowed = CGPreflightScreenCaptureAccess()
        screenRecordingStatusLabel.stringValue = isAllowed ? "Allowed" : "Not Allowed"
        screenRecordingRequestButton.isEnabled = !isAllowed
        if isAllowed {
            screenRecordingDetailLabel.stringValue = "Access is enabled for screenshot capture."
        }
    }

    private func updateInputMonitoringStatus() {
        let isAllowed = CGPreflightListenEventAccess()
        inputMonitoringStatusLabel.stringValue = isAllowed ? "Allowed" : "Not Allowed"
        inputMonitoringRequestButton.isEnabled = !isAllowed
        inputMonitoringDetailLabel.stringValue = isAllowed
            ? "Access is enabled for Auto Quit idle monitoring."
            : "Required for Auto Quit to detect inactivity. Enable Sidekick in System Settings → Privacy & Security → Input Monitoring."
    }

    private func updateAccessibilityStatus() {
        let isAllowed = CrossAppTextSelectionReader().isAccessibilityTrusted
        let itemLimit = FinderCutPasteSelectionReader.maximumSelectedItemCount
        accessibilityStatusLabel.stringValue = isAllowed ? "Allowed" : "Not Allowed"
        accessibilityRequestButton.isEnabled = !isAllowed
        accessibilityDetailLabel.stringValue = isAllowed
            ? "Access is enabled for selected text and Finder file cut shortcuts (up to \(itemLimit) items), " +
                "and for Sidekick’s app-in-use Trash and Gatekeeper warning prompts."
            : "Required for selected text and Finder file cut shortcuts (up to \(itemLimit) items), " +
                "and for Sidekick’s app-in-use Trash and Gatekeeper warning prompts. " +
                "Enable Sidekick in System Settings → Privacy & Security → Accessibility."
    }

    private func refreshFinderAutomationStatus() {
        guard !finderAutomationRequestInProgress else { return }
        finderAutomationGeneration &+= 1
        let generation = finderAutomationGeneration
        finderAutomationRefreshTask?.cancel()
        finderAutomationRefreshTask = Task { [weak self] in
            let status = await FinderCutPasteSelectionReader.authorizationStatus()
            guard let self,
                  !Task.isCancelled,
                  self.finderAutomationGeneration == generation,
                  !self.finderAutomationRequestInProgress else { return }
            self.finderAutomationAuthorizationStatus = status
            self.updateFinderAutomationStatus()
        }
    }

    private func updateFinderAutomationStatus() {
        if finderAutomationRequestInProgress {
            finderAutomationStatusLabel.stringValue = "Waiting for macOS…"
            finderAutomationDetailLabel.stringValue = "Allow Sidekick to read the selected items in Finder."
        } else {
            switch finderAutomationAuthorizationStatus {
            case .allowed:
                finderAutomationStatusLabel.stringValue = "Allowed"
                finderAutomationDetailLabel.stringValue = "Access is enabled to verify Finder’s selection before a move."
            case .notRequested:
                finderAutomationStatusLabel.stringValue = "Not Requested"
                finderAutomationDetailLabel.stringValue = "Required for Finder file cut. macOS asks when you request access or first cut files."
            case .denied:
                finderAutomationStatusLabel.stringValue = "Not Allowed"
                finderAutomationDetailLabel.stringValue = "Enable Sidekick in System Settings → Privacy & Security → Automation."
            case .unavailable, nil:
                finderAutomationStatusLabel.stringValue = "Unavailable"
                finderAutomationDetailLabel.stringValue = "Finder Automation status could not be checked."
            }
        }
        finderAutomationRequestButton.isEnabled = !finderAutomationRequestInProgress
            && finderAutomationAuthorizationStatus != .allowed
    }

    private func updateNotificationStatus() {
        if notificationRequestInProgress {
            notificationStatusLabel.stringValue = "Waiting for macOS…"
        } else if let notificationAuthorizationStatus {
            notificationStatusLabel.stringValue = Self.description(for: notificationAuthorizationStatus)
        } else {
            notificationStatusLabel.stringValue = "Checking…"
        }
        notificationRequestButton.isEnabled = !notificationRequestInProgress
            && notificationAuthorizationStatus == .notDetermined
        notificationErrorLabel.isHidden = notificationErrorLabel.stringValue.isEmpty
    }

    private func openSystemSettings(_ urlString: String) {
        guard let url = URL(string: urlString), NSWorkspace.shared.open(url) else {
            systemSettingsErrorLabel.stringValue =
                "Could not open System Settings. Open it manually to change Sidekick’s permission."
            systemSettingsErrorLabel.isHidden = false
            return
        }
        systemSettingsErrorLabel.stringValue = ""
        systemSettingsErrorLabel.isHidden = true
    }

    private static func description(for status: UNAuthorizationStatus) -> String {
        switch status {
        case .notDetermined:
            "Not Requested"
        case .denied:
            "Not Allowed"
        case .authorized, .provisional, .ephemeral:
            "Allowed"
        @unknown default:
            "Unknown"
        }
    }
}
extension PermissionsSettingsView {
    @objc private func requestAccessibilityPermission() {
        _ = CrossAppTextSelectionReader.requestAccessibilityPermissionPrompt()
        updateAccessibilityStatus()
    }
}
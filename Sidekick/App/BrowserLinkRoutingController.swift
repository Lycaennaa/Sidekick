import AppKit

@MainActor
final class BrowserLinkRoutingController {

    private let settings: AppSettings
    private let cleaner: ClearURLsURLCleaner
    private let browserCatalog: BrowserCatalog
    private let workspace: any LinkRoutingWorkspace

    private var pendingPickerBatches: [[URL]] = []
    private var pickerController: BrowserLinkPickerController?
    private let defaultHandlerCoordinator: BrowserDefaultHandlerCoordinator

    var onStateChange: (() -> Void)? {
        get { defaultHandlerCoordinator.onStateChange }
        set { defaultHandlerCoordinator.onStateChange = newValue }
    }

    init(
        settings: AppSettings,
        cleaner: ClearURLsURLCleaner,
        browserCatalog: BrowserCatalog = BrowserCatalog(),
        workspace: any LinkRoutingWorkspace = SystemLinkRoutingWorkspace()
    ) {
        self.settings = settings
        self.cleaner = cleaner
        self.browserCatalog = browserCatalog
        self.workspace = workspace
        self.defaultHandlerCoordinator = BrowserDefaultHandlerCoordinator(settings: settings, workspace: workspace)
    }

    var isChanging: Bool { defaultHandlerCoordinator.isChanging }

    var isEnabling: Bool { defaultHandlerCoordinator.isEnabling }

    var isRoutingEnabled: Bool { settings.linkRoutingAvailable }

    var statusDescription: String { defaultHandlerCoordinator.statusDescription }

    func setEnabled(_ enabled: Bool) {
        guard !enabled || settings.routingFeaturesEnabled else { return }
        defaultHandlerCoordinator.setEnabled(enabled)
    }
    func syncFeatureAvailability() {
        guard !settings.routingFeaturesEnabled else { return }
        pendingPickerBatches.removeAll()
        pickerController?.cancel()
    }

    func handleIncoming(_ urls: [URL]) {
        let webURLs = urls.filter {
            BrowserDefaultHandlerCoordinator.schemes.contains($0.scheme?.lowercased() ?? "")
        }
        guard !webURLs.isEmpty else { return }

        var pickerURLs: [URL] = []
        for url in webURLs {
            let cleanedURL = settings.routingFeaturesEnabled ? clean(url) : url
            let scheme = cleanedURL.scheme?.lowercased() ?? ""

            if isRoutingEnabled, defaultHandlerCoordinator.isSidekickDefault(for: scheme) {
                pickerURLs.append(cleanedURL)
            } else if !isRoutingEnabled, defaultHandlerCoordinator.isSidekickDefault(for: scheme) {
                if let fallbackURL = defaultHandlerCoordinator.fallbackApplicationURL(for: scheme) {
                    open(
                        [cleanedURL],
                        in: fallbackURL,
                        arguments: [],
                        createsNewInstance: false
                    )
                } else {
                    showOpenError(for: cleanedURL)
                }
            } else {
                openUsingCurrentDefault(cleanedURL)
            }
        }

        if !pickerURLs.isEmpty {
            pendingPickerBatches.append(pickerURLs)
            presentNextPicker()
        }
    }

    private func clean(_ url: URL) -> URL {
        let cleanedString = cleaner.clean(url.absoluteString)
        guard let cleanedURL = URL(string: cleanedString),
              BrowserDefaultHandlerCoordinator.schemes.contains(cleanedURL.scheme?.lowercased() ?? "") else {
            return url
        }
        return cleanedURL
    }

    private func presentNextPicker() {
        guard pickerController == nil, !pendingPickerBatches.isEmpty else { return }
        let urls = pendingPickerBatches.removeFirst()
        let applications = browserCatalog.discover().filter {
            settings.isLinkRoutingBrowserVisible(bundleIdentifier: $0.bundleIdentifier)
        }
        let destinations = applications.flatMap(\.destinations)
        guard !destinations.isEmpty else {
            showNoBrowserError()
            presentNextPicker()
            return
        }

        let picker = BrowserLinkPickerController(links: urls, applications: applications) { [weak self] selections in
            guard let self else { return }
            self.pickerController = nil
            if let selections {
                self.open(selections, for: urls)
            }
            self.presentNextPicker()
            self.restoreAccessoryPolicyIfPossible()
        }
        pickerController = picker
        if NSApp.activationPolicy() == .accessory {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
        picker.showWindow(nil)
    }

    private func open(_ selections: [BrowserDestination], for urls: [URL]) {
        guard selections.count == urls.count else { return }
        var groups: [(destination: BrowserDestination, urls: [URL])] = []
        for (url, destination) in zip(urls, selections) {
            if let index = groups.firstIndex(where: { $0.destination == destination }) {
                groups[index].urls.append(url)
            } else {
                groups.append((destination, [url]))
            }
        }

        for group in groups {
            let destination = group.destination
            workspace.open(
                group.urls,
                in: destination.browser.applicationURL,
                arguments: destination.launchArguments,
                createsNewApplicationInstance: destination.requiresNewApplicationInstance
            ) { [weak self] error in
                guard let self, let error else { return }
                self.showOpenError(for: group.urls[0], detail: error.localizedDescription)
            }
        }
    }

    private func open(
        _ urls: [URL],
        in applicationURL: URL,
        arguments: [String],
        createsNewInstance: Bool
    ) {
        workspace.open(
            urls,
            in: applicationURL,
            arguments: arguments,
            createsNewApplicationInstance: createsNewInstance
        ) { [weak self] error in
            guard let self, let error else { return }
            self.showOpenError(for: urls[0], detail: error.localizedDescription)
        }
    }

    private func openUsingCurrentDefault(_ url: URL) {
        workspace.openUsingCurrentDefault(url) { [weak self] error in
            guard let self, let error else { return }
            self.showOpenError(for: url, detail: error.localizedDescription)
        }
    }

    private func showNoBrowserError() {
        let alert = NSAlert()
        alert.messageText = "No supported browser is available"
        alert.informativeText = "Sidekick cancelled the link because it could not find a recognized browser."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func showOpenError(for url: URL, detail: String? = nil) {
        let alert = NSAlert()
        alert.messageText = "Could not open link"
        alert.informativeText = detail.map {
            "Sidekick could not open \(url.absoluteString): \($0)"
        } ?? "Sidekick could not open \(url.absoluteString)."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func restoreAccessoryPolicyIfPossible() {
        let hasVisibleWindow = NSApp.windows.contains { $0.isVisible }
        if !hasVisibleWindow {
            NSApp.setActivationPolicy(.accessory)
        }
    }

}

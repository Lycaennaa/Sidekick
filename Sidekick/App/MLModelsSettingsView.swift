import AppKit
import UniformTypeIdentifiers

@MainActor
final class MLModelsSettingsView: NSView {
    private let settings: AppSettings

    private let backgroundRemovalSwitch = NSSwitch()
    private let voiceIsolationSwitch = NSSwitch()
    private let ben3ModelLabel = NSTextField(wrappingLabelWithString: "")
    private let voiceIsolationModelLabel = NSTextField(wrappingLabelWithString: "")
    let ben3DownloadButton = NSButton()
    let voiceIsolationDownloadButton = NSButton()
    private let ben3OpenLocationButton = NSButton()
    private let voiceIsolationOpenLocationButton = NSButton()
    let ben3ProgressIndicator = NSProgressIndicator()
    let voiceIsolationProgressIndicator = NSProgressIndicator()
    let ben3StatusLabel = NSTextField(labelWithString: "")
    let voiceIsolationStatusLabel = NSTextField(labelWithString: "")
    let ben3PauseButton = NSButton()
    let ben3StopButton = NSButton()
    let voiceIsolationPauseButton = NSButton()
    let voiceIsolationStopButton = NSButton()
    var ben3DownloadControl: ModelDownloadControl?
    var voiceIsolationDownloadControl: ModelDownloadControl?
    let ben3QuantPopup = NSPopUpButton()
    let voiceIsolationQuantPopup = NSPopUpButton()

    init(settings: AppSettings) {
        self.settings = settings
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        buildView()
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func refresh() {
        backgroundRemovalSwitch.state = settings.finderBackgroundRemovalEnabled ? .on : .off
        voiceIsolationSwitch.state = settings.finderVoiceIsolationEnabled ? .on : .off
        refreshBEN3ModelSetting()
        refreshVoiceIsolationModelSetting()
    }

    private func buildView() {
        let title = NSTextField(labelWithString: "ML Models")
        title.font = .systemFont(ofSize: 26, weight: .bold)

        let detail = NSTextField(
            wrappingLabelWithString: "Models load on demand. Turning a model off hides its Finder "
                + "action and blocks its jobs."
        )
        detail.textColor = .secondaryLabelColor

        let location = NSTextField(
            wrappingLabelWithString: "Automatic models are stored in \(MLModelLibrary.displayPath)."
        )
        location.textColor = .secondaryLabelColor

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(title)
        stack.addArrangedSubview(detail)
        stack.addArrangedSubview(location)
        stack.setCustomSpacing(20, after: location)
        stack.addArrangedSubview(makeBackgroundRemovalSetting())
        stack.addArrangedSubview(makeVoiceIsolationSetting())

        configureSettingsPageStack(stack)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    /// One model row: labels, quant picker, progress, status, buttons,
    /// and the feature switch. Both rows are built from this one
    /// spec so their wiring cannot drift apart.
    private struct ModelRowSpec {
        let title: String
        let detail: String
        let modelLabel: NSTextField
        let quantPopup: NSPopUpButton
        let quantTitles: [String]
        let quantAction: Selector
        let quantAccessibilityLabel: String
        let progressIndicator: NSProgressIndicator
        let statusLabel: NSTextField
        let featureSwitch: NSSwitch
        let featureSwitchIdentifier: String
        let featureSwitchAction: Selector
        let chooseTitle: String
        let chooseAction: Selector
        let downloadButton: NSButton
        let downloadAction: Selector
        let downloadAccessibilityLabel: String
        let pauseButton: NSButton
        let pauseAction: Selector
        let pauseAccessibilityLabel: String
        let stopButton: NSButton
        let stopAction: Selector
        let stopAccessibilityLabel: String
        let openLocationButton: NSButton
        let openLocationAction: Selector
        let openLocationAccessibilityLabel: String
    }

    private func makeModelRow(_ spec: ModelRowSpec) -> NSView {
        let labels = makeLabels(title: spec.title, detail: spec.detail)
        spec.modelLabel.textColor = .secondaryLabelColor
        labels.addArrangedSubview(spec.modelLabel)
        spec.quantPopup.addItems(withTitles: spec.quantTitles)
        spec.quantPopup.target = self
        spec.quantPopup.action = spec.quantAction
        spec.quantPopup.setAccessibilityLabel(spec.quantAccessibilityLabel)
        labels.addArrangedSubview(spec.quantPopup)
        spec.progressIndicator.isHidden = true
        spec.progressIndicator.controlSize = .small
        spec.progressIndicator.style = .bar
        spec.progressIndicator.translatesAutoresizingMaskIntoConstraints = false
        labels.addArrangedSubview(spec.progressIndicator)
        spec.statusLabel.textColor = .secondaryLabelColor
        labels.addArrangedSubview(spec.statusLabel)

        spec.featureSwitch.identifier = NSUserInterfaceItemIdentifier(spec.featureSwitchIdentifier)
        spec.featureSwitch.setAccessibilityLabel(spec.title)
        spec.featureSwitch.target = self
        spec.featureSwitch.action = spec.featureSwitchAction

        let chooseButton = NSButton(
            title: spec.chooseTitle,
            target: self,
            action: spec.chooseAction
        )
        spec.downloadButton.title = "Download"
        spec.downloadButton.target = self
        spec.downloadButton.action = spec.downloadAction
        spec.downloadButton.setAccessibilityLabel(spec.downloadAccessibilityLabel)
        spec.pauseButton.title = "Pause"
        spec.pauseButton.target = self
        spec.pauseButton.action = spec.pauseAction
        spec.pauseButton.isHidden = true
        spec.pauseButton.setAccessibilityLabel(spec.pauseAccessibilityLabel)
        spec.stopButton.title = "Stop"
        spec.stopButton.target = self
        spec.stopButton.action = spec.stopAction
        spec.stopButton.isHidden = true
        spec.stopButton.setAccessibilityLabel(spec.stopAccessibilityLabel)
        spec.openLocationButton.title = "Open Location"
        spec.openLocationButton.target = self
        spec.openLocationButton.action = spec.openLocationAction
        spec.openLocationButton.setAccessibilityLabel(spec.openLocationAccessibilityLabel)

        let buttons = NSStackView(views: [chooseButton, spec.downloadButton, spec.pauseButton, spec.stopButton, spec.openLocationButton])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.spacing = 8

        let row = NSStackView(views: [labels, buttons, spec.featureSwitch])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 18
        return row
    }

    private func makeBackgroundRemovalSetting() -> NSView {
        // BEN3Kit's downloader is synchronous and cannot be suspended;
        // Stop is the only control that works for this row.
        ben3PauseButton.isEnabled = false
        return makeModelRow(ModelRowSpec(
            title: "Background removal (BEN3)",
            detail: "Remove backgrounds from images picked in Finder.",
            modelLabel: ben3ModelLabel,
            quantPopup: ben3QuantPopup,
            quantTitles: BEN3Quant.allCases.map(\.label),
            quantAction: #selector(ben3QuantChanged(_:)),
            quantAccessibilityLabel: "BEN3 model quant",
            progressIndicator: ben3ProgressIndicator,
            statusLabel: ben3StatusLabel,
            featureSwitch: backgroundRemovalSwitch,
            featureSwitchIdentifier: "finderBackgroundRemoval",
            featureSwitchAction: #selector(toggleBackgroundRemoval(_:)),
            chooseTitle: "Choose .ben3…",
            chooseAction: #selector(chooseBEN3Model),
            downloadButton: ben3DownloadButton,
            downloadAction: #selector(downloadBEN3),
            downloadAccessibilityLabel: "Download BEN3 model",
            pauseButton: ben3PauseButton,
            pauseAction: #selector(toggleBEN3Pause),
            pauseAccessibilityLabel: "Pause or resume BEN3 download",
            stopButton: ben3StopButton,
            stopAction: #selector(stopBEN3Download),
            stopAccessibilityLabel: "Stop BEN3 download",
            openLocationButton: ben3OpenLocationButton,
            openLocationAction: #selector(openBEN3Location),
            openLocationAccessibilityLabel: "Open BEN3 model location"
        ))
    }

    private func makeVoiceIsolationSetting() -> NSView {
        makeModelRow(ModelRowSpec(
            title: "Voice isolation",
            detail: "Clean voice from audio and video picked in Finder.",
            modelLabel: voiceIsolationModelLabel,
            quantPopup: voiceIsolationQuantPopup,
            quantTitles: VoiceIsolationQuant.allCases.map(\.label),
            quantAction: #selector(voiceIsolationQuantChanged(_:)),
            quantAccessibilityLabel: "Voice isolation model quant",
            progressIndicator: voiceIsolationProgressIndicator,
            statusLabel: voiceIsolationStatusLabel,
            featureSwitch: voiceIsolationSwitch,
            featureSwitchIdentifier: "finderVoiceIsolation",
            featureSwitchAction: #selector(toggleVoiceIsolation(_:)),
            chooseTitle: "Choose .wvi…",
            chooseAction: #selector(chooseVoiceIsolationModel),
            downloadButton: voiceIsolationDownloadButton,
            downloadAction: #selector(downloadVoiceIsolation),
            downloadAccessibilityLabel: "Download voice isolation model",
            pauseButton: voiceIsolationPauseButton,
            pauseAction: #selector(toggleVoiceIsolationPause),
            pauseAccessibilityLabel: "Pause or resume voice isolation download",
            stopButton: voiceIsolationStopButton,
            stopAction: #selector(stopVoiceIsolationDownload),
            stopAccessibilityLabel: "Stop voice isolation download",
            openLocationButton: voiceIsolationOpenLocationButton,
            openLocationAction: #selector(openVoiceIsolationLocation),
            openLocationAccessibilityLabel: "Open voice isolation model location"
        ))
    }

    private func makeLabels(title: String, detail: String) -> NSStackView {
        let labels = NSStackView(views: [
            NSTextField(labelWithString: title),
            NSTextField(wrappingLabelWithString: detail)
        ])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 4
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
        labels.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if let titleField = labels.arrangedSubviews.first as? NSTextField {
            titleField.font = .systemFont(ofSize: 14, weight: .semibold)
        }
        if let detailField = labels.arrangedSubviews.last as? NSTextField {
            detailField.textColor = .secondaryLabelColor
        }
        return labels
    }

    @objc private func toggleBackgroundRemoval(_ sender: NSSwitch) {
        settings.finderBackgroundRemovalEnabled = sender.state == .on
        refresh()
    }

    @objc private func toggleVoiceIsolation(_ sender: NSSwitch) {
        settings.finderVoiceIsolationEnabled = sender.state == .on
        refresh()
    }
    @objc private func ben3QuantChanged(_ sender: NSPopUpButton) {
        settings.ben3Quant = BEN3Quant.allCases[sender.indexOfSelectedItem]
        refreshBEN3ModelSetting()
    }

    @objc private func voiceIsolationQuantChanged(_ sender: NSPopUpButton) {
        settings.voiceIsolationQuant = VoiceIsolationQuant.allCases[sender.indexOfSelectedItem]
        refreshVoiceIsolationModelSetting()
    }

    private func refreshBEN3ModelSetting() {
        if let index = BEN3Quant.allCases.firstIndex(of: settings.ben3Quant) {
            ben3QuantPopup.selectItem(at: index)
        }
        let library = MLModelLibrary(settings: settings)
        let automatic = library.automaticBEN3ModelURL
        ben3ModelLabel.textColor = .secondaryLabelColor
        ben3ModelLabel.stringValue = selectedModelDescription(
            selected: settings.finderImageBackgroundRemovalModelURL,
            isValid: FinderImageBackgroundRemovalProcessor.isRegularBEN3ModelFile,
            automatic: automatic
        )
        // Download is always available (except while one is in flight).
        // A manual selection or an already-present automatic model must
        // not grey it out — clicking it links the usual-cache file into
        // LycaennaaML, or fetches it when missing.
        ben3DownloadButton.isEnabled = ben3DownloadControl == nil
        ben3QuantPopup.isEnabled = ben3DownloadControl == nil
        ben3OpenLocationButton.isEnabled = settings.finderImageBackgroundRemovalModelURL != nil || automatic != nil
    }
    private func refreshVoiceIsolationModelSetting() {
        if let index = VoiceIsolationQuant.allCases.firstIndex(of: settings.voiceIsolationQuant) {
            voiceIsolationQuantPopup.selectItem(at: index)
        }
        let library = MLModelLibrary(settings: settings)
        voiceIsolationModelLabel.textColor = .secondaryLabelColor
        voiceIsolationModelLabel.stringValue = selectedModelDescription(
            selected: settings.finderVoiceIsolationModelURL,
            isValid: AppSettings.isReadableVoiceIsolationModel,
            automatic: library.automaticVoiceIsolationModelURL
        )
        // Download is always available (except while one is in flight);
        // a manual selection or an already-present automatic model must
        // not grey it out.
        voiceIsolationDownloadButton.isEnabled = voiceIsolationDownloadControl == nil
        voiceIsolationQuantPopup.isEnabled = voiceIsolationDownloadControl == nil
        voiceIsolationOpenLocationButton.isEnabled = settings.finderVoiceIsolationModelURL != nil
            || library.automaticVoiceIsolationModelURL != nil
    }

    private func selectedModelDescription(
        selected: URL?,
        isValid: (URL) -> Bool,
        automatic: URL?
    ) -> String {
        if let selected {
            return isValid(selected)
                ? "Selected: \(selected.path)"
                : "Selected model is unavailable: \(selected.path)"
        }
        if let automatic {
            return "Automatic model: \(automatic.path)"
        }
        return "No model selected. Use Download, or Choose a model on disk."
    }

    @objc private func chooseBEN3Model() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "ben3") ?? .data]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = "Choose an Existing BEN3 Model"
        panel.prompt = "Choose Model"
        panel.message = "Choose the existing BEN3 model used by Finder’s Remove Background action."
        panel.begin { [weak self] response in
            guard let self,
                  response == .OK,
                  let modelURL = panel.url,
                  FinderImageBackgroundRemovalProcessor.isRegularBEN3ModelFile(modelURL) else {
                return
            }
            self.settings.finderImageBackgroundRemovalModelURL = modelURL
            self.refreshBEN3ModelSetting()
        }
    }

    @objc private func chooseVoiceIsolationModel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "wvi") ?? .data]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = "Choose Voice Isolation Model"
        panel.prompt = "Choose Model"
        panel.message = "Choose a converted Voice Isolator .wvi model file."
        panel.begin { [weak self] response in
            guard let self,
                  response == .OK,
                  let modelURL = panel.url,
                  AppSettings.isReadableVoiceIsolationModel(modelURL) else {
                return
            }
            self.settings.finderVoiceIsolationModelURL = modelURL
            self.refreshVoiceIsolationModelSetting()
        }
    }

    @objc private func downloadBEN3() {
        let control = ModelDownloadControl()
        ben3DownloadControl = control
        setDownloadControlsVisible(true, pause: ben3PauseButton, stop: ben3StopButton)
        downloadStatus(
            ben3DownloadButton,
            indicator: ben3ProgressIndicator,
            statusLabel: ben3StatusLabel,
            initialStatus: "Downloading BEN3 model…"
        ) {
            defer {
                Task { @MainActor [weak self] in
                    // Only clear the handle if this is still the
                    // in-flight download; a newer download may have
                    // replaced it.
                    if self?.ben3DownloadControl === control {
                        self?.ben3DownloadControl = nil
                        self?.setDownloadControlsVisible(false, pause: self?.ben3PauseButton, stop: self?.ben3StopButton)
                    }
                }
            }
            // Downloading is an explicit opt-in to the model folder.
            let library = MLModelLibrary(
                settings: self.settings,
                progressHandler: { progress in
                    Task { @MainActor [weak self] in
                        self?.showDownloadProgress(progress, indicator: self?.ben3ProgressIndicator, statusLabel: self?.ben3StatusLabel)
                    }
                }
            )
            library.isEnabled = true
            _ = try await library.automaticBEN3ModelURL(control: control)
            try library.linkUsualBEN3Model()
        }
    }

    @objc private func downloadVoiceIsolation() {
        let control = ModelDownloadControl()
        voiceIsolationDownloadControl = control
        setDownloadControlsVisible(true, pause: voiceIsolationPauseButton, stop: voiceIsolationStopButton)
        downloadStatus(
            voiceIsolationDownloadButton,
            indicator: voiceIsolationProgressIndicator,
            statusLabel: voiceIsolationStatusLabel,
            initialStatus: "Downloading voice isolation model…"
        ) {
            defer {
                Task { @MainActor [weak self] in
                    if self?.voiceIsolationDownloadControl === control {
                        self?.voiceIsolationDownloadControl = nil
                        self?.setDownloadControlsVisible(false, pause: self?.voiceIsolationPauseButton, stop: self?.voiceIsolationStopButton)
                    }
                }
            }
            let library = MLModelLibrary(
                settings: self.settings,
                progressHandler: { progress in
                    Task { @MainActor [weak self] in
                        self?.showDownloadProgress(progress, indicator: self?.voiceIsolationProgressIndicator, statusLabel: self?.voiceIsolationStatusLabel)
                    }
                }
            )
            library.isEnabled = true
            _ = try await library.automaticVoiceIsolationModelURL(control: control)
        }
    }

    @objc private func openBEN3Location() {
        let library = MLModelLibrary(settings: settings)
        let modelURL = settings.finderImageBackgroundRemovalModelURL ?? library.automaticBEN3ModelURL
        guard let modelURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([modelURL])
    }

    @objc private func openVoiceIsolationLocation() {
        let library = MLModelLibrary(settings: settings)
        let modelURL = settings.finderVoiceIsolationModelURL ?? library.automaticVoiceIsolationModelURL
        guard let modelURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([modelURL])
    }
}

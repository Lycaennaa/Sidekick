import AppKit
import Foundation
import OSLog
import UniformTypeIdentifiers

@MainActor
final class FinderVoiceIsolationActionController {
    private static let logger = Logger(subsystem: "Sidekick", category: "FinderVoiceIsolation")
    private let settings: AppSettings
    private var activeJobID: UUID?
    var activeProcessingTask: Task<Void, Never>?
    var taskForTermination: Task<Void, Never>? { activeProcessingTask }
    private var progressPanel: NSPanel?

    init(settings: AppSettings) {
        self.settings = settings
    }

    func handle(_ requestURLs: [URL]) {
        guard !requestURLs.isEmpty else { return }
        Self.logger.info("Controller received \(requestURLs.count, privacy: .public) request URL(s).")
        let requests = requestURLs.compactMap { FinderVoiceIsolationRequestURL.request(from: $0) }
        guard requests.count == 1, let request = requests.first else {
            Self.logger.error("Request URL parsing failed.")
            presentError("The selected media request could not be read.")
            return
        }
        guard activeJobID == nil else {
            Self.logger.error("A second voice isolation job was rejected.")
            presentError("A voice isolation job is already running.")
            return
        }
        guard FinderVoiceIsolationCapability.isAvailable else {
            Self.logger.error("Voice isolation action rejected because Metal tier 2 is unavailable.")
            presentError("Voice isolation is unavailable on this Mac.")
            return
        }
        guard settings.finderVoiceIsolationEnabled else {
            Self.logger.error("Voice isolation action rejected because voice isolation is disabled in Settings.")
            presentError("Voice isolation is turned off in Settings.")
            return
        }

        let jobID = UUID()
        activeJobID = jobID
        Self.logger.info("Showing progress window before model selection or processing.")
        showProgress(for: request.sourceURL)
        let processingTask = Task { [weak self] in
            guard let self else { return }
            guard let modelURL = await self.resolveModelURL() else {
                Self.logger.info("No model could be resolved for the voice isolation job.")
                self.closeProgressPanel()
                self.activeJobID = nil
                return
            }
            // Revalidate after the awaited resolution: a toggle-off
            // during a long download must not let the job proceed.
            guard settings.finderVoiceIsolationEnabled else {
                Self.logger.error("Voice isolation was disabled while the model was resolving.")
                self.closeProgressPanel()
                self.activeJobID = nil
                self.activeProcessingTask = nil
                return
            }

            Self.logger.info("Starting media processing.")
            let processor = VoiceIsolationMediaProcessor()
            do {
                let outputURL = try await Task.detached(priority: .userInitiated) {
                    try await processor.process(request, modelURL: modelURL)
                }.value
                guard self.activeJobID == jobID else { return }
                Self.logger.info("Media processing completed.")
                self.closeProgressPanel()
                self.activeJobID = nil
                NSWorkspace.shared.activateFileViewerSelecting([outputURL])
                self.activeProcessingTask = nil
            } catch {
                guard self.activeJobID == jobID else { return }
                Self.logger.error("Media processing failed.")
                self.closeProgressPanel()
                self.activeJobID = nil
                self.presentError(error.localizedDescription)
                self.activeProcessingTask = nil
            }
        }
        activeProcessingTask = processingTask
    }
    private func showProgress(for sourceURL: URL) {
        let panelWidth: CGFloat = 440
        let panelHeight: CGFloat = 92
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight),
            styleMask: [.titled, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "Voice Isolation"
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false

        let contentView = NSView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight))
        let indicator = NSProgressIndicator(frame: NSRect(x: 20, y: 36, width: 20, height: 20))
        indicator.style = .spinning
        indicator.isIndeterminate = true
        indicator.startAnimation(nil)

        let statusText = "Voice isolation for “\(sourceURL.lastPathComponent)” is in progress…"
        let statusLabel = NSTextField(wrappingLabelWithString: statusText)
        statusLabel.frame = NSRect(x: 56, y: 22, width: 360, height: 44)
        contentView.addSubview(indicator)
        contentView.addSubview(statusLabel)
        panel.contentView = contentView

        progressPanel = panel
        let didSetRegularPolicy: Bool
        if NSApp.activationPolicy() == .accessory {
            didSetRegularPolicy = NSApp.setActivationPolicy(.regular)
        } else {
            didSetRegularPolicy = true
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        let isRegularPolicy = NSApp.activationPolicy() == .regular
        Self.logger.info(
            """
            Progress panel state: visible=\(panel.isVisible, privacy: .public), \
            key=\(panel.isKeyWindow, privacy: .public), \
            regularPolicy=\(isRegularPolicy, privacy: .public), \
            policyChangeSucceeded=\(didSetRegularPolicy, privacy: .public).
            """
        )
    }

    private func closeProgressPanel() {
        Self.logger.info("Closing progress panel.")
        progressPanel?.close()
        progressPanel = nil
        restoreAccessoryPolicyIfPossible()
    }

    private func restoreAccessoryPolicyIfPossible() {
        let hasVisibleWindow = NSApp.windows.contains(where: \.isVisible)
        if !hasVisibleWindow {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    /// Resolves a `.wvi` model for the job: a saved Settings selection,
    /// the automatic `~/Library/Application Support/LycaennaaML` download when enabled, or the picker.
    private func resolveModelURL() async -> URL? {
        if let savedURL = settings.finderVoiceIsolationModelURL,
           AppSettings.isReadableVoiceIsolationModel(savedURL) {
            Self.logger.info("Using the saved model.")
            return savedURL
        }
        if settings.finderVoiceIsolationModelURL != nil {
            // The stored selection exists but is not readable (file
            // moved, drive unmounted). Keep the stored choice and do
            // not silently replace it with an automatic download;
            // let the user pick a model instead.
            Self.logger.error("The stored voice isolation model is no longer readable.")
            return pickModelURL()
        }
        if let automaticURL = try? await MLModelLibrary(settings: settings)
            .automaticVoiceIsolationModelURL(),
           AppSettings.isReadableVoiceIsolationModel(automaticURL) {
            Self.logger.info("Using the automatic model from \(MLModelLibrary.displayPath).")
            return automaticURL
        }
        return pickModelURL()
    }

    private func pickModelURL() -> URL? {
        let panel = NSOpenPanel()
        Self.logger.info("Presenting model picker.")
        panel.title = "Choose Voice Isolation Model"
        panel.message = "Choose a converted Voice Isolator .wvi model file."
        panel.prompt = "Use Model"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "wvi") ?? .data]
        if NSApp.activationPolicy() == .accessory {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK,
              let selectedURL = panel.url?.standardizedFileURL,
              AppSettings.isReadableVoiceIsolationModel(selectedURL) else {
            Self.logger.info("Model picker was cancelled or returned an unreadable model.")
            restoreAccessoryPolicyIfPossible()
            return nil
        }
        Self.logger.info("Model picker returned a readable model.")
        settings.finderVoiceIsolationModelURL = selectedURL
        return selectedURL
    }
    private func presentError(_ message: String) {
        Self.logger.error("Presenting voice isolation failure alert.")
        let alert = NSAlert()
        alert.messageText = "Voice Isolation Failed"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        if NSApp.activationPolicy() == .accessory {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
        restoreAccessoryPolicyIfPossible()
    }
}

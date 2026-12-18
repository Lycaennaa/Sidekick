import AppKit
import Foundation
import OSLog
import UniformTypeIdentifiers

@MainActor
final class FinderVoiceIsolationActionController {
    private static let logger = Logger(subsystem: "Sidekick", category: "FinderVoiceIsolation")
    private static let modelPathKey = "finderVoiceIsolationModelPath"
    private var activeJobID: UUID?
    var activeProcessingTask: Task<Void, Never>?
    var taskForTermination: Task<Void, Never>? { activeProcessingTask }
    private var progressPanel: NSPanel?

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
            presentError("Voice isolation requires Metal tier 2 support on this Mac.")
            return
        }

        let jobID = UUID()
        activeJobID = jobID
        Self.logger.info("Showing progress window before model selection or processing.")
        showProgress(for: request.sourceURL)
        guard let modelURL = modelURL() else {
            Self.logger.info("Model selection was cancelled.")
            closeProgressPanel()
            activeJobID = nil
            return
        }

        Self.logger.info("Starting media processing.")
        let processor = VoiceIsolationMediaProcessor()
        let processingTask = Task { [weak self] in
            do {
                let outputURL = try await Task.detached(priority: .userInitiated) {
                    try await processor.process(request, modelURL: modelURL)
                }.value
                guard let self, self.activeJobID == jobID else { return }
                Self.logger.info("Media processing completed.")
                self.closeProgressPanel()
                self.activeJobID = nil
                NSWorkspace.shared.activateFileViewerSelecting([outputURL])
                self.activeProcessingTask = nil
            } catch {
                guard let self, self.activeJobID == jobID else { return }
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

    private func modelURL() -> URL? {
        let defaults = UserDefaults.standard
        if let path = defaults.string(forKey: Self.modelPathKey) {
            let savedURL = URL(fileURLWithPath: path).standardizedFileURL
            if Self.isReadableModel(savedURL) {
                Self.logger.info("Using the saved model.")
                return savedURL
            }
            defaults.removeObject(forKey: Self.modelPathKey)
        }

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
              Self.isReadableModel(selectedURL) else {
            Self.logger.info("Model picker was cancelled or returned an unreadable model.")
            restoreAccessoryPolicyIfPossible()
            return nil
        }
        Self.logger.info("Model picker returned a readable model.")
        defaults.set(selectedURL.path, forKey: Self.modelPathKey)
        return selectedURL
    }

    private static func isReadableModel(_ url: URL) -> Bool {
        url.pathExtension.caseInsensitiveCompare("wvi") == .orderedSame
            && FileManager.default.isReadableFile(atPath: url.path)
            && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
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

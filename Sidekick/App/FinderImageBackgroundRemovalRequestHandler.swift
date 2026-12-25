import Foundation
import OSLog

@MainActor
final class FinderImageBackgroundRemovalRequestHandler {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.lycaennaa.sidekick",
        category: "FinderBackgroundRemovalHost"
    )

    typealias ToastPresenter = @MainActor (
        String,
        String?,
        FinderImageBackgroundRemovalController.FeedbackKind,
        UInt64?
    ) -> UInt64?

    private let toastPresenter: ToastPresenter
    private let modelURLProvider: @MainActor () -> URL?
    private let processor: FinderImageBackgroundRemovalController.Processor
    private var controller: FinderImageBackgroundRemovalController?

    var taskForTermination: Task<Void, Never>? { controller?.taskForTermination }

    private let requestDirectoryURL: URL?

    init(
        toastPresenter: @escaping ToastPresenter,
        modelURLProvider: @escaping @MainActor () -> URL?,
        processor: @escaping FinderImageBackgroundRemovalController.Processor =
            FinderImageBackgroundRemovalController.defaultProcessor,
        requestDirectoryURL: URL? = nil
    ) {
        self.toastPresenter = toastPresenter
        self.modelURLProvider = modelURLProvider
        self.processor = processor
        self.requestDirectoryURL = requestDirectoryURL
    }

    static func discardRequestsDuringTermination(_ requestURLs: [URL]) {
        let discardedRequestCount = requestURLs.compactMap {
            FinderImageBackgroundRemovalRequestURL.request(from: $0)
        }.count
        logger.error("Ignoring \(requestURLs.count, privacy: .public) image-removal URL(s) during termination")
        logger.error("Discarded \(discardedRequestCount, privacy: .public) one-shot request record(s)")
    }

    func handle(_ requestURLs: [URL], integrationEnabled: Bool, modelEnabled: Bool) {
        guard !requestURLs.isEmpty else { return }
        Self.logger.info("Received \(requestURLs.count, privacy: .public) image-removal URL(s)")
        guard integrationEnabled else {
            Self.logger.error("Ignoring the Finder request because integration is disabled in Settings")
            for requestURL in requestURLs {
                FinderImageBackgroundRemovalRequestURL.discard(
                    requestURL,
                    requestDirectoryURL: requestDirectoryURL
                )
            }
            return
        }
        guard modelEnabled else {
            Self.logger.error("Ignoring the Finder request because background removal is disabled in Settings")
            for requestURL in requestURLs {
                FinderImageBackgroundRemovalRequestURL.discard(
                    requestURL,
                    requestDirectoryURL: requestDirectoryURL
                )
            }
            return
        }
        if controller == nil {
            controller = makeController()
        }
        Self.logger.info("Forwarding the Finder request to the background-removal controller")
        controller?.handle(requestURLs)
    }

    private func makeController() -> FinderImageBackgroundRemovalController {
        var progressGeneration: UInt64?
        return FinderImageBackgroundRemovalController(
            statusHandler: { [toastPresenter] message, footer, kind in
                Self.logger.info(
                    "Feedback \(String(describing: kind), privacy: .public): \(message, privacy: .public)"
                )
                if let footer {
                    Self.logger.debug("Feedback detail: \(footer, privacy: .private)")
                }
                let expectedGeneration = kind == .started ? nil : progressGeneration
                let generation = toastPresenter(message, footer, kind, expectedGeneration)
                if kind == .started {
                    progressGeneration = generation
                }
            },
            modelURLProvider: modelURLProvider,
            processor: processor,
            requestDirectoryURL: requestDirectoryURL,
            isEnabled: { FinderIntegrationSettings.isEnabled(forKey: FinderIntegrationSettings.backgroundRemovalEnabledKey, preferencesURL: FinderIntegrationSettings.preferencesURL(appBundleIdentifier: Bundle.main.bundleIdentifier ?? "", homeDirectoryURL: FileManager.default.homeDirectoryForCurrentUser)) ?? true }
        )
    }
}

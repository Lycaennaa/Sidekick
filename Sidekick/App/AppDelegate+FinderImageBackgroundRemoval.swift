import AppKit

extension AppDelegate {
    func handleFinderImageBackgroundRemovalRequests(_ urls: [URL]) {
        let requestURLs = urls.filter {
            $0.scheme?.lowercased() == FinderImageBackgroundRemovalRequestURL.scheme
        }
        guard !requestURLs.isEmpty else { return }
        guard !applicationTerminationPending, !isTerminating else {
            FinderImageBackgroundRemovalRequestHandler.discardRequestsDuringTermination(requestURLs)
            return
        }

        if finderImageBackgroundRemovalRequestHandler == nil {
            finderImageBackgroundRemovalRequestHandler = FinderImageBackgroundRemovalRequestHandler(
                toastPresenter: { [weak self] message, footer, kind, expectedGeneration in
                    guard let self else { return nil }
                    self.presentUtilityToast(
                        message,
                        style: .image,
                        symbolName: "photo",
                        footer: footer,
                        duration: kind == .finished ? nil : 3600,
                        expectedGeneration: expectedGeneration,
                        interruptsPendingOperations: kind == .started
                    )
                    return self.utilityToastGeneration
                },
                modelURLProvider: { [weak self] in
                    self?.settings.finderImageBackgroundRemovalModelURL
                }
            )
        }
        finderImageBackgroundRemovalRequestHandler?.handle(
            requestURLs,
            integrationEnabled: settings.finderIntegrationEnabled,
            modelEnabled: settings.finderBackgroundRemovalEnabled
        )
    }
}

import AppKit

extension AppDelegate {
    func installAutoQuitController() {
        let controller = AutoQuitController()
        autoQuitController = controller
        controller.onChange = { [weak self] in
            self?.toolsWindowController?.refreshAutoQuitView()
        }
        twitchNotificationController?.onAutoQuitForceQuitCancellation = { [weak controller] identifier in
            controller?.forceQuitCancellationRequested(notificationIdentifier: identifier)
        }
        if settings.automationFeaturesEnabled {
            controller.start()
        } else {
            controller.stopAndCancelPendingQuits()
        }
    }
}

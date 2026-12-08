import UserNotifications

extension TwitchNotificationController {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let identifier = response.notification.request.identifier
        let shouldCancel = response.actionIdentifier == "Sidekick.AutoQuit.CancelForceQuit"
        completionHandler()
        guard shouldCancel else { return }
        Task { @MainActor [weak self] in
            self?.onAutoQuitForceQuitCancellation?(identifier)
        }
    }

}

import AppKit

extension AppDelegate {
    func installFinderOpenTrashAlertMonitor() {
        guard settings.finderIntegrationEnabled else { return }
        guard finderOpenTrashAlertMonitor == nil else { return }

        if !CrossAppTextSelectionReader().isAccessibilityTrusted {
            _ = CrossAppTextSelectionReader.requestAccessibilityPermissionPrompt()
        }
        let monitor = FinderOpenTrashAlertMonitor(
            onOpenTrashAlert: { [weak self] applicationURL in
                guard let self,
                      let requestURL = FinderCloseAndTrashRequestURL.make(for: applicationURL) else {
                    return
                }
                if self.finderCloseAndTrashController == nil {
                    self.finderCloseAndTrashController = FinderCloseAndTrashController()
                }
                self.finderCloseAndTrashController?.handle([requestURL])
            },
            onGatekeeperWarning: { [weak self] warning in
                guard let self else { return }
                if self.finderGatekeeperAlertController == nil {
                    self.finderGatekeeperAlertController = FinderGatekeeperAlertController()
                }
                self.finderGatekeeperAlertController?.handle(warning)
            }
        )
        finderOpenTrashAlertMonitor = monitor
        monitor.start()
    }
}

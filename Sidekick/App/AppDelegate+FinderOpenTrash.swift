import AppKit

extension AppDelegate {
    func installFinderOpenTrashAlertMonitor() {
        guard finderOpenTrashAlertMonitor == nil else { return }
        let monitor = FinderOpenTrashAlertMonitor { [weak self] applicationURL in
            guard let self,
                  let requestURL = FinderCloseAndTrashRequestURL.make(for: applicationURL) else {
                return
            }
            if self.finderCloseAndTrashController == nil {
                self.finderCloseAndTrashController = FinderCloseAndTrashController()
            }
            self.finderCloseAndTrashController?.handle([requestURL])
        }
        finderOpenTrashAlertMonitor = monitor
        monitor.start()
    }
}

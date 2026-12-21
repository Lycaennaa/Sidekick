import AppKit

extension AppLauncherPanelController {
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        switch rows[row] {
        case .calculator(let result, let isAlternative):
            return AppLauncherCalculatorResultRowView(
                result: result,
                isHistory: isShowingCalculatorHistory,
                isAlternative: isAlternative
            )
        case .androidEmulator(let emulator):
            return AppLauncherAndroidEmulatorResultRowView(emulator: emulator)
        case .application(let application):
            return AppLauncherResultRowView(
                application: application,
                isHidden: hiddenApplicationPaths.contains(application.id)
            )
        case .command(let command):
            return AppLauncherResultRowView(command: command)
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        AppLauncherTableRowView()
    }
}

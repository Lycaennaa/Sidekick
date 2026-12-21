import AppKit

@MainActor
extension AppLauncherPanelController {
    func makeContextMenu(for row: AppLauncherPanelRow? = nil) -> NSMenu {
        let menu = NSMenu()

        if let row {
            switch row {
            case .application(let application):
                menu.addItem(menuItem(
                    "Copy Path",
                    action: #selector(copyApplicationPath(_:)),
                    value: application.url.path
                ))
                menu.addItem(menuItem(
                    "Reveal in Finder",
                    action: #selector(revealApplicationInFinder(_:)),
                    value: application.url.path
                ))
                menu.addItem(.separator())
                let isHidden = hiddenApplicationPaths.contains(application.id)
                menu.addItem(menuItem(
                    isHidden ? "Unhide App" : "Hide from Launcher",
                    action: #selector(toggleHiddenApplication(_:)),
                    value: application.id
                ))
            case .androidEmulator(let emulator):
                appendAndroidEmulatorActions(to: menu, for: emulator)
            case .command:
                break
            case .calculator(let result, _):
                appendCalculatorResultActions(to: menu, for: result)
            }
        }

        if !hiddenApplicationPaths.isEmpty {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            let showHiddenItem = menuItem(
                "Show Hidden Apps",
                action: #selector(toggleShowingHiddenApplications(_:)),
                value: nil
            )
            showHiddenItem.state = showsHiddenApplications ? .on : .off
            menu.addItem(showHiddenItem)
            menu.addItem(menuItem(
                "Restore All Hidden Apps",
                action: #selector(restoreAllHiddenApplications(_:)),
                value: nil
            ))
        }

        appendCalculatorHistoryActions(to: menu)
        appendCalculatorGuideAction(to: menu)
        return menu
    }

    func refreshContextMenu() {
        (panel.contentView as? AppLauncherSurfaceView)?.menu = makeContextMenu()
    }

    private func appendAndroidEmulatorActions(to menu: NSMenu, for emulator: AppLauncherAndroidEmulator) {
        let actionTitle: String
        if case .running = emulator.status {
            actionTitle = "Shutdown Emulator"
        } else {
            actionTitle = "Boot Emulator"
        }
        menu.addItem(menuItem(
            actionTitle,
            action: #selector(activateAndroidEmulator(_:)),
            value: emulator
        ))
        menu.addItem(menuItem(
            "Copy AVD Name",
            action: #selector(copyAndroidEmulatorName(_:)),
            value: emulator.name
        ))
    }

    private func menuItem(_ title: String, action: Selector, value: Any?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = value
        return item
    }

    @objc private func copyApplicationPath(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    @objc private func revealApplicationInFinder(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    @objc private func toggleHiddenApplication(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        var updatedPaths = hiddenApplicationPaths
        if updatedPaths.contains(path) {
            updatedPaths.remove(path)
        } else {
            updatedPaths.insert(path)
        }
        updateHiddenApplicationPaths(updatedPaths)
        onHiddenApplicationPathsChange?(updatedPaths)
    }

    @objc private func toggleShowingHiddenApplications(_ sender: Any?) {
        let selectedID = selectedRowIdentifier
        showsHiddenApplications.toggle()
        refreshContextMenu()
        updateResults(preservingSelection: selectedID)
    }

    @objc private func restoreAllHiddenApplications(_ sender: Any?) {
        guard !hiddenApplicationPaths.isEmpty else { return }
        hiddenApplicationPaths = []
        showsHiddenApplications = false
        refreshContextMenu()
        onHiddenApplicationPathsChange?([])
        updateResults(preservingSelection: selectedRowIdentifier)
    }

    @objc private func activateAndroidEmulator(_ sender: NSMenuItem) {
        guard let emulator = sender.representedObject as? AppLauncherAndroidEmulator else { return }
        closePalette()
        onActivateAndroidEmulator?(emulator)
    }

    @objc private func copyAndroidEmulatorName(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(name, forType: .string)
    }
}

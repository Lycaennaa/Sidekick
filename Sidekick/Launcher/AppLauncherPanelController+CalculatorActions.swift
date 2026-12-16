import AppKit
import Carbon.HIToolbox

@MainActor
extension AppLauncherPanelController {
    func appendCalculatorResultActions(to menu: NSMenu, for result: AppLauncherCalculatorResult) {
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(calculatorMenuItem(
            "Copy Answer",
            action: #selector(copyCalculatorAnswer(_:)),
            value: result.id.uuidString
        ))
        menu.addItem(calculatorMenuItem(
            "Paste Answer",
            action: #selector(pasteCalculatorAnswer(_:)),
            value: result.id.uuidString
        ))
        menu.addItem(calculatorMenuItem(
            "Reuse Query",
            action: #selector(reuseCalculatorQuery(_:)),
            value: result.query
        ))
        if let swappedQuery = result.swappedQuery {
            menu.addItem(calculatorMenuItem(
                "Swap Units",
                action: #selector(swapCalculatorUnits(_:)),
                value: swappedQuery
            ))
        }
    }

    func appendCalculatorHistoryActions(to menu: NSMenu) {
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(calculatorMenuItem(
            "Show Calculation History",
            action: #selector(showCalculatorHistory(_:)),
            value: nil
        ))
        if isShowingCalculatorHistory {
            menu.addItem(calculatorMenuItem(
                "Clear Calculation History",
                action: #selector(clearCalculatorHistory(_:)),
                value: nil
            ))
        }
    }

    func appendCalculatorGuideAction(to menu: NSMenu) {
        menu.addItem(calculatorMenuItem(
            "Natural Language Calculator Guide",
            action: #selector(showCalculatorGuide(_:)),
            value: nil
        ))
    }

    @objc func showCalculatorGuide(_ sender: Any?) {
        AppLauncherCalculatorGuide.show()
        panel.makeFirstResponder(searchField)
    }

    func showActionPanel() {
        let menu = makeContextMenu(for: selectedPanelRow)
        guard let contentView = panel.contentView else { return }

        if tableView.selectedRow >= 0 {
            let rowFrame = tableView.rect(ofRow: tableView.selectedRow)
            menu.popUp(
                positioning: nil,
                at: NSPoint(x: rowFrame.minX + 16, y: rowFrame.minY + 8),
                in: tableView
            )
        } else {
            menu.popUp(positioning: nil, at: NSPoint(x: 18, y: 18), in: contentView)
        }
    }

    func performCalculatorAction(_ result: AppLauncherCalculatorResult, paste: Bool) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(result.answer, forType: .string) else { return }

        calculatorHistory.record(result)
        closePalette()
        guard paste else { return }

        NSApp.hide(nil)
        DispatchQueue.main.async {
            guard let source = CGEventSource(stateID: .combinedSessionState),
                  let keyDown = CGEvent(
                    keyboardEventSource: source,
                    virtualKey: UInt16(kVK_ANSI_V),
                    keyDown: true
                  ),
                  let keyUp = CGEvent(
                    keyboardEventSource: source,
                    virtualKey: UInt16(kVK_ANSI_V),
                    keyDown: false
                  ) else {
                return
            }
            keyDown.flags = .maskCommand
            keyUp.flags = .maskCommand
            keyDown.post(tap: .cgSessionEventTap)
            keyUp.post(tap: .cgSessionEventTap)
        }
    }

    @objc private func copyCalculatorAnswer(_ sender: NSMenuItem) {
        guard let result = calculatorResult(for: sender) else { return }
        performCalculatorAction(result, paste: false)
    }

    @objc private func pasteCalculatorAnswer(_ sender: NSMenuItem) {
        guard let result = calculatorResult(for: sender) else { return }
        performCalculatorAction(result, paste: true)
    }

    @objc private func reuseCalculatorQuery(_ sender: NSMenuItem) {
        guard let query = sender.representedObject as? String else { return }
        searchField.stringValue = query
        isShowingCalculatorHistory = false
        updateResults()
        panel.makeFirstResponder(searchField)
    }

    @objc private func swapCalculatorUnits(_ sender: NSMenuItem) {
        guard let query = sender.representedObject as? String else { return }
        searchField.stringValue = query
        isShowingCalculatorHistory = false
        updateResults()
        panel.makeFirstResponder(searchField)
    }

    @objc private func showCalculatorHistory(_ sender: Any?) {
        searchField.stringValue = ""
        isShowingCalculatorHistory = true
        updateResults()
        panel.makeFirstResponder(searchField)
    }

    @objc private func clearCalculatorHistory(_ sender: Any?) {
        calculatorHistory.clear()
        if isShowingCalculatorHistory {
            updateResults()
        }
    }

    private func calculatorResult(for sender: NSMenuItem) -> AppLauncherCalculatorResult? {
        guard let rawID = sender.representedObject as? String,
              let id = UUID(uuidString: rawID) else {
            return nil
        }
        return calculatorResult(withID: id)
    }

    private func calculatorMenuItem(
        _ title: String,
        action: Selector,
        value: Any?
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = value
        return item
    }
}

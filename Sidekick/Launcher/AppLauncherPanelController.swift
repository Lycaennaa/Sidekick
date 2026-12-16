import AppKit
import Carbon.HIToolbox

@MainActor
final class AppLauncherPanelController: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSSearchFieldDelegate {
    var onLaunchApplication: ((AppLauncherApplication) -> Void)?
    var onHiddenApplicationPathsChange: ((Set<String>) -> Void)?

    let panel: AppLauncherPanel
    let searchField = NSSearchField()
    private let noResultsLabel = NSTextField(labelWithString: "No results")
    private let scrollView = NSScrollView()
    let tableView = AppLauncherTableView()
    private var applications: [AppLauncherApplication] = []
    private var rows: [AppLauncherPanelRow] = []
    let calculatorHistory: AppLauncherCalculatorHistoryStore
    var isShowingCalculatorHistory = false
    private var hiddenApplicationPaths: Set<String> = []
    private var showsHiddenApplications = false
    private var scrollViewHeightConstraint: NSLayoutConstraint?
    private static let compactPanelHeight: CGFloat = 78
    private static let maximumResultsHeight: CGFloat = 310
    private static let applicationRowHeight: CGFloat = 62
    private var keyEventMonitor: Any?

    override convenience init() {
        self.init(calculatorHistory: AppLauncherCalculatorHistoryStore())
    }

    init(calculatorHistory: AppLauncherCalculatorHistoryStore) {
        self.calculatorHistory = calculatorHistory
        panel = AppLauncherPanel(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 78),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        super.init()
        configurePanel()
        configureContent()
    }

    func toggle(applications: [AppLauncherApplication]) {
        if panel.isVisible {
            closePalette()
        } else {
            open(applications: applications)
        }
    }

    func open(applications: [AppLauncherApplication]) {
        self.applications = applications
        isShowingCalculatorHistory = false

        searchField.stringValue = ""
        updateResults()
        centerPanel()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)
        installKeyEventMonitor()
    }

    func updateApplications(_ applications: [AppLauncherApplication]) {
        self.applications = applications
        guard panel.isVisible else { return }
        updateResults(preservingSelection: selectedRowIdentifier)
    }


    func updateHiddenApplicationPaths(_ paths: Set<String>) {
        let selectedID = selectedRowIdentifier
        let normalizedPaths = Set(paths.filter { !$0.isEmpty })
        guard normalizedPaths != hiddenApplicationPaths else { return }
        hiddenApplicationPaths = normalizedPaths
        refreshContextMenu()
        guard panel.isVisible else { return }
        updateResults(preservingSelection: selectedID)
    }


    func closePalette() {
        guard panel.isVisible else { return }
        removeKeyEventMonitor()
        panel.orderOut(nil)
    }

    func refreshAppearance() {
        let surfaceColor = AppTheme.surface
        panel.backgroundColor = surfaceColor
        panel.contentView?.layer?.backgroundColor = surfaceColor.cgColor
        panel.contentView?.layer?.borderColor = AppTheme.border.cgColor
        searchField.drawsBackground = true
        searchField.backgroundColor = surfaceColor
        scrollView.backgroundColor = surfaceColor
        tableView.backgroundColor = surfaceColor
        noResultsLabel.textColor = AppTheme.secondaryText
        tableView.reloadData()
    }

    func windowDidResignKey(_ notification: Notification) {
        closePalette()
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        switch rows[row] {
        case .calculator(let result, let isAlternative):
            return AppLauncherCalculatorResultRowView(
                result: result,
                isHistory: isShowingCalculatorHistory,
                isAlternative: isAlternative
            )
        case .application(let application):
            return AppLauncherResultRowView(
                application: application,
                isHidden: hiddenApplicationPaths.contains(application.id)
            )
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        AppLauncherTableRowView()
    }


    func controlTextDidChange(_ notification: Notification) {
        isShowingCalculatorHistory = false
        updateResults()
    }


    @objc private func launchSelectedApplication() {
        if let result = selectedCalculatorResult {
            performCalculatorAction(result, paste: false)
            return
        }
        guard let application = selectedApplication else { return }
        closePalette()
        onLaunchApplication?(application)
    }


    var selectedApplication: AppLauncherApplication? {
        guard rows.indices.contains(tableView.selectedRow),
              case .application(let application) = rows[tableView.selectedRow] else {
            return nil
        }
        return application
    }

    var selectedCalculatorResult: AppLauncherCalculatorResult? {
        guard rows.indices.contains(tableView.selectedRow),
              case .calculator(let result, _) = rows[tableView.selectedRow] else {
            return nil
        }
        return result
    }
    var selectedPanelRow: AppLauncherPanelRow? {
        guard rows.indices.contains(tableView.selectedRow) else { return nil }
        return rows[tableView.selectedRow]
    }

    var selectedRowIdentifier: AppLauncherPanelRow.Identifier? {
        guard rows.indices.contains(tableView.selectedRow) else { return nil }
        return rows[tableView.selectedRow].selectionIdentifier(isHistoryEntry: isShowingCalculatorHistory)
    }

    func calculatorResult(withID id: UUID) -> AppLauncherCalculatorResult? {
        for row in rows {
            if case .calculator(let result, _) = row, result.id == id {
                return result
            }
        }
        return nil
    }


    private func configurePanel() {
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = AppTheme.surface
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.animationBehavior = .utilityWindow
        panel.delegate = self
    }

    private func configureContent() {
        let surface = AppLauncherSurfaceView(frame: panel.contentView?.bounds ?? .zero)
        surface.onAppearanceChange = { [weak self] in self?.refreshAppearance() }
        surface.autoresizingMask = [.width, .height]
        panel.contentView = surface

        searchField.placeholderString = "Search apps or calculate · ⌘/ for guide"

        searchField.font = .systemFont(ofSize: 20)
        searchField.focusRingType = .default
        searchField.delegate = self
        searchField.setAccessibilityLabel("Search applications or calculate")


        noResultsLabel.font = .systemFont(ofSize: 13)
        noResultsLabel.textColor = AppTheme.secondaryText
        noResultsLabel.isHidden = true

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("application"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = Self.applicationRowHeight
        tableView.intercellSpacing = .zero
        tableView.selectionHighlightStyle = .regular
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(launchSelectedApplication)
        tableView.contextMenuProvider = { [weak self] row in
            guard let self else { return nil }
            let panelRow = self.rows.indices.contains(row) ? self.rows[row] : nil
            return self.makeContextMenu(for: panelRow)
        }


        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [searchField, noResultsLabel, scrollView])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)
        surface.menu = makeContextMenu()

        let resultsHeight = scrollView.heightAnchor.constraint(equalToConstant: 0)
        scrollViewHeightConstraint = resultsHeight

        NSLayoutConstraint.activate([
            searchField.heightAnchor.constraint(equalToConstant: 42),
            resultsHeight,
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -18)
        ])
        refreshAppearance()
    }

    private func centerPanel() {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let frame = panel.frame
        panel.setFrameOrigin(NSPoint(
            x: visibleFrame.midX - frame.width / 2,
            y: visibleFrame.midY - frame.height / 2
        ))
    }

    func updateResults(preservingSelection selectedID: AppLauncherPanelRow.Identifier? = nil) {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty && isShowingCalculatorHistory {
            rows = calculatorHistory.entries.enumerated().map { offset, result in
                .calculator(result, isAlternative: offset > 0)
            }
        } else {
            isShowingCalculatorHistory = false
            let calculatorRows = AppLauncherCalculatorQueryParser.results(for: query)
                .enumerated()
                .map { offset, result in
                    AppLauncherPanelRow.calculator(result, isAlternative: offset > 0)
                }
            let searchableApplications = showsHiddenApplications
                ? applications
                : applications.filter { !hiddenApplicationPaths.contains($0.id) }
            let applicationRows = AppLauncherSearch.results(for: query, in: searchableApplications)
                .map { AppLauncherPanelRow.application($0) }
            rows = calculatorRows + applicationRows
        }
        tableView.reloadData()

        let rowCount = rows.count
        let hasQuery = !query.isEmpty
        let hasNoResults = (hasQuery || isShowingCalculatorHistory) && rowCount == 0
        noResultsLabel.stringValue = isShowingCalculatorHistory ? "No calculation history" : "No results"
        noResultsLabel.isHidden = !hasNoResults
        scrollView.isHidden = rowCount == 0

        let resultsHeight = min(
            CGFloat(rowCount) * Self.applicationRowHeight,
            Self.maximumResultsHeight
        )
        scrollViewHeightConstraint?.constant = resultsHeight
        let additionalHeight = rowCount == 0
            ? (hasNoResults ? 10 + noResultsLabel.intrinsicContentSize.height : 0)
            : 10 + resultsHeight
        resizePanel(to: Self.compactPanelHeight + additionalHeight)

        guard rowCount > 0 else {
            tableView.deselectAll(nil)
            return
        }

        let selectedRow = selectedID.flatMap { identifier in
            rows.firstIndex { $0.selectionIdentifier(isHistoryEntry: isShowingCalculatorHistory) == identifier }
        } ?? 0
        tableView.selectRowIndexes(IndexSet(integer: selectedRow), byExtendingSelection: false)
        tableView.scrollRowToVisible(selectedRow)
    }


    private func resizePanel(to height: CGFloat) {
        guard abs(panel.frame.height - height) > 0.5 else { return }
        let frame = panel.frame
        panel.setFrame(
            NSRect(
                x: frame.midX - frame.width / 2,
                y: frame.midY - height / 2,
                width: frame.width,
                height: height
            ),
            display: true,
            animate: false
        )
    }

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

    private func menuItem(_ title: String, action: Selector, value: Any?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = value
        return item
    }


    private func refreshContextMenu() {
        (panel.contentView as? AppLauncherSurfaceView)?.menu = makeContextMenu()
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


    private func moveSelection(by offset: Int) {
        let rowCount = rows.count
        guard rowCount > 0 else { return }
        let currentRow = tableView.selectedRow
        let nextRow = min(max(currentRow + offset, 0), rowCount - 1)
        tableView.selectRowIndexes(IndexSet(integer: nextRow), byExtendingSelection: false)
        tableView.scrollRowToVisible(nextRow)
    }


    private func installKeyEventMonitor() {
        removeKeyEventMonitor()
        keyEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isKeyWindow else { return event }
            if event.keyCode == UInt16(kVK_ANSI_Slash), event.modifierFlags.contains(.command) {
                self.showCalculatorGuide(nil)
                return nil
            }
            if event.keyCode == UInt16(kVK_ANSI_K), event.modifierFlags.contains(.command) {
                self.showActionPanel()
                return nil
            }
            switch event.keyCode {
            case UInt16(kVK_Escape):
                self.closePalette()
                return nil
            case UInt16(kVK_UpArrow):
                self.moveSelection(by: -1)
                return nil
            case UInt16(kVK_DownArrow):
                self.moveSelection(by: 1)
                return nil
            case UInt16(kVK_Return), UInt16(kVK_ANSI_KeypadEnter):
                if let result = self.selectedCalculatorResult {
                    self.performCalculatorAction(result, paste: event.modifierFlags.contains(.command))
                } else {
                    self.launchSelectedApplication()
                }
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyEventMonitor() {
        guard let keyEventMonitor else { return }
        NSEvent.removeMonitor(keyEventMonitor)
        self.keyEventMonitor = nil
    }
}

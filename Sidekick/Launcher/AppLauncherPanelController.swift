import AppKit
import Carbon.HIToolbox

@MainActor
final class AppLauncherPanelController: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSSearchFieldDelegate {
    var onLaunchApplication: ((AppLauncherApplication) -> Void)?
    var onHiddenApplicationPathsChange: ((Set<String>) -> Void)?

    private let panel: AppLauncherPanel
    private let searchField = NSSearchField()
    private let noResultsLabel = NSTextField(labelWithString: "No apps found")
    private let scrollView = NSScrollView()
    private let tableView = AppLauncherTableView()
    private var applications: [AppLauncherApplication] = []
    private var results: [AppLauncherApplication] = []
    private var hiddenApplicationPaths: Set<String> = []
    private var showsHiddenApplications = false
    private var scrollViewHeightConstraint: NSLayoutConstraint?
    private static let compactPanelHeight: CGFloat = 78
    private static let maximumResultsHeight: CGFloat = 310
    private static let applicationRowHeight: CGFloat = 62
    private var keyEventMonitor: Any?

    override init() {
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
        updateResults(preservingSelection: selectedApplication?.id)
    }

    func updateHiddenApplicationPaths(_ paths: Set<String>) {
        let selectedID = selectedApplication?.id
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
        results.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard results.indices.contains(row) else { return nil }
        let application = results[row]
        return AppLauncherResultRowView(
            application: application,
            isHidden: hiddenApplicationPaths.contains(application.id)
        )
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        AppLauncherTableRowView()
    }

    func controlTextDidChange(_ notification: Notification) {
        updateResults()
    }

    @objc private func launchSelectedApplication() {
        guard let application = selectedApplication else { return }
        closePalette()
        onLaunchApplication?(application)
    }

    private var selectedApplication: AppLauncherApplication? {
        guard results.indices.contains(tableView.selectedRow) else { return nil }
        return results[tableView.selectedRow]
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

        searchField.placeholderString = "Search apps"
        searchField.font = .systemFont(ofSize: 20)
        searchField.focusRingType = .default
        searchField.delegate = self
        searchField.setAccessibilityLabel("Search applications")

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
            guard self.results.indices.contains(row) else {
                return self.makeContextMenu()
            }
            return self.makeContextMenu(for: self.results[row])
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

    private func updateResults(preservingSelection selectedID: String? = nil) {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let searchableApplications = showsHiddenApplications
            ? applications
            : applications.filter { !hiddenApplicationPaths.contains($0.id) }
        results = AppLauncherSearch.results(for: query, in: searchableApplications)
        tableView.reloadData()

        let hasQuery = !query.isEmpty
        let hasNoResults = hasQuery && results.isEmpty
        noResultsLabel.isHidden = !hasNoResults
        scrollView.isHidden = results.isEmpty

        let resultsHeight = min(
            CGFloat(results.count) * Self.applicationRowHeight,
            Self.maximumResultsHeight
        )
        scrollViewHeightConstraint?.constant = resultsHeight

        let additionalHeight = results.isEmpty
            ? (hasNoResults ? 10 + noResultsLabel.intrinsicContentSize.height : 0)
            : 10 + resultsHeight
        resizePanel(to: Self.compactPanelHeight + additionalHeight)

        guard !results.isEmpty else {
            tableView.deselectAll(nil)
            return
        }

        let selectedRow = selectedID.flatMap { identifier in
            results.firstIndex(where: { $0.id == identifier })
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

    private func makeContextMenu(for application: AppLauncherApplication? = nil) -> NSMenu {
        let menu = NSMenu()
        if let application {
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
        let selectedID = selectedApplication?.id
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
        updateResults(preservingSelection: selectedApplication?.id)
    }


    private func moveSelection(by offset: Int) {
        guard !results.isEmpty else { return }
        let currentRow = tableView.selectedRow
        let nextRow = min(max(currentRow + offset, 0), results.count - 1)
        tableView.selectRowIndexes(IndexSet(integer: nextRow), byExtendingSelection: false)
        tableView.scrollRowToVisible(nextRow)
    }

    private func installKeyEventMonitor() {
        removeKeyEventMonitor()
        keyEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isKeyWindow else { return event }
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
                self.launchSelectedApplication()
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

@MainActor
private final class AppLauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class AppLauncherSurfaceView: NSView {

    var onAppearanceChange: (() -> Void)?
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.borderWidth = 1
        refreshAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
        onAppearanceChange?()
    }

    private func refreshAppearance() {
        layer?.backgroundColor = AppTheme.surface.cgColor
        layer?.borderColor = AppTheme.border.cgColor
    }
}

@MainActor
private final class AppLauncherTableRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard AppTheme.resolvedAppearance == .amoledBlack else {
            super.drawSelection(in: dirtyRect)
            return
        }

        let selectionBounds = bounds.insetBy(dx: 2, dy: 2)
        let selection = NSBezierPath(
            roundedRect: selectionBounds,
            xRadius: 8,
            yRadius: 8
        )
        AppTheme.surface.setFill()
        selection.fill()
        NSColor.controlAccentColor.setStroke()
        selection.lineWidth = 1
        selection.stroke()
    }
}

@MainActor
private final class AppLauncherTableView: NSTableView {
    var contextMenuProvider: ((Int) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        return contextMenuProvider?(row(at: point)) ?? super.menu(for: event)
    }
}

import AppKit
import Carbon.HIToolbox

@MainActor
final class ClipboardHistoryPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class ClipboardHistoryTableView: NSTableView {
    var contextMenuProvider: ((Int) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        return contextMenuProvider?(row(at: point)) ?? super.menu(for: event)
    }
}

@MainActor
final class ClipboardHistoryPanelController: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private enum Row {
        case heading(String)
        case entry(ClipboardHistoryEntry)
    }

    var onPaste: ((ClipboardHistoryEntry, pid_t?) -> Void)?
    var onPin: ((UUID, Bool) -> Void)?
    var onDelete: ((UUID) -> Void)?
    var onClearUnpinned: (() -> Void)?

    private let panel: ClipboardHistoryPanel
    private let searchField = NSSearchField()
    private let filter = NSSegmentedControl(labels: ["All", "Pinned"], trackingMode: .selectOne, target: nil, action: nil)
    private let clearButton = NSButton(title: "Clear Unpinned History", target: nil, action: nil)
    private let noResultsLabel = NSTextField(labelWithString: "No history")
    private let scrollView = NSScrollView()
    private let tableView = ClipboardHistoryTableView()
    private var entries: [ClipboardHistoryEntry] = []
    private var searchableTextByEntryID: [UUID: String] = [:]
    private var unavailableFileEntryIDs = Set<UUID>()
    private let previewImageCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 32 * 1024 * 1024
        cache.countLimit = 512
        return cache
    }()
    private var rows: [Row] = []
    private var targetProcessIdentifier: pid_t?
    private var keyEventMonitor: Any?
    private var isPinnedOnly = false

    override init() {
        panel = ClipboardHistoryPanel(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 500),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        super.init()
        configurePanel()
        configureContent()
    }

    func open(entries: [ClipboardHistoryEntry], targetProcessIdentifier: pid_t?) {
        replaceEntries(entries)
        self.targetProcessIdentifier = targetProcessIdentifier
        searchField.stringValue = ""
        isPinnedOnly = false
        filter.selectedSegment = 0
        updateResults()
        centerPanel()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)
        installKeyEventMonitor()
    }

    func update(entries: [ClipboardHistoryEntry]) {
        replaceEntries(entries)
        guard panel.isVisible else { return }
        updateResults()
    }

    private func replaceEntries(_ entries: [ClipboardHistoryEntry]) {
        self.entries = entries
        searchableTextByEntryID = Dictionary(
            entries.map { ($0.id, $0.searchableText) },
            uniquingKeysWith: { first, _ in first }
        )
        unavailableFileEntryIDs = Set(
            entries.filter(\.hasUnavailableFileReference).map(\.id)
        )
    }

    private func previewImage(for entry: ClipboardHistoryEntry) -> NSImage? {
        let key = entry.id.uuidString as NSString
        if let cachedImage = previewImageCache.object(forKey: key) {
            return cachedImage
        }
        guard let data = entry.imagePreviewData, let image = NSImage(data: data) else { return nil }
        let cost = Int(image.size.width * image.size.height * 4)
        previewImageCache.setObject(image, forKey: key, cost: cost)
        return image
    }

    func close() {
        guard panel.isVisible else { return }
        removeKeyEventMonitor()
        panel.orderOut(nil)
    }

    func refreshAppearance() {
        let surface = AppTheme.surface
        panel.backgroundColor = surface
        panel.contentView?.layer?.backgroundColor = surface.cgColor
        panel.contentView?.layer?.borderColor = AppTheme.border.cgColor
        searchField.backgroundColor = surface
        scrollView.backgroundColor = surface
        tableView.backgroundColor = surface
        noResultsLabel.textColor = AppTheme.secondaryText
        tableView.reloadData()
    }

    func windowDidResignKey(_ notification: Notification) {
        close()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else { return 60 }
        if case .heading = rows[row] { return 28 }
        return 68
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard rows.indices.contains(row) else { return false }
        if case .heading = rows[row] { return false }
        return true
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        switch rows[row] {
        case .heading(let title):
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = AppTheme.secondaryText
            label.translatesAutoresizingMaskIntoConstraints = false
            return label
        case .entry(let entry):
            return ClipboardHistoryEntryRowView(
                entry: entry,
                previewImage: previewImage(for: entry),
                hasUnavailableFileReference: unavailableFileEntryIDs.contains(entry.id)
            )
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        updateResults()
    }

    @objc private func changeFilter(_ sender: NSSegmentedControl) {
        isPinnedOnly = sender.selectedSegment == 1
        updateResults()
    }

    @objc private func clearUnpinnedHistory(_ sender: Any?) {
        onClearUnpinned?()
    }

    @objc private func pasteSelected(_ sender: Any?) {
        guard let entry = selectedEntry else { return }
        close()
        onPaste?(entry, targetProcessIdentifier)
    }

    @objc private func togglePin(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let entry = entries.first(where: { $0.id == id }) else {
            return
        }
        onPin?(id, !entry.isPinned)
    }

    @objc private func deleteEntry(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        onDelete?(id)
    }

    private var selectedEntry: ClipboardHistoryEntry? {
        guard rows.indices.contains(tableView.selectedRow),
              case .entry(let entry) = rows[tableView.selectedRow] else {
            return nil
        }
        return entry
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

        searchField.placeholderString = "Search clipboard history"
        searchField.font = .systemFont(ofSize: 18)
        searchField.delegate = self
        searchField.setAccessibilityLabel("Search clipboard history")
        filter.target = self
        filter.action = #selector(changeFilter(_:))
        clearButton.target = self
        clearButton.action = #selector(clearUnpinnedHistory(_:))
        clearButton.bezelStyle = .rounded

        noResultsLabel.font = .systemFont(ofSize: 13)
        noResultsLabel.textColor = AppTheme.secondaryText
        noResultsLabel.isHidden = true

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("history"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 68
        tableView.intercellSpacing = .zero
        tableView.selectionHighlightStyle = .regular
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(pasteSelected(_:))
        tableView.contextMenuProvider = { [weak self] row in
            guard let self,
                  self.rows.indices.contains(row),
                  case .entry(let entry) = self.rows[row] else {
                return nil
            }
            return self.contextMenu(for: entry)
        }

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let header = NSStackView(views: [searchField, filter, clearButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 10
        header.translatesAutoresizingMaskIntoConstraints = false
        searchField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        searchField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [header, noResultsLabel, scrollView])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)
        NSLayoutConstraint.activate([
            searchField.heightAnchor.constraint(equalToConstant: 38),
            scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 100),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -18)
        ])
        refreshAppearance()
    }

    private func updateResults() {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = entries
            .filter { !isPinnedOnly || $0.isPinned }
            .filter {
                query.isEmpty
                    || AppLauncherSearch.matches(
                        query,
                        against: searchableTextByEntryID[$0.id] ?? ""
                    )
            }
            .sorted {
                if $0.isPinned != $1.isPinned { return $0.isPinned }
                return $0.capturedAt > $1.capturedAt
            }

        rows.removeAll()
        let pinned = filtered.filter(\.isPinned)
        let recent = filtered.filter { !$0.isPinned }
        if !pinned.isEmpty {
            rows.append(.heading("Pinned"))
            rows.append(contentsOf: pinned.map(Row.entry))
        }
        if !recent.isEmpty {
            rows.append(.heading("Recent"))
            rows.append(contentsOf: recent.map(Row.entry))
        }
        tableView.reloadData()
        let hasNoResults = filtered.isEmpty
        noResultsLabel.stringValue = query.isEmpty ? "No history" : "No matching history"
        noResultsLabel.isHidden = !hasNoResults
        scrollView.isHidden = hasNoResults
        if let firstSelectable = rows.firstIndex(where: {
            if case .entry = $0 { return true }
            return false
        }) {
            tableView.selectRowIndexes(IndexSet(integer: firstSelectable), byExtendingSelection: false)
        } else {
            tableView.deselectAll(nil)
        }
    }

    private func contextMenu(for entry: ClipboardHistoryEntry) -> NSMenu {
        let menu = NSMenu()
        let pin = NSMenuItem(
            title: entry.isPinned ? "Unpin" : "Pin",
            action: #selector(togglePin(_:)),
            keyEquivalent: ""
        )
        pin.target = self
        pin.representedObject = entry.id
        menu.addItem(pin)
        let delete = NSMenuItem(title: "Delete", action: #selector(deleteEntry(_:)), keyEquivalent: "")
        delete.target = self
        delete.representedObject = entry.id
        menu.addItem(delete)
        return menu
    }

    private func centerPanel() {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let frame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let panelFrame = panel.frame
        panel.setFrameOrigin(NSPoint(
            x: frame.midX - panelFrame.width / 2,
            y: frame.midY - panelFrame.height / 2
        ))
    }

    private func installKeyEventMonitor() {
        removeKeyEventMonitor()
        keyEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isKeyWindow else { return event }
            if event.keyCode == UInt16(kVK_Escape) {
                self.close()
                return nil
            }
            if event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter) {
                self.pasteSelected(nil)
                return nil
            }
            return event
        }
    }

    private func removeKeyEventMonitor() {
        guard let keyEventMonitor else { return }
        NSEvent.removeMonitor(keyEventMonitor)
        self.keyEventMonitor = nil
    }
}

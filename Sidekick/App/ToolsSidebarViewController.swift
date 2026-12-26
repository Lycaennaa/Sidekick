import AppKit

enum ToolsSettingsPage: Int, CaseIterable {
    case clipboard
    case autoQuit
    case android
    case screenshots
    case twitch
    case discord
    case audio
    case outputVolume
    case appearance
    case permissions
    case macCleanup
    case tunables
    case links
    case selection
    case finder
    case regexBuilder
    case features
    case keybinds
    case music
    case mlModels

    /// Pages in the first sidebar group, above the divider, A–Z by title.
    static let topGroup: [ToolsSettingsPage] = [
        .appearance, .features, .keybinds, .permissions, .tunables
    ]

    static let sidebarOrder: [ToolsSettingsPage] = {
        topGroup + allCases
            .filter { !topGroup.contains($0) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }()

    var title: String {
        switch self {
        case .clipboard: "Clipboard"
        case .screenshots: "Screenshots"
        case .twitch: "Twitch"
        case .discord: "Discord"
        case .audio: "Audio"
        case .outputVolume: "Output Volume"
        case .appearance: "Appearance"
        case .permissions: "Permissions"
        case .macCleanup: "Mac Cleanup"
        case .tunables: "Tunables"
        case .autoQuit: "Auto Quit"
        case .links: "Link Routing"
        case .selection: "Selection"
        case .features: "Feature Toggles"
        case .regexBuilder: "Regex Builder"
        case .android: "Android"
        case .finder: "Finder"
        case .keybinds: "Keybinds"
        case .music: "Music"
        case .mlModels: "ML Models"
    }
}

    var symbolName: String {
        switch self {
        case .clipboard: "doc.on.clipboard"
        case .screenshots: "viewfinder"
        case .twitch: "bell.badge"
        case .discord: "puzzlepiece.extension"
        case .audio: "waveform"
        case .outputVolume: "speaker.wave.2"
        case .appearance: "paintpalette"
        case .permissions: "lock.shield"
        case .macCleanup: "trash"
        case .tunables: "slider.horizontal.3"
        case .autoQuit: "clock.arrow.circlepath"
        case .links: "link"
        case .selection: "text.cursor"
        case .features: "switch.2"
        case .regexBuilder: "textformat.abc"
        case .android: "cpu"
        case .finder: "folder"
        case .keybinds: "command"
        case .music: "music.note"
        case .mlModels: "cpu"
    }
    }
    @MainActor
    func isAvailable(in settings: AppSettings) -> Bool {
        switch self {
        case .clipboard:
            settings.clipboardFeaturesEnabled
        case .autoQuit:
            settings.automationFeaturesEnabled
        case .links:
            settings.routingFeaturesEnabled
        case .screenshots:
            settings.screenshotCaptureEnabled
        case .twitch, .audio:
            settings.notificationFeaturesEnabled
        case .discord:
            settings.discordToolsEnabled
        case .outputVolume:
            settings.temporaryVolumeControlsEnabled
        case .macCleanup:
            settings.macArtifactCleanupEnabled
        case .selection:
            settings.textSelectionEnabled
        case .android:
            settings.appLauncherEnabled
        case .regexBuilder:
            settings.regexBuilderEnabled
        case .finder:
            settings.finderIntegrationEnabled
        case .music:
            settings.automationFeaturesEnabled
        case .mlModels:
            true
        case .appearance, .permissions, .tunables, .features, .keybinds:
            true
        }
    }
}

@MainActor
final class ToolsSidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private static let columnIdentifier = NSUserInterfaceItemIdentifier("SettingsPage")
    private static let cellIdentifier = NSUserInterfaceItemIdentifier("SettingsPageCell")

    var onSelection: ((ToolsSettingsPage) -> Void)?

    private let settings: AppSettings
    private let searchField = NSSearchField()
    private let tableView = NSTableView()
    private var searchResults: [ToolsSettingSearchEntry] = []
    private var isSearching: Bool { !searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var visiblePages: [ToolsSettingsPage] {
        ToolsSettingsPage.sidebarOrder.filter { $0.isAvailable(in: settings) }
    }

    /// Rows as rendered: pages plus a divider row under the first group.
    private var visibleRows: [SidebarRow] {
        if isSearching {
            return searchResults.map { .result($0) }
        }
        var rows: [SidebarRow] = []
        for page in visiblePages {
            rows.append(.page(page))
            if page == ToolsSettingsPage.topGroup.last {
                rows.append(.divider)
            }
        }
        return rows
    }

    private enum SidebarRow {
        case page(ToolsSettingsPage)
        case result(ToolsSettingSearchEntry)
        case divider
    }
    init(settings: AppSettings) {
        self.settings = settings
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func loadView() {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholderString = "Search settings…"
        searchField.target = self
        searchField.action = #selector(searchFieldDidChange)
        searchField.setAccessibilityLabel("Search settings")
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.sendsSearchStringImmediately = true
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        tableView.style = .sourceList
        tableView.headerView = nil
        tableView.rowHeight = 36
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.backgroundColor = .clear
        tableView.allowsMultipleSelection = false
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self
        tableView.frame = NSRect(
            x: 0,
            y: 0,
            width: 220,
            height: CGFloat(visibleRows.count) * (tableView.rowHeight + tableView.intercellSpacing.height)
        )
        tableView.autoresizingMask = [.width]
        tableView.addTableColumn(NSTableColumn(identifier: Self.columnIdentifier))
        scrollView.documentView = tableView
        container.addSubview(searchField)
        container.addSubview(scrollView)
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            searchField.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            searchField.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        view = container
        if let row = visibleRows.firstIndex(where: {
            if case .page(let page) = $0 { return page == initialPage } else { return false }
        }) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
    }

    @objc private func searchFieldDidChange() {
        searchResults = ToolsSettingSearchEntry.matches(
            searchField.stringValue,
            in: ToolsSettingSearchEntry.all.filter { $0.page.isAvailable(in: settings) }
        )
        tableView.reloadData()
        tableView.selectRowIndexes(IndexSet(), byExtendingSelection: false)
    }


    private var initialPage: ToolsSettingsPage {
        ToolsSettingsPage.clipboard.isAvailable(in: settings) ? .clipboard : .features
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        applyAppearance()
    }

    func applyAppearance() {
        guard isViewLoaded else { return }
        let activeAppearance = AppTheme.resolvedAppearance
        let usesCustomBackground = activeAppearance == .dark || activeAppearance == .amoledBlack
        let surfaceColor = usesCustomBackground ? AppTheme.sidebarSurface : NSColor.clear
        view.wantsLayer = usesCustomBackground
        view.layer?.backgroundColor = usesCustomBackground ? surfaceColor.cgColor : nil
        tableView.backgroundColor = surfaceColor
        if let scrollView = view.subviews.first(where: { $0 is NSScrollView }) as? NSScrollView {
            scrollView.drawsBackground = usesCustomBackground
            scrollView.backgroundColor = surfaceColor
        }
    }

    func refreshAvailability(selectedPage: ToolsSettingsPage) {
        guard isViewLoaded else { return }
        searchResults = ToolsSettingSearchEntry.matches(
            searchField.stringValue,
            in: ToolsSettingSearchEntry.all.filter { $0.page.isAvailable(in: settings) }
        )
        tableView.reloadData()
        var frame = tableView.frame
        frame.size.height = CGFloat(visibleRows.count) * (tableView.rowHeight + tableView.intercellSpacing.height)
        tableView.frame = frame
        if !isSearching {
            select(selectedPage.isAvailable(in: settings) ? selectedPage : .features)
        }
    }

    func select(_ page: ToolsSettingsPage) {
        guard isViewLoaded else { return }
        if isSearching {
            if let row = searchResults.firstIndex(where: { $0.page == page }) {
                tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
            return
        }
        guard let row = visibleRows.firstIndex(where: {
            if case .page(let candidate) = $0 { return candidate == page } else { return false }
        }) else {
            return
        }
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        visibleRows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard visibleRows.indices.contains(row) else { return nil }
        switch visibleRows[row] {
        case .divider:
            return makeDivider()
        case .page(let page):
            let cell = tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? NSTableCellView
                ?? makeCell()
            cell.textField?.stringValue = page.title
            cell.imageView?.image = NSImage(
                systemSymbolName: page.symbolName,
                accessibilityDescription: page.title
            )
            return cell
        case .result(let entry):
            return makeSearchResultCell(for: entry)
        }
    }

    private func makeSearchResultCell(for entry: ToolsSettingSearchEntry) -> NSView {
        let titleField = NSTextField(labelWithString: entry.title)
        titleField.font = .systemFont(ofSize: 13, weight: .medium)
        titleField.lineBreakMode = .byTruncatingTail
        titleField.translatesAutoresizingMaskIntoConstraints = false
        let pageField = NSTextField(labelWithString: entry.page.title)
        pageField.font = .systemFont(ofSize: 11)
        pageField.textColor = .secondaryLabelColor
        pageField.translatesAutoresizingMaskIntoConstraints = false
        let cell = NSTableCellView()
        cell.addSubview(titleField)
        cell.addSubview(pageField)
        NSLayoutConstraint.activate([
            titleField.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            titleField.topAnchor.constraint(equalTo: cell.topAnchor, constant: 2),
            titleField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            pageField.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            pageField.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 0),
            pageField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6)
        ])
        return cell
    }


    private func makeDivider() -> NSView {
        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        return divider
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard visibleRows.indices.contains(tableView.selectedRow) else { return }
        switch visibleRows[tableView.selectedRow] {
        case .page(let page):
            onSelection?(page)
        case .result(let entry):
            onSelection?(entry.page)
        case .divider:
            break
        }
    }

    private func makeCell() -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = Self.cellIdentifier

        let iconView = NSImageView()
        iconView.contentTintColor = .secondaryLabelColor
        iconView.translatesAutoresizingMaskIntoConstraints = false

        let titleField = NSTextField(labelWithString: "")
        titleField.font = .systemFont(ofSize: 13, weight: .medium)
        titleField.translatesAutoresizingMaskIntoConstraints = false

        cell.addSubview(iconView)
        cell.addSubview(titleField)
        cell.imageView = iconView
        cell.textField = titleField

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            iconView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),
            titleField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 7),
            titleField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            titleField.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }
}

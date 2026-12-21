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
    case regexBuilder
    case features

    static let sidebarOrder = allCases.sorted {
        $0.title.localizedStandardCompare($1.title) == .orderedAscending
    }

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
        case .features: "Features"
        case .regexBuilder: "Regex Builder"
        case .android: "Android"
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
        case .android, .appearance, .permissions, .tunables, .features, .regexBuilder:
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
    private let tableView = NSTableView()
    private var visiblePages: [ToolsSettingsPage] {
        ToolsSettingsPage.sidebarOrder.filter { $0.isAvailable(in: settings) }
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
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true

        tableView.style = .sourceList
        tableView.headerView = nil
        tableView.rowHeight = 36
        tableView.intercellSpacing = NSSize(width: 0, height: 4)
        tableView.backgroundColor = .clear
        tableView.allowsEmptySelection = false
        tableView.allowsMultipleSelection = false
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self
        tableView.frame = NSRect(
            x: 0,
            y: 0,
            width: 220,
            height: CGFloat(visiblePages.count) * 40
        )
        tableView.autoresizingMask = [.width]
        tableView.addTableColumn(NSTableColumn(identifier: Self.columnIdentifier))
        scrollView.documentView = tableView
        view = scrollView
        if let initialRow = visiblePages.firstIndex(of: initialPage) {
            tableView.selectRowIndexes(IndexSet(integer: initialRow), byExtendingSelection: false)
        }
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
        if let scrollView = view as? NSScrollView {
            scrollView.drawsBackground = usesCustomBackground
            scrollView.backgroundColor = surfaceColor
        }
    }

    func refreshAvailability(selectedPage: ToolsSettingsPage) {
        guard isViewLoaded else { return }
        tableView.reloadData()
        var frame = tableView.frame
        frame.size.height = CGFloat(visiblePages.count) * 40
        tableView.frame = frame
        select(selectedPage.isAvailable(in: settings) ? selectedPage : .features)
    }

    func select(_ page: ToolsSettingsPage) {
        guard isViewLoaded,
              let row = visiblePages.firstIndex(of: page) else {
            return
        }
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        visiblePages.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard visiblePages.indices.contains(row) else { return nil }
        let page = visiblePages[row]
        let cell = tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? NSTableCellView
            ?? makeCell()
        cell.textField?.stringValue = page.title
        cell.imageView?.image = NSImage(
            systemSymbolName: page.symbolName,
            accessibilityDescription: page.title
        )
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard visiblePages.indices.contains(tableView.selectedRow) else { return }
        onSelection?(visiblePages[tableView.selectedRow])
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
            iconView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            iconView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),
            titleField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 9),
            titleField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            titleField.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }
}

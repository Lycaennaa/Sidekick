import AppKit

@MainActor
final class ToolsSettingsPageHost: NSView {
    typealias PageFactory = (ToolsSettingsPage) -> NSView?

    private let makePageView: PageFactory
    private var pages: [Int: NSView] = [:]
    private var selectedPageView: NSView?
    private var selectedPageConstraints: [NSLayoutConstraint] = []
    private(set) var selectedPage: ToolsSettingsPage

    init(
        selectedPage: ToolsSettingsPage,
        makePageView: @escaping PageFactory
    ) {
        self.selectedPage = selectedPage
        self.makePageView = makePageView
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        select(selectedPage)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func select(_ page: ToolsSettingsPage) {
        let pageView: NSView
        if let cached = pages[page.rawValue] {
            pageView = cached
        } else {
            guard let created = makePageView(page) else { return }
            pageView = created
            pages[page.rawValue] = created
        }

        selectedPage = page
        guard selectedPageView !== pageView else { return }
        detachSelectedPageView()

        pageView.identifier = NSUserInterfaceItemIdentifier(page.title)
        pageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pageView)
        let constraints = [
            pageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            pageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            pageView.topAnchor.constraint(equalTo: topAnchor),
            pageView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ]
        NSLayoutConstraint.activate(constraints)
        selectedPageConstraints = constraints
        selectedPageView = pageView
    }

    private func detachSelectedPageView() {
        NSLayoutConstraint.deactivate(selectedPageConstraints)
        selectedPageConstraints.removeAll()
        selectedPageView?.removeFromSuperview()
        selectedPageView = nil
    }

    func rebuild(_ page: ToolsSettingsPage) {
        let wasSelected = selectedPage == page
        if let existing = pages.removeValue(forKey: page.rawValue) {
            if selectedPageView === existing {
                detachSelectedPageView()
            } else {
                existing.removeFromSuperview()
            }
        }
        if wasSelected {
            select(page)
        }
    }

    func evictPages() {
        detachSelectedPageView()
        pages.removeAll()
    }
}

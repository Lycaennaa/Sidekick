import AppKit

@MainActor
final class MusicSettingsView: NSView {
    private let musicAutoLaunchView: MusicAutoLaunchSettingsView

    init(settings: AppSettings) {
        musicAutoLaunchView = MusicAutoLaunchSettingsView(settings: settings)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        buildView()
        musicAutoLaunchView.refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func refresh() {
        musicAutoLaunchView.refresh()
    }

    private func buildView() {
        let title = NSTextField(labelWithString: "Music")
        title.font = .systemFont(ofSize: 26, weight: .bold)

        let detail = NSTextField(
            wrappingLabelWithString: "Stop Music and iTunes from opening automatically when you press media keys."
        )
        detail.textColor = .secondaryLabelColor

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(title)
        stack.addArrangedSubview(detail)
        stack.setCustomSpacing(20, after: detail)
        stack.addArrangedSubview(musicAutoLaunchView)

        configureSettingsPageStack(stack)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
}

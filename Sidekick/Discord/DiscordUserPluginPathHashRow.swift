import AppKit

@MainActor
enum DiscordUserPluginPathHashRow {
    static func path(
        _ path: String,
        target: AnyObject,
        openAction: Selector,
        copyAction: Selector
    ) -> NSStackView {
        row(views: [pathLabel(path)] + pathButtons(
            path,
            target: target,
            openAction: openAction,
            copyAction: copyAction
        ))
    }

    static func watchedFolder(
        _ folder: URL,
        available: Bool,
        index: Int,
        target: AnyObject,
        openAction: Selector,
        stopWatchingAction: Selector,
        copyAction: Selector
    ) -> NSStackView {
        let name = NSTextField(labelWithString: available ? folder.lastPathComponent : "\(folder.lastPathComponent) (unavailable)")
        name.font = .systemFont(ofSize: 12, weight: .medium)
        let details = detailColumn([name, pathLabel(folder.path)])
        let stopButton = actionButton("Stop Watching", path: folder.path, target: target, action: stopWatchingAction)
        stopButton.tag = index
        return row(views: [details] + pathButtons(
            folder.path,
            target: target,
            openAction: openAction,
            copyAction: copyAction
        ) + [stopButton])
    }

    static func candidate(
        _ candidate: EquicordUserPluginCandidate,
        managedHash: String?,
        index: Int,
        target: AnyObject,
        openAction: Selector,
        importAction: Selector,
        copyAction: Selector
    ) -> NSStackView {
        let name = NSTextField(labelWithString: candidate.name)
        name.font = .systemFont(ofSize: 12, weight: .medium)
        var detailViews: [NSView] = [name, pathLabel(candidate.sourceURL.path)]
        if let managedHash {
            let comparison = NSTextField(wrappingLabelWithString: managedHash == candidate.sha256
                ? "Source matches the managed copy."
                : "Source differs from the managed copy; remove it before importing this version.")
            comparison.textColor = AppTheme.secondaryText
            detailViews.append(comparison)
        }
        let details = detailColumn(detailViews)
        let importButton = actionButton(
            managedHash == nil ? "Import…" : "Managed",
            path: candidate.sourceURL.path,
            target: target,
            action: importAction
        )
        importButton.tag = index
        importButton.isEnabled = managedHash == nil
        return row(views: [details] + pathButtons(
            candidate.sourceURL.path,
            target: target,
            openAction: openAction,
            copyAction: copyAction
        ) + [importButton])
    }

    static func managedPlugin(
        _ plugin: EquicordUserPlugin,
        path pluginPath: String?,
        index: Int,
        target: AnyObject,
        openAction: Selector,
        toggleAction: Selector,
        removeAction: Selector,
        copyAction: Selector
    ) -> NSStackView {
        let name = NSTextField(labelWithString: plugin.name)
        name.font = .systemFont(ofSize: 12, weight: .medium)
        let state = NSTextField(labelWithString: plugin.isEnabled ? "Included in Dev" : "Disabled")
        state.textColor = AppTheme.secondaryText
        let folder = pluginPath.map(pathLabel) ?? NSTextField(labelWithString: "Folder unavailable")
        folder.textColor = AppTheme.secondaryText
        let details = detailColumn([name, state, folder])
        let toggleButton = actionButton(
            plugin.isEnabled ? "Disable" : "Enable",
            path: pluginPath ?? "",
            target: target,
            action: toggleAction
        )
        toggleButton.tag = index
        let removeButton = actionButton("Remove…", path: pluginPath ?? "", target: target, action: removeAction)
        removeButton.tag = index
        let pathButtons = pluginPath.map {
            self.pathButtons($0, target: target, openAction: openAction, copyAction: copyAction)
        } ?? []
        return row(views: [details] + pathButtons + [toggleButton, removeButton])
    }

    static func applyAppearance(to view: NSView, scrollView: NSScrollView) {
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.wantsLayer = true
            view.layer?.backgroundColor = AppTheme.surface.cgColor
            view.window?.backgroundColor = AppTheme.surface

            scrollView.backgroundColor = AppTheme.sidebarSurface
            scrollView.contentView.drawsBackground = true
            scrollView.contentView.backgroundColor = AppTheme.sidebarSurface
            scrollView.wantsLayer = true
            scrollView.layer?.cornerRadius = 8
            scrollView.layer?.borderWidth = 1
            scrollView.layer?.borderColor = AppTheme.border.cgColor
        }
    }

    private static func detailColumn(_ views: [NSView]) -> NSStackView {
        let details = NSStackView(views: views)
        details.orientation = .vertical
        details.alignment = .leading
        details.spacing = 3
        return details
    }

    private static func pathLabel(_ path: String) -> NSTextField {
        let label = NSTextField(labelWithString: path)
        label.font = .systemFont(ofSize: 11)
        label.textColor = AppTheme.secondaryText
        label.toolTip = path
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    private static func pathButtons(
        _ path: String,
        target: AnyObject,
        openAction: Selector,
        copyAction: Selector
    ) -> [NSButton] {
        [
            actionButton("Open Path", path: path, target: target, action: openAction),
            actionButton("Copy Path", path: path, target: target, action: copyAction)
        ]
    }

    private static func actionButton(
        _ title: String,
        path: String,
        target: AnyObject,
        action: Selector
    ) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.identifier = NSUserInterfaceItemIdentifier(path)
        button.controlSize = .small
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    private static func row(views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 8
        views.first?.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        row.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return row
    }
}
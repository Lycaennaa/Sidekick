import AppKit

@MainActor
enum DiscordInstallerDialogs {
    static func confirmInstall(
        target: DiscordInstallTarget,
        userPluginNames: [String],
        installedChannel: EquicordBuildChannel?
    ) -> Bool {
        let pluginWarning = releaseUserPluginWarning(
            userPluginNames: userPluginNames,
            installedChannel: installedChannel
        )

        let actionTitle = actionButtonTitle(for: .release, installedChannel: installedChannel)
        let changeNote = buildChangeNote(selectedChannel: .release, installedChannel: installedChannel)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = confirmationMessage(
            target: target,
            selectedChannel: .release,
            installedChannel: installedChannel
        )
        let customWarning = target.channel == DiscordInstallTarget.Channel.custom
            ? "This selected custom app is not an official Discord channel and may be incompatible.\n"
            : ""
        alert.informativeText = """
            \(changeNote)\(pluginWarning)\(customWarning)This downloads and runs Equicord with the selected app’s permissions.
            It replaces app.asar after saving a backup.
            It may invalidate Discord’s signature, be overwritten by updates, violate its terms, or affect your account.
            Discord must be fully quit. Equicord is not affiliated with Discord or Sidekick.
            Use normal Quit to cancel; Force Quit may require manual archive recovery.
            Equicord is GPL-3.0-or-later. Review https://github.com/Equicord/Equicord/blob/main/LICENSE before installing.
            Sidekick checks Equicord build provenance when it is published.
            Releases without an attestation continue with GitHub’s SHA-256 digest check.
            """
        alert.addButton(withTitle: actionTitle)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func actionButtonTitle(
        for channel: EquicordBuildChannel,
        installedChannel: EquicordBuildChannel?
    ) -> String {
        let verb = installedChannel == channel ? "Update" : "Install"
        return "\(verb) Equicord \(channelName(channel))"
    }

    private static func confirmationMessage(
        target: DiscordInstallTarget,
        selectedChannel: EquicordBuildChannel,
        installedChannel: EquicordBuildChannel?
    ) -> String {
        let verb = installedChannel == selectedChannel ? "Update" : "Install"
        let location = target.channel == DiscordInstallTarget.Channel.custom ? "in this app" : "in Discord"
        return "\(verb) Equicord \(channelName(selectedChannel)) \(location)?"
    }

    private static func buildChangeNote(
        selectedChannel: EquicordBuildChannel,
        installedChannel: EquicordBuildChannel?
    ) -> String {
        guard let installedChannel else { return "" }
        let installedName = channelName(installedChannel)
        let selectedName = channelName(selectedChannel)
        if installedChannel == selectedChannel {
            return "This updates the installed Equicord \(installedName) build.\n"
        }
        return "This installs Equicord \(selectedName) over the installed Equicord \(installedName) build.\n"
    }

    private static func channelName(_ channel: EquicordBuildChannel) -> String {
        switch channel {
        case .release: "Release"
        case .development: "Dev"
        }
    }

    static func releaseUserPluginWarning(
        userPluginNames: [String],
        installedChannel: EquicordBuildChannel?
    ) -> String {
        guard !userPluginNames.isEmpty else { return "" }
        let installedChannelNote = installedChannel.map {
            "Current recorded install: Equicord \($0 == .development ? "Dev" : "Release")."
        } ?? ""
        return """
            Userplugins in the retained source: \(userPluginNames.joined(separator: ", ")).
            These plugins are included in Dev builds only. They will not be included in or work with Release.
            \(installedChannelNote)
            """
    }


    static func confirmSourceBuild(
        target: DiscordInstallTarget,
        installedChannel: EquicordBuildChannel?
    ) -> Bool {
        let actionTitle = actionButtonTitle(for: .development, installedChannel: installedChannel)
        let changeNote = buildChangeNote(selectedChannel: .development, installedChannel: installedChannel)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = confirmationMessage(
            target: target,
            selectedChannel: .development,
            installedChannel: installedChannel
        )
        let customWarning = target.channel == DiscordInstallTarget.Channel.custom
            ? "This selected custom app is not an official Discord channel and may be incompatible.\n"
            : ""
        alert.informativeText = """
            \(customWarning)\(changeNote)Sidekick shallow-clones Equicord main and installs locked pnpm dependencies.
            Dependency installs reuse cached packages where possible.
            `pnpm build --dev` includes dev-target plugins that run inside Discord.
            If Corepack is available, Sidekick runs the pnpm version pinned by the checkout.
            Corepack caches it when needed and leaves the system-wide default unchanged.
            Without Corepack, Sidekick checks the installed pnpm and provides setup guidance.
            Sidekick leaves Equicord’s UserpluginInstaller default unchanged.
            Manage local plugin folders here; only enabled folders are included in Dev builds.
            When enabled, UserpluginInstaller installs unmoderated plugins that run with Discord’s permissions.
            Only install them from developers you trust.
            Source, dependencies, and the built archive remain in Application Support for future edits.
            Build scripts run unsandboxed with your permissions; review the source and lockfile first.
            Use normal Quit to cancel; Force Quit may leave Git or pnpm processes running.
            Equicord is GPL-3.0-or-later. Client mods may violate Discord’s terms or affect your account.
            """
        alert.addButton(withTitle: actionTitle)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
    static func confirmSourcePull() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Pull the latest Equicord source?"
        alert.informativeText = """
            Sidekick verifies that origin points to the official Equicord repository, then runs git pull --ff-only
            origin main.
            Git stops if your local branch has diverged or an upstream change conflicts with local edits.
            This updates source only. Choose Dev and install when you are ready to build it.
            """
        alert.addButton(withTitle: "Pull Latest Source")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func installedStatus(_ record: EquicordInstallationRecord) -> String {
        let channel = record.channel == .release ? "Release" : "Dev"
        let installed = DateFormatter.localizedString(
            from: record.installedAt,
            dateStyle: .medium,
            timeStyle: .short
        )
        var details = ["Equicord \(channel) \(record.version) is installed.", "Installed \(installed)."]
        if let published = record.releasePublishedAt {
            let date = DateFormatter.localizedString(from: published, dateStyle: .medium, timeStyle: .short)
            details.append("Release published \(date).")
        }
        if let commit = record.sourceCommit {
            details.append("Source commit \(commit.prefix(12)).")
        }
        if let commitDate = record.sourceCommitDate {
            let date = DateFormatter.localizedString(from: commitDate, dateStyle: .medium, timeStyle: .short)
            details.append("Source commit date \(date).")
        }
        if let digest = record.verifiedSHA256 {
            details.append("SHA-256 verified: \(digest.prefix(16))…")
        }
        if let attestationStatus = record.attestationStatus {
            switch attestationStatus {
            case .verified:
                details.append("GitHub provenance attestation verified.")
            case .notPublished:
                details.append("No artifact attestation is published; SHA-256 only.")
            }
        }
        details.append("Relaunch Discord to load it.")
        return details.joined(separator: "\n")
    }
}
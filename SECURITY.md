# Security

## Security-sensitive behavior

Sidekick’s main app runs without App Sandbox and has the signed-in user’s ordinary access to local files. The Finder Sync extension remains sandboxed with a temporary absolute-path read-only exception to resolve Finder targets. The local request displays the target path, and the app creates no file until the user confirms. Screenshot capture is user initiated. Twitch tokens are stored in Keychain and sent to Twitch when the optional notification feature is used. Source builds fetch a public ClearURLs data file from GitLab; the installed app uses the bundled file and does not request rule updates.

The Finder Sync extension only offers its command inside configured monitored roots and forwards the target to Sidekick. The app creates the requested name only after user confirmation, using coordinated exclusive creation so existing items are never replaced; cancel creates no file.

[Equicord](https://github.com/Equicord/Equicord) is third-party code downloaded only after the user requests installation. It runs inside Discord with Discord's access to the signed-in user's data. Equicord is not affiliated with Discord or Sidekick.

The optional source build runs Git and pnpm dependency/build scripts with the user's permissions and without a sandbox. It downloads the shallow Equicord checkout and dependencies after confirmation, keeps them in Application Support, and does not overwrite them on rebuild. “Pull Latest Source” checks the official Equicord origin and uses git pull --ff-only origin main; divergent history or conflicting edits stop the update. Command output is captured in a 512 KiB rolling log in Application Support; inspect it before sharing because upstream tools may print local paths or other environment details. Review the source and lockfile before building; upstream scripts may access local files or make network requests.

Sidekick can watch user-selected folders with macOS FSEvents while the manager is open and recursively detect plugin folders up to 12 levels deep and 20,000 entries across a scan. Selected paths are remembered and rescanned when the manager reopens. Discovery skips symlink directories, only lists candidates, and never auto-imports new plugins; importing still requires confirmation.

Sidekick computes SHA-256 fingerprints from relative paths and file bytes. Discovery hashing is limited to 2,000 files/50 MiB per plugin and 256 MiB per refresh. Dev build validation hashes all enabled plugins on a background worker with a shared 20,000-entry/256 MiB budget. After a 500 ms quiet period, Sidekick syncs a changed source only to an existing managed plugin with the same name. It stages and re-hashes the source, then moves the managed copy to a temporary backup and verifies its hash before replacing it. Verification or replacement failures restore the old copy when possible; if cleanup of that copy fails after a successful swap, Sidekick keeps the new version and reports the backup path. This intentionally overwrites edits made directly in the managed copy. Conflicting same-name watched sources are skipped. Enabled plugin changes trigger an automatic Dev rebuild/reinstall only when the selected app is already recorded as Dev; Discord must be quit, and Release installs remain unchanged. The manager displays the Equicord checkout and plugin paths and can copy them to the clipboard. Disabled folders stay outside the checkout. The fingerprint identifies content but does not validate source or establish trust. Removing a plugin permanently deletes its managed source folder on a tracked background worker. If a filesystem error stops removal, retry Remove to finish. Userplugin code is unmoderated and runs inside Discord with access to the signed-in user's data; only add code from developers you trust. Sidekick leaves Equicord's UserpluginInstaller default unchanged.

Plugin imports and watched syncs both reject trees deeper than 12 directory levels or over 20,000 entries, 2,000 files, or 50 MiB per plugin before committing a copy.

The app picker accepts custom `.app` bundles with `Contents/Resources/app.asar`, not only official Discord channels. Equicord executes inside the selected app with that process's permissions. Select custom targets only when you trust their origin and compatibility.

Replacing `app.asar` may invalidate Discord's code signature or prevent launch, and Discord updates may overwrite the patch. Sidekick refuses to restore its backup if the current archive changed, avoiding loss of a later Discord update.

Equicord resolves Discord's original package through `Contents/Resources/_app.asar/package.json`. New installs use that required filename. Older Sidekick installs are repaired by copying the saved archive to `_app.asar` while retaining the legacy backup; restoring Discord removes both copies after the original is in place.

The release installer checks archive structure, limits downloads to GitHub-hosted release assets, and verifies the downloaded file against GitHub's SHA-256 asset digest before patching Discord. When Equicord publishes a SLSA provenance attestation for the artifact, Sidekick verifies it with GitHub CLI against the Equicord release workflow and main branch; a missing verifier or invalid attestation blocks installation. If no attestation is published, Sidekick continues with the SHA-256 check and records that provenance was unavailable.

## Safe use

The installer verifies the GitHub-provided release digest before installing Equicord and verifies signed build provenance when the release publishes it. Keep sensitive material out of the clipboard while clipboard previews are enabled. Grant screen-capture permission only if you use screenshot tools. Enable Twitch notifications only if desired, and remove/revoke the OAuth token when no longer needed.

## Limitations

Release artifacts are ad-hoc signed, not Developer ID signed or notarized. Sidekick has no automatic updater; users must check this repository for updates. ClearURLs data is fetched from a mutable upstream `master` branch at build time.

Force Quit or a crash during an Equicord operation bypasses Sidekick's graceful cancellation. Git or pnpm may continue after Sidekick exits, and an interrupted app archive install may require manual recovery. Use normal Quit to cancel and wait for the operation to finish.

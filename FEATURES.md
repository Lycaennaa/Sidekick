# Features

Sidekick runs in the macOS menu bar and requires macOS 15 or later.

## Finder

- Create an empty file by right-clicking a folder or Finder background. Sidekick prompts for a filename and creates it in the target folder; cancel creates nothing.

## Clipboard

- Show copied text, source app, and character, word, and token counts in clipboard toasts.
- Preview copied images and files; open copied images with the selected application.
- Convert a clipboard image to the selected WebP or AVIF format.
- Automatically convert new clipboard images to the selected format when enabled.
- Automatically clear converted clipboard images and remove their temporary files after a configurable delay, only while the conversion remains current.
- Remove Markdown formatting or known tracking parameters from the clipboard.
- Keep YouTube playlist parameters while cleaning URLs.
- Pause clipboard toasts, change their display duration, and exclude apps from toast presentation. The status menu keeps Twitch Live, Mute, Pause, and Clean Markdown Clipboard Now; other toggles live in Tools settings.

## Screenshots

- Capture a display, save it as WebP or AVIF, and copy it as PNG or the selected format.
- Customize saved screenshot names with `{date}`, `{time}`, `{year}`, `{month}`, `{day}`, `{hour}`, `{minute}`, `{second}`, `{windowTitle}`, and `{random}` tags.
- Capture an individual window directly to the clipboard, or select a region; use aspect-ratio guides and inspect pixel colors and selection dimensions. Full-display captures omit windows above the normal layer that cover the selected display; color-table and normal-layer effects are unaffected.

## Audio and volume

- Show microphone activity, device name, and available app/input-gain details without recording audio.
- Mute supported output devices temporarily or on a schedule, then restore volume early or cancel the schedule.

## Twitch

- Optionally receive notifications when followed channels go live. Sidekick does not open or play streams.
- Enter a Twitch OAuth token with the `user:read:follows` scope, or set a public client ID in Tools for built-in sign-in.
- Manage notifications and send a test notification from the Tools window.

## Tunables

- In Tools > Tunables, choose a preset or type clipboard and screenshot image quality (0–100%), utility and Twitch toast durations (positive seconds), and Twitch poll frequency (30 seconds minimum, 150-second default).

## Regex Builder

- In Tools > Regex Builder, build a regular expression without learning regex syntax: pick a preset family (email addresses, phone numbers, ZIP codes, dates, hex colors, file paths, UUIDs, and more, each with variations), paste one example and click **Match this** to build a pattern shaped like it, or add pieces one at a time. The pattern field is editable; matches are highlighted live in test text you paste in, and the finished pattern copies to the clipboard.
## Discord Client Mod Injection

- The Tools dropdown lists installed Discord, PTB, Canary, and Development apps. Choose **Release** for the prebuilt Equicord bundle or **Dev** to build from retained source, then use the single Install/Update action. “Choose Other” accepts any macOS app bundle containing Contents/Resources/app.asar. Releases are SHA-256 verified against GitHub metadata; published SLSA provenance is verified with GitHub CLI, while releases without attestations continue with SHA-256 checks. Sidekick records channel, version, date, and the release publication date or dev commit and date.
- Dev builds retain source and dependencies for editing and rebuilding, check Git/Node/pnpm versions, and leave Equicord's UserpluginInstaller default unchanged. **Manage Userplugins** shows the Equicord checkout and plugin paths, with Copy Path actions. You can import a plugin directly or watch selected folders; FSEvents scans recursively while the manager is open (up to 12 levels deep and 20,000 entries across a scan), with selected paths remembered for rescans. SHA-256 fingerprints cover relative paths and file bytes. After a 500 ms quiet period, a changed watched folder with the same name as an existing managed plugin is staged and re-hashed before replacing Sidekick's copy; the old copy is verified before and after moving to a backup, and restored if verification or replacement fails. If cleanup of the previous copy fails after a successful swap, Sidekick keeps the new version and reports the backup path. This overwrites edits made directly in Sidekick's managed folder. Conflicting same-name sources are skipped. Enabled plugin changes automatically rebuild and reinstall only when the selected app is already recorded as Equicord Dev; Discord must be quit, and Release installs are never changed. New plugins still require confirmed import. Discovery hashing is limited to 2,000 files/50 MiB per plugin and 256 MiB per refresh; Dev build validation uses one shared 20,000-entry/256 MiB budget off the UI thread. Fingerprints do not establish trust. Disabled source stays outside the checkout. **Pull Latest Source** verifies the official origin and performs a fast-forward-only update. Plugin removal runs in a tracked background task; retry Remove if a filesystem error leaves files behind. Build failures include captured command output and an **Open Source Log** action. Both modes can restore the selected app's original archive; client mods may violate Discord's terms, invalidate the app signature, or affect an account.
- Imports and watched syncs reject plugin trees deeper than 12 directory levels or over 20,000 entries, 2,000 files, or 50 MiB per plugin before committing a copy.

## macOS metadata cleanup

- Enroll folders on local internal or physical external disks, or any FUSE mount including network-backed FUSE, for recursive cleanup of `.DS_Store`, verified AppleDouble `._*` sidecars, and exact `.AppleDouble` / `__MACOSX` directories; mounted disk images and other non-FUSE virtual or network volumes are excluded.
- Scans and monitors enrolled roots while Sidekick is open, skips symlinks, recognized package folders, and nested volumes, and waits for 30 seconds without observed size or modification-time changes before acting. Confirmed manual removals are skipped unless monitoring has observed the full quiet period.
- Folder roots remain bound to their original volume; a different volume mounted at the same path stays inactive until explicitly enrolled.
- Cleanup runs locally; ZIP files are not rewritten. Trash and permanent removal stay anchored to opened directories so symlink swaps cannot redirect actions outside the selected root. Preview and removal modes are configurable, with permanent deletion as the automatic default; Trash failures are reported without permanent fallback.
- Sends completion notifications and stores up to 50 run summaries in local history.

[ClearURLs rules](https://gitlab.com/ClearURLs/rules) are fetched at build time and bundled with the app. The installed app does not fetch rule updates. See [PRIVACY.md](PRIVACY.md) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

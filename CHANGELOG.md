# Changelog

User-visible changes are listed here.

## Unreleased

### Added
- Put every global shortcut in Tools > Keybinds (app launcher, clipboard history, screenshot save & copy, convert clipboard images, Clean Markdown) and let users search individual settings from the sidebar; each search result jumps to its page.

- Move the Music and iTunes auto-launch blocking controls out of Auto Quit into their own Tools > Music page; Auto Quit now only quits apps.
- Collapse the Clipboard "Don't Show Toast For" app list by default behind a disclosure header, and clarify it hides the toast when the app that caused the copy is listed.
- Keep tests off the user's screen: the test host no longer starts Sidekick's features (pasteboard polling, selection popups, hotkeys, toasts), and panels presented by tests are ordered but unpainted instead of flashing over the desktop.
- Fix the Clipboard settings page overlapping its own sections: the pause and exclusion sub-views now size to their stack slots instead of collapsing onto the page origin.
- Add a master switch for every feature in Tools > Features: Regex Builder now has one, the Android SDK page follows the App Launcher switch, turning Finder integration off now also stops the Open Trash/Gatekeeper alert monitor and Close & Trash dispatch (previously only the cut shortcut stopped), and Clipboard history now follows the Clipboard master switch (previously it kept capturing when the master was off).
- Add a Regex Builder page to Tools: pick a preset family (email addresses, phone numbers, ZIP codes, dates, hex colors, file paths, UUIDs, and more, each with variations), paste one example and click **Match this** to build a pattern shaped like it, or add pieces one at a time; the pattern field is editable, matches preview highlighted in your own text, and the pattern copies to the clipboard. No regex knowledge needed.
- Separate Equicord Release/Dev selection from install/update, record installed build details and dates, verify GitHub SHA-256 release digests and published SLSA provenance, capture bounded build logs, check toolchain versions, and add a fast-forward-only source update action.
- Manage local Dev userplugins in Sidekick: import directly or watch folders for recursive plugin detection, inspect/copy paths and SHA-256 fingerprints, compare watched sources with managed copies, enable or disable plugins for builds, and remove them. After a 500 ms quiet period, changed same-name sources update an existing managed copy; enabled changes automatically rebuild/reinstall only an already installed Dev build on the selected app. Conflicting sources are skipped, managed edits are overwritten, and new plugins still require confirmation. Discovery and hashing are bounded. Disabled source stays outside the retained checkout; Equicord's UserpluginInstaller default is left unchanged.
- Select WebP or AVIF for clipboard conversions and screenshot output when the OS provides an AVIF encoder.
- Add screenshot filename-template tags for individual date/time components, window titles, and the clipboard image-conversion random string.
- Save screenshot filename templates as they are edited.
- Add typed numeric Tunables for clipboard and screenshot image quality, utility and Twitch toast durations, and Twitch poll frequency (30-second minimum).
- Clipboard image toasts distinguish advertised types from encoded image formats.
- Window-aware screenshot selection, aspect-ratio guides, and pixel inspection.
- Exclude elevated, display-covering windows from full-display screenshots to avoid screen-wide overlays.
- Capture an individual window directly to the clipboard.
- Exclude fully occluded windows and system UI from window capture, and require Screen Recording access.
- Capture complete window contents, including occluded portions, without surrounding display pixels.
- GitHub Actions CI and a maintainer-dispatched release workflow for ZIP and DMG assets.
- Build-time ClearURLs rules fetching with bundled, offline runtime processing.
- Add a Finder context-menu command that opens Sidekick to create a zero-byte file after the user enters a name, without replacing existing items.
- Copying folders no longer triggers automatic conversion; pending captures retry after output-format changes, and unreadable images report an error.

- Added recursive macOS metadata cleanup for enrolled folders on local internal or external physical disks and FUSE mounts, including network-backed FUSE; mounted disk images and other non-FUSE virtual or network volumes are rejected.
- Add a Clean Now action for each enrolled location, using its configured mode and preserving the stability guard and permanent-delete confirmation.
- Remove the status-menu toggle list (Clipboard Toast, image converter, ClearURLs, Markdown cleaner, Twitch Notifications, Microphone Toast, Music blocking/replacement, Duration); the menu keeps Twitch, Mute, Pause, and Clean Markdown Clipboard Now. Duration is set in Tunables; the other toggles live in Tools settings.

### Fixed
- Deduplicate clipboard history by normalized text instead of exact bytes, so the same text copied from different apps (with extra HTML/RTF representations, UTF-16 vs UTF-8, or trailing newlines) updates the existing entry instead of creating a duplicate.

- Use remount-stable source identities for FUSE volumes, migrating saved roots only when their UUID still matches the mounted volume.
- Hide AVIF output on macOS versions without an ImageIO AVIF encoder and use WebP as the effective output format.
- Keep cleanup folder enrollment responsive while revalidating the selected volume before adding it.
- Keep cleanup enrollment and cleanup decision prompts nonmodal while preserving the permanent-delete confirmation.
- Exclude matches owned by nested enrolled roots from the selected Clean Now run.
- Block automatic clipboard conversion when any copied file is unreadable or not recognized as an image.

- Keep automatic clipboard image conversion running when its clipboard-content toast appears.
- Put converted WebP and AVIF image data on the clipboard alongside the output file reference.
- Keep automatically converted Sidekick screenshots file-backed on the clipboard.
- Combine regular clipboard-image and screenshot copy feedback with successful automatic conversion into one toast; suppress duplicate screenshot clipboard toasts.
- Prefer the selected output-format clipboard representation, require it to be available before skipping conversion, and ignore same-item file previews when the file is already in that format.

- Prevent selection panels and elevated display-covering overlays from hiding all window-capture candidates, while preserving ordinary window occlusion and partial coverage on adjacent displays.
- Reuse captured clipboard representations for rollback and preserve newer artifact ownership during async restoration.
- Focus the filename field when the Finder prompt opens.
- Avoid unnecessary occlusion work for windows with non-overlapping frames during window capture.
- Avoid offering screenshot windows missing from a partial on-screen enumeration.
- Exclude Sidekick's fullscreen screenshot overlay from window capture.
- Reuse enumerated window objects and display geometry during window capture to avoid redundant system queries.
- Capture full displays at their backing scale so Retina screenshots retain their full pixel resolution.
- Encode saved and format-copied screenshots at higher quality to preserve fine detail.

- Keep window capture active while retrying empty window inventories twice.
- Harden macOS cleanup against symlink-swapped paths, enforce stability for manual actions, preserve companion-file events, and correct cleanup settings feedback.
- Exclude the known macOS Cryptex mount literal from release privacy checks without relaxing other path checks.
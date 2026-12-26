import Foundation

/// A single searchable setting: its title and description, as shown on the
/// page that owns it. Search results jump to `page` when selected.
struct ToolsSettingSearchEntry: Equatable, Hashable {
    let title: String
    let page: ToolsSettingsPage
    let description: String

    static func matches(_ query: String, in entries: [ToolsSettingSearchEntry]) -> [ToolsSettingSearchEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let needle = trimmed.localizedLowercase
        return entries.filter { entry in
            entry.title.localizedLowercase.contains(needle)
                || entry.description.localizedLowercase.contains(needle)
                || entry.page.title.localizedLowercase.contains(needle)
        }
    }

    static let all: [ToolsSettingSearchEntry] = [
        ToolsSettingSearchEntry(
            title: "App launcher shortcut",
            page: .keybinds,
            description: "Press a new key combination to change it."
        ),
        ToolsSettingSearchEntry(
            title: "Clipboard history shortcut",
            page: .keybinds,
            description: "Default: ⌘⇧V. Choose another shortcut if it is already in use."),
        ToolsSettingSearchEntry(
            title: "Screenshot save & copy shortcut",
            page: .keybinds,
            description: "Save & Copy saves the capture to disk and copies it to the clipboard."
        ),
        ToolsSettingSearchEntry(
            title: "Convert clipboard images shortcut",
            page: .keybinds,
            description: "Convert the current clipboard image to the selected output format."
        ),
        ToolsSettingSearchEntry(
            title: "Clean Markdown shortcut",
            page: .keybinds,
            description: "Remove Markdown formatting while preserving readable text."
        ),
        ToolsSettingSearchEntry(
            title: "Direct paste",
            page: .keybinds,
            description: "Paste clipboard history items directly when Accessibility is granted, "
                + "otherwise put the item on the clipboard first."
        ),
        ToolsSettingSearchEntry(
            title: "Convert clipboard images",
            page: .clipboard,
            description: "Convert the current clipboard image to the selected output format."
        ),
        ToolsSettingSearchEntry(
            title: "Automatically convert clipboard images",
            page: .clipboard,
            description: "Convert new clipboard images to the selected output format and replace the clipboard."
        ),
        ToolsSettingSearchEntry(
            title: "Auto-delete converted clipboard images",
            page: .clipboard,
            description: "Clear the clipboard and remove the temporary image after the selected delay, if the conversion is still current."
        ),
        ToolsSettingSearchEntry(
            title: "Clean clipboard Markdown",
            page: .clipboard,
            description: "Remove Markdown formatting while preserving readable text."
        ),
        ToolsSettingSearchEntry(
            title: "Clean tracking parameters from URLs",
            page: .clipboard,
            description: "Remove common tracking parameters from copied URLs."
        ),
        ToolsSettingSearchEntry(
            title: "Image output format",
            page: .clipboard,
            description: "Used for clipboard conversions and encoded screenshots."
        ),
        ToolsSettingSearchEntry(
            title: "Clipboard notifications",
            page: .clipboard,
            description: "Show a toast when new clipboard content is detected."
        ),
        ToolsSettingSearchEntry(
            title: "Exact token counts",
            page: .clipboard,
            description: "Loads the token model when text is copied; uses more memory."
        ),
        ToolsSettingSearchEntry(
            title: "Pause clipboard toasts",
            page: .clipboard,
            description: "Temporarily hide clipboard toast notifications."
        ),
        ToolsSettingSearchEntry(
            title: "Don't Show Toast For",
            page: .clipboard,
            description: "Hide the toast when the app that caused the copy is one of these."
        ),
        ToolsSettingSearchEntry(
            title: "Copied Image Preview",
            page: .clipboard,
            description: "Choose which application opens the image when you double-click its clipboard toast."
        ),
        ToolsSettingSearchEntry(
            title: "Capture display to clipboard",
            page: .screenshots,
            description: "Select an area after capture to copy it."
        ),
        ToolsSettingSearchEntry(
            title: "Include cursor by default",
            page: .screenshots,
            description: "Use this setting when capturing from the menu bar or keyboard shortcut."
        ),
        ToolsSettingSearchEntry(
            title: "Copy screenshots in selected format",
            page: .screenshots,
            description: "Encode screenshots using the selected image output format before copying."
        ),
        ToolsSettingSearchEntry(
            title: "Save folder",
            page: .screenshots,
            description: "Choose where saved screenshots are written."
        ),
        ToolsSettingSearchEntry(
            title: "Filename template",
            page: .screenshots,
            description: "Tokens: {date}, {time}, {year}, {month}, {day}, {hour}, {minute}, {second}, {windowTitle} (window captures), " +
                "{random} (a random 7-character alphanumeric string). Adds the selected output format."
        ),
        ToolsSettingSearchEntry(
            title: "Theme",
            page: .appearance,
            description: "Match macOS uses Sidekick Light/Dark and follows macOS appearance changes."
        ),
        ToolsSettingSearchEntry(
            title: "Match macOS",
            page: .appearance,
            description: "Uses Sidekick Light in macOS Light and Sidekick Dark in macOS Dark."
        ),
        ToolsSettingSearchEntry(
            title: "Light",
            page: .appearance,
            description: "Bright surfaces and dark text."
        ),
        ToolsSettingSearchEntry(
            title: "Dark",
            page: .appearance,
            description: "Deep charcoal. Stays dark regardless of macOS appearance."
        ),
        ToolsSettingSearchEntry(
            title: "AMOLED Black",
            page: .appearance,
            description: "True-black surfaces with crisp contrast."
        ),
        ToolsSettingSearchEntry(
            title: "Screen Recording",
            page: .permissions,
            description: "Screen Recording access is required to capture screenshots."
        ),
        ToolsSettingSearchEntry(
            title: "Accessibility",
            page: .permissions,
            description: "Accessibility access is required for selected text, Finder file cut shortcuts, and Sidekick’s app-in-use Trash prompt."
        ),
        ToolsSettingSearchEntry(
            title: "Input Monitoring",
            page: .permissions,
            description: "Required for Auto Quit to detect inactivity."
        ),
        ToolsSettingSearchEntry(
            title: "Notifications",
            page: .permissions,
            description: "Used for Twitch alerts, Auto Quit notices, and cleanup notifications. Manage this in System Settings."
        ),
        ToolsSettingSearchEntry(
            title: "Finder Automation",
            page: .permissions,
            description: "Required to verify Finder’s selected items before moving them."
        ),
        ToolsSettingSearchEntry(
            title: "Clipboard image quality",
            page: .tunables,
            description: "Enter a percentage from 0 to 100. Higher quality may increase file size."
        ),
        ToolsSettingSearchEntry(
            title: "Screenshot image quality",
            page: .tunables,
            description: "Enter a percentage from 0 to 100. Used for WebP or AVIF output."
        ),
        ToolsSettingSearchEntry(
            title: "Utility toast duration",
            page: .tunables,
            description: "Seconds; enter any positive value. Applies to clipboard and screenshot feedback."
        ),
        ToolsSettingSearchEntry(
            title: "Twitch toast duration",
            page: .tunables,
            description: "Seconds; enter any positive value."
        ),
        ToolsSettingSearchEntry(
            title: "Twitch poll frequency",
            page: .tunables,
            description: "Seconds between checks; enter 30 or more. Longer intervals reduce API traffic."
        ),
        ToolsSettingSearchEntry(
            title: "Clipboard",
            page: .features,
            description: "Enable all clipboard notifications, conversions, and cleanup tools."
        ),
        ToolsSettingSearchEntry(
            title: "Notifications",
            page: .features,
            description: "Enable Twitch and microphone notifications."
        ),
        ToolsSettingSearchEntry(
            title: "Auto Quit",
            page: .features,
            description: "Enable Auto Quit and music launch blocking."
        ),
        ToolsSettingSearchEntry(
            title: "Link Routing",
            page: .features,
            description: "Enable browser link routing."
        ),
        ToolsSettingSearchEntry(
            title: "Clipboard history",
            page: .features,
            description: "Capture clipboard items at login and while unlocked. History is encrypted on this Mac. Turned off while the " +
                "Clipboard master switch is off."
        ),
        ToolsSettingSearchEntry(
            title: "App launcher",
            page: .features,
            description: "Search and open installed Mac apps or manage Android emulators from the launcher."
        ),
        ToolsSettingSearchEntry(
            title: "Screenshot capture",
            page: .features,
            description: "Enable Capture Screen and the screenshot save and copy shortcut."
        ),
        ToolsSettingSearchEntry(
            title: "Discord tools",
            page: .features,
            description: "Enable the Discord install, update, and restore tools."
        ),
        ToolsSettingSearchEntry(
            title: "Temporary Volume controls",
            page: .features,
            description: "Enable temporary mutes, scheduled mutes, and volume restore."
        ),
        ToolsSettingSearchEntry(
            title: "Mac Cleanup",
            page: .features,
            description: "Monitor enrolled folders and drives for AppleDouble cleanup."
        ),
        ToolsSettingSearchEntry(
            title: "Selection popup",
            page: .features,
            description: "Show the text selection popup when you select text in other apps."
        ),
        ToolsSettingSearchEntry(
            title: "Regex Builder",
            page: .features,
            description: "Build regular expressions from examples or presets in Tools."
        ),
        ToolsSettingSearchEntry(
            title: "Show microphone status notifications",
            page: .audio,
            description: "Show a toast when an application starts or stops using the microphone."
        ),
        ToolsSettingSearchEntry(
            title: "Microphone toast controls",
            page: .audio,
            description: "Hide alerts temporarily or show one immediately."
        ),
        ToolsSettingSearchEntry(
            title: "Output Volume",
            page: .outputVolume,
            description: "Temporarily mute an output device or schedule a mute."
        ),
        ToolsSettingSearchEntry(
            title: "Auto Quit",
            page: .autoQuit,
            description: "Off until you enable it. macOS system apps and processes are protected."
        ),
        ToolsSettingSearchEntry(
            title: "Idle timeout",
            page: .autoQuit,
            description: "Automatically close apps after inactivity or when their last unminimized window closes."
        ),
        ToolsSettingSearchEntry(
            title: "Force-quit grace period",
            page: .autoQuit,
            description: "Automatically close apps after inactivity or when their last unminimized window closes."
        ),
        ToolsSettingSearchEntry(
            title: "Last-window quitting",
            page: .autoQuit,
            description: "Off by default. When enabled, applies to eligible apps unless excluded below."
        ),
        ToolsSettingSearchEntry(
            title: "After Sidekick restarts",
            page: .autoQuit,
            description: "Choose whether running apps get fresh timers or resume saved activity timestamps."
        ),
        ToolsSettingSearchEntry(
            title: "Launch at login",
            page: .autoQuit,
            description: "Start Sidekick in the background when you sign in."
        ),
        ToolsSettingSearchEntry(
            title: "Prevent Music and iTunes from opening automatically",
            page: .music,
            description: "Sidekick intercepts media-key launches while running; other launches close after launch."
        ),
        ToolsSettingSearchEntry(
            title: "Android SDK path",
            page: .android,
            description: "Choose an SDK folder, or use automatic discovery through ANDROID_HOME, ANDROID_SDK_ROOT, and standard locations."
        ),
        ToolsSettingSearchEntry(
            title: "Finder integration",
            page: .finder,
            description: "New File, image background removal, voice isolation, Open Trash/Gatekeeper alert handling, and the Finder cut shortcut."
        ),
        ToolsSettingSearchEntry(
            title: "Finder background removal model",
            page: .finder,
            description: "Choose an existing .ben3 file for Finder. If none is selected, Sidekick uses its cached model or downloads one on first use."
        ),
        ToolsSettingSearchEntry(
            title: "ML Models",
            page: .mlModels,
            description: "Download, pause, or stop background removal (BEN3) and voice isolation models, and choose their quantization."
        ),
        ToolsSettingSearchEntry(
            title: "Selection Counts",
            page: .selection,
            description: "Choose which local counts appear beside a text selection."
        ),
        ToolsSettingSearchEntry(
            title: "Selection Actions",
            page: .selection,
            description: "Choose which actions appear and adjust their order."
        ),
        ToolsSettingSearchEntry(
            title: "Search engine",
            page: .selection,
            description: "After you release a text selection in another app, Sidekick shows a popup."),
        ToolsSettingSearchEntry(
            title: "Exclude popups in open apps",
            page: .selection,
            description: "Only apps currently running are listed here."
        ),
        ToolsSettingSearchEntry(
            title: "Discord",
            page: .discord,
            description: "Install, update, and restore Equicord or the Discord app."
        ),
        ToolsSettingSearchEntry(
            title: "Automatic action",
            page: .macCleanup,
            description: "Recursively remove `.DS_Store`, verified AppleDouble sidecars (`._*`), and exact `.AppleDouble` / `__MACOSX` " +
                "directories. ZIP files are not rewritten. Package folders and symlinks are skipped; traversal stays on the selected volume."
        ),
        ToolsSettingSearchEntry(
            title: "Route external links through Sidekick",
            page: .links,
            description: "Sidekick removes known tracking parameters and expands supported redirects offline before you choose a browser."
        ),
        ToolsSettingSearchEntry(
            title: "Browsers shown in the picker",
            page: .links,
            description: "Sidekick removes known tracking parameters and expands supported redirects offline before you choose a browser."
        ),
        ToolsSettingSearchEntry(
            title: "Twitch Notifications",
            page: .twitch,
            description: "Notify through macos notification center when a channel followed by your Twitch account goes live. This app never " +
                "opens or plays streams."
        ),
        ToolsSettingSearchEntry(
            title: "Enable notifications",
            page: .twitch,
            description: "Notify through macos notification center when a channel followed by your Twitch account goes live. This app never " +
                "opens or plays streams."
        ),
        ToolsSettingSearchEntry(
            title: "Notify for",
            page: .twitch,
            description: "Checked lists are separate by default. Enable “Keep checked between modes” to share them. Only checked mode with " +
                "none checked sends no notifications."
        ),
        ToolsSettingSearchEntry(
            title: "OAuth client ID",
            page: .twitch,
            description: "Optional public client ID. Leave blank to use app/source configuration."
        ),
        ToolsSettingSearchEntry(
            title: "Regex Builder",
            page: .regexBuilder,
            description: "Pick a preset, paste one example, or add pieces one at a time. You can also edit the pattern directly."
        ),
        ToolsSettingSearchEntry(
            title: "Start with a preset",
            page: .regexBuilder,
            description: "Pick a preset, paste one example, or add pieces one at a time. You can also edit the pattern directly."
        ),
        ToolsSettingSearchEntry(
            title: "Your pattern",
            page: .regexBuilder,
            description: "Choose what kind of piece to add, then press Add piece. The last piece can be repeated with the repeat choices below."
        ),
        ToolsSettingSearchEntry(
            title: "ML Models",
            page: .mlModels,
            description: "Choose the background-removal and voice-isolation model variants to download on demand."
        )
    ]
}

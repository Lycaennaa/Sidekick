# Setup

## Install a release

1. Download the ZIP or DMG asset from this repository’s GitHub Releases.
2. Verify its digest against the SHA-256 digest GitHub displays for that asset. For example:

   ```sh
   shasum -a 256 "$HOME/Downloads"/Sidekick-*.zip
   ```

3. Open the DMG and move Sidekick to Applications, or unzip the ZIP and move `Sidekick.app` to Applications.
4. Open Sidekick from Applications.

Releases are signed with this project’s self-signed certificate, not Developer ID signed or notarized. macOS on other computers does not trust it by default, so Gatekeeper may block launch. Verify the asset before opening it; do not disable Gatekeeper. Broad macOS distribution requires an Apple Developer ID certificate and notarization.

## Permissions and features

- Approve Screen Recording when macOS requests it to use screenshot capture.
- Enable Sidekick’s Finder Sync extension in macOS settings to add the “New File” command to Finder folder and background menus.
- Finder Sync remains sandboxed with a temporary absolute-path read-only exception to identify Finder targets. Sidekick’s main app creates the requested file using the signed-in user’s permissions; macOS privacy protections still apply.
- Choosing “New File” opens Sidekick’s filename prompt. Automation and Accessibility permissions are not required.
- Clipboard toasts, URL cleaning, Markdown cleaning, image conversion (WebP or AVIF), and screenshot processing run locally. Choose the image format in Tools > Clipboard; screenshot results are copied to the pasteboard.
- Microphone status reports activity and device/app names; Sidekick does not record audio.
- Twitch notifications are optional. In Tools, save a public Twitch client ID for built-in sign-in or enter a token with `user:read:follows`. Tokens are stored in macOS Keychain and can be removed in Tools.

See [FEATURES.md](FEATURES.md) for the full capability list and [PRIVACY.md](PRIVACY.md) for data handling.
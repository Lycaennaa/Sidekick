import Foundation

/// Pause durations offered by both the status menu and the Clipboard
/// settings page. One table so the two surfaces cannot drift.
enum ClipboardPauseOptions {
    struct Option: Equatable {
        let title: String
        let interval: TimeInterval?
    }

    static let all: [Option] = [
        Option(title: "15 Minutes", interval: 15 * 60),
        Option(title: "1 Hour", interval: 60 * 60),
        Option(title: "Until Resumed", interval: nil)
    ]
}

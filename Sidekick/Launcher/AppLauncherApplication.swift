import Foundation

struct AppLauncherApplication: Identifiable, Equatable, Sendable {
    let url: URL
    let name: String
    let bundleIdentifier: String

    var id: String { url.standardizedFileURL.path }
}

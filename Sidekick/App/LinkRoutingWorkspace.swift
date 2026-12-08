import CoreServices
import AppKit

@MainActor
protocol LinkRoutingWorkspace: AnyObject {
    var sidekickApplicationURL: URL { get }
    func registerSidekickApplication() -> Error?
    func applicationURLs(forScheme scheme: String) -> [URL]
    func bundleIdentifier(forApplicationAt applicationURL: URL) -> String?

    func defaultApplicationURL(forScheme scheme: String) -> URL?
    func setDefaultApplication(
        at applicationURL: URL,
        forScheme scheme: String,
        completion: @escaping @MainActor (Error?) -> Void
    )
    func open(
        _ urls: [URL],
        in applicationURL: URL,
        arguments: [String],
        createsNewApplicationInstance: Bool,
        completion: @escaping @MainActor (Error?) -> Void
    )
    func openUsingCurrentDefault(
        _ url: URL,
        completion: @escaping @MainActor (Error?) -> Void
    )
}

@MainActor
final class SystemLinkRoutingWorkspace: LinkRoutingWorkspace {
    private let workspace: NSWorkspace
    let sidekickApplicationURL: URL

    init(workspace: NSWorkspace = .shared, sidekickBundle: Bundle = .main) {
        self.workspace = workspace
        self.sidekickApplicationURL = sidekickBundle.bundleURL
    }

    func registerSidekickApplication() -> Error? {
        let status = LSRegisterURL(sidekickApplicationURL as CFURL, true)
        guard status == 0 else {
            return NSError(
                domain: "LaunchServices",
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "Launch Services could not register Sidekick.app."]
            )
        }
        return nil
    }

    func applicationURLs(forScheme scheme: String) -> [URL] {
        guard let url = Self.probeURL(forScheme: scheme) else { return [] }
        return workspace.urlsForApplications(toOpen: url)
    }

    func bundleIdentifier(forApplicationAt applicationURL: URL) -> String? {
        Bundle(url: applicationURL)?.bundleIdentifier
    }

    func defaultApplicationURL(forScheme scheme: String) -> URL? {
        guard let url = Self.probeURL(forScheme: scheme) else { return nil }
        return workspace.urlForApplication(toOpen: url)
    }

    func setDefaultApplication(
        at applicationURL: URL,
        forScheme scheme: String,
        completion: @escaping @MainActor (Error?) -> Void
    ) {
        workspace.setDefaultApplication(
            at: applicationURL,
            toOpenURLsWithScheme: scheme
        ) { error in
            Task { @MainActor in
                completion(error)
            }
        }
    }

    func open(
        _ urls: [URL],
        in applicationURL: URL,
        arguments: [String],
        createsNewApplicationInstance: Bool,
        completion: @escaping @MainActor (Error?) -> Void
    ) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = createsNewApplicationInstance || !arguments.isEmpty
        configuration.activates = true

        if arguments.isEmpty {
            workspace.open(urls, withApplicationAt: applicationURL, configuration: configuration) { [weak self] app, error in
                Task { @MainActor in
                    guard let self else { return }
                    self.completeOpen(app: app, error: error, completion: completion)
                }
            }
            return
        }

        configuration.arguments = arguments + urls.map(\.absoluteString)
        configuration.allowsRunningApplicationSubstitution = false
        workspace.openApplication(at: applicationURL, configuration: configuration) { [weak self] app, error in
            Task { @MainActor in
                guard let self else { return }
                self.completeOpen(app: app, error: error, completion: completion)
            }
        }
    }

    private func completeOpen(
        app: NSRunningApplication?,
        error: Error?,
        completion: @escaping @MainActor (Error?) -> Void
    ) {
        if app == nil && error == nil {
            completion(Self.openFailure("The browser did not launch."))
        } else {
            completion(error)
        }
    }

    func openUsingCurrentDefault(
        _ url: URL,
        completion: @escaping @MainActor (Error?) -> Void
    ) {
        guard let scheme = url.scheme?.lowercased(),
              let applicationURL = defaultApplicationURL(forScheme: scheme),
              !Self.sameApplicationURL(applicationURL, sidekickApplicationURL) else {
            completion(Self.openFailure("No other default browser is available."))
            return
        }
        open(
            [url],
            in: applicationURL,
            arguments: [],
            createsNewApplicationInstance: false,
            completion: completion
        )
    }

    private static func sameApplicationURL(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.standardizedFileURL.path == rhs.standardizedFileURL.path
    }

    private static func openFailure(_ message: String) -> NSError {
        NSError(
            domain: "Sidekick.LinkRouting",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }

    private static func probeURL(forScheme scheme: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "sidekick.invalid"
        return components.url
    }
}

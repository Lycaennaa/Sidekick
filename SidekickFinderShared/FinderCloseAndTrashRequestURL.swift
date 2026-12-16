import Foundation

enum FinderCloseAndTrashRequestURL {
    struct Request {
        let applicationURL: URL
        let forceQuit: Bool
    }

    static let scheme = "sidekick-close-and-trash"

    static func make(for applicationURL: URL, forceQuit: Bool = false) -> URL? {
        guard applicationURL.isFileURL,
              applicationURL.path.hasPrefix("/"),
              applicationURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame else {
            return nil
        }
        var components = URLComponents()
        components.scheme = scheme
        components.host = "close-and-trash"
        components.queryItems = [
            URLQueryItem(name: "application", value: applicationURL.standardizedFileURL.path)
        ]
        if forceQuit {
            components.queryItems?.append(URLQueryItem(name: "forceQuit", value: "1"))
        }
        return components.url
    }

    static func request(from requestURL: URL) -> Request? {
        guard !requestURL.isFileURL,
              let components = URLComponents(url: requestURL, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == scheme,
              components.host == "close-and-trash",
              components.path.isEmpty,
              components.fragment == nil,
              components.user == nil,
              components.password == nil,
              components.port == nil,
              let queryItems = components.queryItems else {
            return nil
        }
        let applicationItems = queryItems.filter { $0.name == "application" }
        let forceQuitItems = queryItems.filter { $0.name == "forceQuit" }
        guard applicationItems.count == 1,
              forceQuitItems.count <= 1,
              queryItems.count == applicationItems.count + forceQuitItems.count,
              let path = applicationItems[0].value,
              path.hasPrefix("/") else {
            return nil
        }
        let forceQuit: Bool
        if let forceQuitItem = forceQuitItems.first {
            guard forceQuitItem.value == "1" else { return nil }
            forceQuit = true
        } else {
            forceQuit = false
        }
        let applicationURL = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        guard FinderRunningApplicationLookup.isApplicationBundle(applicationURL) else {
            return nil
        }
        return Request(applicationURL: applicationURL, forceQuit: forceQuit)
    }
}

enum FinderSelectionCacheRequestURL {
    static let scheme = "sidekick-finder-selection-cache"

    static func make(for applicationURL: URL) -> URL? {
        guard applicationURL.isFileURL,
              applicationURL.path.hasPrefix("/"),
              applicationURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame else {
            return nil
        }
        var components = URLComponents()
        components.scheme = scheme
        components.host = "cache-selection"
        components.queryItems = [
            URLQueryItem(name: "application", value: applicationURL.standardizedFileURL.path)
        ]
        return components.url
    }

    static func applicationURL(from requestURL: URL) -> URL? {
        guard !requestURL.isFileURL,
              let components = URLComponents(url: requestURL, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == scheme,
              components.host == "cache-selection",
              components.path.isEmpty,
              components.fragment == nil,
              components.user == nil,
              components.password == nil,
              components.port == nil,
              let queryItems = components.queryItems,
              queryItems.count == 1,
              queryItems[0].name == "application",
              let path = queryItems[0].value,
              path.hasPrefix("/") else {
            return nil
        }
        let applicationURL = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        guard FinderRunningApplicationLookup.isApplicationBundle(applicationURL) else {
            return nil
        }
        return applicationURL
    }
}

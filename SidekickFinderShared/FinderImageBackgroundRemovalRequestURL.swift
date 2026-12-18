import Foundation
import UniformTypeIdentifiers

enum FinderImageBackgroundRemovalRequestURL {
    static let scheme = "sidekick-remove-background"


    struct Request: Equatable {
        let imageURLs: [URL]
    }

    static func make(
        for imageURL: URL,
        requestDirectoryURL: URL? = nil
    ) -> URL? {
        make(for: [imageURL], requestDirectoryURL: requestDirectoryURL)
    }

    static func make(
        for imageURLs: [URL],
        requestDirectoryURL: URL? = nil
    ) -> URL? {
        guard let requestDirectoryURL = requestDirectoryURL
            ?? FinderImageBackgroundRemovalRequestStore.defaultDirectoryURL else {
            return nil
        }
        let standardizedURLs = imageURLs.map(\.standardizedFileURL)
        guard !standardizedURLs.isEmpty,
              Set(standardizedURLs.map(\.path)).count == standardizedURLs.count,
              standardizedURLs.allSatisfy(isImageURL),
              let requestID = FinderImageBackgroundRemovalRequestStore.createRequest(
                for: standardizedURLs,
                requestDirectoryURL: requestDirectoryURL
              ) else {
            return nil
        }

        var components = URLComponents()
        components.scheme = scheme
        components.host = "remove-background"
        components.queryItems = [URLQueryItem(name: "request", value: requestID)]
        return components.url
    }

    static func request(
        from requestURL: URL,
        requestDirectoryURL: URL? = nil
    ) -> Request? {
        guard let requestDirectoryURL = requestDirectoryURL
            ?? FinderImageBackgroundRemovalRequestStore.defaultDirectoryURL else {
            return nil
        }
        guard !requestURL.isFileURL,
              let components = URLComponents(url: requestURL, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == scheme,
              components.host == "remove-background",
              components.path.isEmpty,
              components.fragment == nil,
              components.user == nil,
              components.password == nil,
              components.port == nil,
              let queryItems = components.queryItems,
              queryItems.count == 1,
              let queryItem = queryItems.first,
              queryItem.name == "request",
              let requestID = queryItem.value,
              let imageURLs = FinderImageBackgroundRemovalRequestStore.consumeRequest(
                withID: requestID,
                requestDirectoryURL: requestDirectoryURL
              ),
              imageURLs.allSatisfy(isImageURL) else {
            return nil
        }
        return Request(imageURLs: imageURLs)
    }


    nonisolated static func isImageURL(_ url: URL) -> Bool {
        guard url.isFileURL, url.path.hasPrefix("/") else { return false }
        return UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }
}

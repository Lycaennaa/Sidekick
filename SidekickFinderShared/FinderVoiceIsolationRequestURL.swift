import Foundation
import UniformTypeIdentifiers

nonisolated enum FinderVoiceIsolationRequestURL {
    enum Action: String, CaseIterable, Sendable {
        case cleanAudio = "clean-audio"
        case extractAndCleanAudio = "extract-clean-audio"
        case cleanAudioInVideo = "clean-audio-in-video"
        var finderMenuTag: Int {
            switch self {
            case .cleanAudio:
                return 1
            case .extractAndCleanAudio:
                return 2
            case .cleanAudioInVideo:
                return 3
            }
        }

        init?(finderMenuTag: Int) {
            guard let action = Self.allCases.first(where: { $0.finderMenuTag == finderMenuTag }) else {
                return nil
            }
            self = action
        }
    }
    enum MediaKind {
        case audio
        case video
    }

    struct Request: Sendable {
        let action: Action
        let sourceURL: URL
    }

    static let scheme = "sidekick-voice-isolation"

    static func mediaKind(for fileURL: URL) -> MediaKind? {
        guard fileURL.isFileURL,
              (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let type = UTType(filenameExtension: fileURL.pathExtension) else {
            return nil
        }
        if type.conforms(to: .audio) {
            return .audio
        }
        if type.conforms(to: .movie) || type.conforms(to: .video) {
            return .video
        }
        return nil
    }

    static func make(
        action: Action,
        for fileURL: URL,
        requestDirectoryURL: URL? = nil
    ) -> URL? {
        guard fileURL.isFileURL,
              fileURL.path.hasPrefix("/"),
              let mediaKind = mediaKind(for: fileURL),
              isCompatible(action, with: mediaKind),
              let requestDirectoryURL = requestDirectoryURL
                ?? FinderRequestRecordStore.defaultDirectoryURL,
              let requestID = FinderRequestRecordStore.createVoiceIsolationRequest(
                action: action.rawValue,
                for: fileURL,
                requestDirectoryURL: requestDirectoryURL
              ) else {
            return nil
        }
        var components = URLComponents()
        components.scheme = scheme
        components.host = "process"
        components.queryItems = [URLQueryItem(name: "request", value: requestID)]
        return components.url
    }

    static func make(
        finderMenuTag: Int,
        forSelectedItemURLs selectedItemURLs: [URL]?,
        requestDirectoryURL: URL? = nil
    ) -> URL? {
        guard let action = Action(finderMenuTag: finderMenuTag),
              let selectedItemURLs,
              selectedItemURLs.count == 1,
              let sourceURL = selectedItemURLs.first else {
            return nil
        }
        return make(action: action, for: sourceURL, requestDirectoryURL: requestDirectoryURL)
    }

    static func request(
        from requestURL: URL,
        requestDirectoryURL: URL? = nil
    ) -> Request? {
        guard let requestDirectoryURL = requestDirectoryURL
            ?? FinderRequestRecordStore.defaultDirectoryURL,
              let requestID = requestID(from: requestURL),
              let storedRequest = FinderRequestRecordStore.consumeVoiceIsolationRequest(
                withID: requestID,
                requestDirectoryURL: requestDirectoryURL
              ),
              let action = Action(rawValue: storedRequest.action),
              let mediaKind = mediaKind(for: storedRequest.sourceURL),
              isCompatible(action, with: mediaKind) else {
            return nil
        }
        return Request(action: action, sourceURL: storedRequest.sourceURL)
    }

    static func discard(_ requestURL: URL, requestDirectoryURL: URL? = nil) {
        guard let requestDirectoryURL = requestDirectoryURL
            ?? FinderRequestRecordStore.defaultDirectoryURL,
              let requestID = requestID(from: requestURL) else {
            return
        }
        _ = FinderRequestRecordStore.consumeVoiceIsolationRequest(
            withID: requestID,
            requestDirectoryURL: requestDirectoryURL
        )
    }

    private static func requestID(from requestURL: URL) -> String? {
        guard !requestURL.isFileURL,
              let components = URLComponents(url: requestURL, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == scheme,
              components.host == "process",
              components.path.isEmpty,
              components.fragment == nil,
              components.user == nil,
              components.password == nil,
              components.port == nil,
              let queryItems = components.queryItems,
              queryItems.count == 1,
              let queryItem = queryItems.first,
              queryItem.name == "request" else {
            return nil
        }
        return queryItem.value
    }

    private static func isCompatible(_ action: Action, with mediaKind: MediaKind) -> Bool {
        switch (action, mediaKind) {
        case (.cleanAudio, .audio), (.extractAndCleanAudio, .video), (.cleanAudioInVideo, .video):
            true
        default:
            false
        }
    }
}

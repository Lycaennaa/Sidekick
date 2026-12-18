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

    static func make(action: Action, for fileURL: URL) -> URL? {
        guard fileURL.isFileURL,
              fileURL.path.hasPrefix("/"),
              let mediaKind = mediaKind(for: fileURL),
              isCompatible(action, with: mediaKind) else {
            return nil
        }
        var components = URLComponents()
        components.scheme = scheme
        components.host = "process"
        components.queryItems = [
            URLQueryItem(name: "action", value: action.rawValue),
            URLQueryItem(name: "file", value: fileURL.standardizedFileURL.path)
        ]
        return components.url
    }

    static func make(finderMenuTag: Int, forSelectedItemURLs selectedItemURLs: [URL]?) -> URL? {
        guard let action = Action(finderMenuTag: finderMenuTag),
              let selectedItemURLs,
              selectedItemURLs.count == 1,
              let sourceURL = selectedItemURLs.first else {
            return nil
        }
        return make(action: action, for: sourceURL)
    }

    static func request(from requestURL: URL) -> Request? {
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
              queryItems.count == 2 else {
            return nil
        }
        let actionItems = queryItems.filter { $0.name == "action" }
        let fileItems = queryItems.filter { $0.name == "file" }
        guard actionItems.count == 1,
              fileItems.count == 1,
              let actionValue = actionItems[0].value,
              let action = Action(rawValue: actionValue),
              let path = fileItems[0].value,
              path.hasPrefix("/") else {
            return nil
        }
        let sourceURL = URL(fileURLWithPath: path).standardizedFileURL
        guard let mediaKind = mediaKind(for: sourceURL),
              isCompatible(action, with: mediaKind) else {
            return nil
        }
        return Request(action: action, sourceURL: sourceURL)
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

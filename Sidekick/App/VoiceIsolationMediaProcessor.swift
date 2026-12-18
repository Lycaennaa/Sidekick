import AVFoundation
import CoreMedia
import Darwin
import OSLog
import VoiceIsolatorMetal

nonisolated struct VoiceIsolationMediaProcessor: Sendable {
    private static let logger = Logger(subsystem: "Sidekick", category: "VoiceIsolation")
    private static let interruptedJobCleanupTask = Task.detached(priority: .utility) {
        do {
            try VoiceIsolationTemporaryJob.cleanupInterruptedJobs()
        } catch {
            logger.error("Could not scan interrupted voice isolation jobs.")
        }
    }

    static func scheduleInterruptedJobCleanup() {
        _ = interruptedJobCleanupTask
    }
    enum ProcessingError: LocalizedError {
        case invalidSource
        case unsupportedMedia
        case missingAudio
        case multipleAudioTracks
        case missingVideo
        case multipleVideoTracks
        case unreadableAudio(String)
        case invalidAudioSamples
        case cannotCreateOutput
        case passthroughUnavailable
        case outputCollision

        var errorDescription: String? {
            switch self {
            case .invalidSource:
                "Choose a readable audio or video file."
            case .unsupportedMedia:
                "This file type is not supported for voice isolation."
            case .missingAudio:
                "The selected file has no audio track."
            case .multipleAudioTracks:
                "This action supports files with one audio track."
            case .missingVideo:
                "The selected file has no video track."
            case .multipleVideoTracks:
                "Cleaning audio in a video supports one video track."
            case .unreadableAudio(let detail):
                "Sidekick could not decode the audio: \(detail)"
            case .invalidAudioSamples:
                "Sidekick received invalid audio samples from the media decoder."
            case .cannotCreateOutput:
                "Sidekick could not create the output file."
            case .passthroughUnavailable:
                "This video cannot be exported with its original video track unchanged."
            case .outputCollision:
                "Sidekick could not find an unused output filename."
            }
        }
    }

    private struct InputTracks {
        let audioTrack: AVAssetTrack
        let audioTimeRange: CMTimeRange
        let videoTrack: AVAssetTrack?
    }

    func process(
        _ request: FinderVoiceIsolationRequestURL.Request,
        modelURL: URL
    ) async throws -> URL {
        guard request.sourceURL.isFileURL,
              FileManager.default.isReadableFile(atPath: request.sourceURL.path),
              (try? request.sourceURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let mediaKind = FinderVoiceIsolationRequestURL.mediaKind(for: request.sourceURL) else {
            throw ProcessingError.invalidSource
        }
        guard isCompatible(request.action, with: mediaKind) else {
            throw ProcessingError.unsupportedMedia
        }

        let asset = AVURLAsset(url: request.sourceURL)
        let tracks = try await loadTracks(for: request, in: asset)
        await Self.interruptedJobCleanupTask.value
        let model = try VoiceIsolatorModel(wviURL: modelURL, mmapNoCopy: true)
        let temporaryJob = try VoiceIsolationTemporaryJob(sourceURL: request.sourceURL)
        defer { try? temporaryJob.cleanup() }
        let cleanedAudioURL = temporaryJob.directoryURL.appendingPathComponent("cleaned-audio.wav")
        try VoiceIsolationAudioCleaner().clean(
            asset: asset,
            audioTrack: tracks.audioTrack,
            timeRange: tracks.audioTimeRange,
            model: model,
            outputURL: cleanedAudioURL
        )
        return try await makeOutput(
            for: request,
            tracks: tracks,
            cleanedAudioURL: cleanedAudioURL,
            temporaryJob: temporaryJob
        )
    }

    private func loadTracks(
        for request: FinderVoiceIsolationRequestURL.Request,
        in asset: AVAsset
    ) async throws -> InputTracks {
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else { throw ProcessingError.missingAudio }
        guard audioTracks.count == 1, let audioTrack = audioTracks.first else {
            throw ProcessingError.multipleAudioTracks
        }

        let videoTrack: AVAssetTrack?
        switch request.action {
        case .cleanAudio:
            videoTrack = nil
        case .extractAndCleanAudio:
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            guard !videoTracks.isEmpty else { throw ProcessingError.missingVideo }
            videoTrack = nil
        case .cleanAudioInVideo:
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            guard !videoTracks.isEmpty else { throw ProcessingError.missingVideo }
            guard videoTracks.count == 1, let selectedVideoTrack = videoTracks.first else {
                throw ProcessingError.multipleVideoTracks
            }
            videoTrack = selectedVideoTrack
        }
        return InputTracks(
            audioTrack: audioTrack,
            audioTimeRange: try await audioTrack.load(.timeRange),
            videoTrack: videoTrack
        )
    }

    private func makeOutput(
        for request: FinderVoiceIsolationRequestURL.Request,
        tracks: InputTracks,
        cleanedAudioURL: URL,
        temporaryJob: VoiceIsolationTemporaryJob
    ) async throws -> URL {
        switch request.action {
        case .cleanAudio, .extractAndCleanAudio:
            return try moveToOutput(
                cleanedAudioURL,
                sourceURL: request.sourceURL,
                suffix: "-cleaned",
                fileExtension: "wav"
            )
        case .cleanAudioInVideo:
            guard let videoTrack = tracks.videoTrack else {
                throw ProcessingError.missingVideo
            }
            let temporaryVideoURL = temporaryJob.directoryURL.appendingPathComponent("remuxed-video.mov")
            try await VoiceIsolationVideoRemuxer().remux(
                sourceVideoTrack: videoTrack,
                sourceAudioTrack: tracks.audioTrack,
                cleanedAudioURL: cleanedAudioURL,
                outputURL: temporaryVideoURL
            )
            return try moveToOutput(
                temporaryVideoURL,
                sourceURL: request.sourceURL,
                suffix: "-audio-cleaned",
                fileExtension: "mov"
            )
        }
    }

    static func baseNameFittingOutputComponent(
        _ baseName: String,
        suffix: String,
        fileExtension: String,
        maximumComponentBytes: Int
    ) -> String? {
        let numberedSuffix = "\(suffix)-10000"
        let suffixBytes = numberedSuffix.decomposedStringWithCanonicalMapping.utf8.count
            + 1
            + fileExtension.decomposedStringWithCanonicalMapping.utf8.count
        guard suffixBytes <= maximumComponentBytes else { return nil }

        let maximumBaseNameBytes = maximumComponentBytes - suffixBytes
        var boundedBaseName = ""
        var usedBytes = 0
        for character in baseName {
            let characterBytes = String(character).decomposedStringWithCanonicalMapping.utf8.count
            guard usedBytes + characterBytes <= maximumBaseNameBytes else { break }
            boundedBaseName.append(character)
            usedBytes += characterBytes
        }
        return boundedBaseName
    }

    private func moveToOutput(
        _ temporaryURL: URL,
        sourceURL: URL,
        suffix: String,
        fileExtension: String
    ) throws -> URL {
        let directoryURL = sourceURL.deletingLastPathComponent()
        let baseName = sourceURL.deletingPathExtension().lastPathComponent
        let maximumComponentBytes = directoryURL.path.withCString {
            pathconf($0, _PC_NAME_MAX)
        }
        guard maximumComponentBytes > 0,
              let boundedBaseName = Self.baseNameFittingOutputComponent(
                baseName,
                suffix: suffix,
                fileExtension: fileExtension,
                maximumComponentBytes: Int(maximumComponentBytes)
              ) else {
            throw ProcessingError.cannotCreateOutput
        }
        for index in 1...10_000 {
            let numberedSuffix = index == 1 ? suffix : "\(suffix)-\(index)"
            let outputURL = directoryURL
                .appendingPathComponent(boundedBaseName + numberedSuffix)
                .appendingPathExtension(fileExtension)
            do {
                try FileManager.default.moveItem(at: temporaryURL, to: outputURL)
                return outputURL
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw ProcessingError.outputCollision
    }

    private func isCompatible(
        _ action: FinderVoiceIsolationRequestURL.Action,
        with mediaKind: FinderVoiceIsolationRequestURL.MediaKind
    ) -> Bool {
        switch (action, mediaKind) {
        case (.cleanAudio, .audio), (.extractAndCleanAudio, .video), (.cleanAudioInVideo, .video):
            true
        default:
            false
        }
    }
}

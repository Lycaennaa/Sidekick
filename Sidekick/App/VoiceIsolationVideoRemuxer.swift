import AVFoundation
import CoreMedia
import Foundation

nonisolated struct VoiceIsolationVideoRemuxer: Sendable {
    private typealias ProcessingError = VoiceIsolationMediaProcessor.ProcessingError

    func remux(
        sourceVideoTrack: AVAssetTrack,
        sourceAudioTrack: AVAssetTrack,
        cleanedAudioURL: URL,
        outputURL: URL
    ) async throws {
        let sourceVideoTimeRange = try await sourceVideoTrack.load(.timeRange)
        let videoTransform = try await sourceVideoTrack.load(.preferredTransform)
        let sourceAudioTimeRange = try await sourceAudioTrack.load(.timeRange)
        let composition = AVMutableComposition()
        guard let outputVideoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ), let outputAudioTrack = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw ProcessingError.cannotCreateOutput
        }
        try outputVideoTrack.insertTimeRange(
            sourceVideoTimeRange,
            of: sourceVideoTrack,
            at: sourceVideoTimeRange.start
        )
        outputVideoTrack.preferredTransform = videoTransform

        let cleanedAsset = AVURLAsset(url: cleanedAudioURL)
        let cleanedTracks = try await cleanedAsset.loadTracks(withMediaType: .audio)
        guard let cleanedAudioTrack = cleanedTracks.first else {
            throw ProcessingError.cannotCreateOutput
        }
        let cleanedTimeRange = try await cleanedAudioTrack.load(.timeRange)
        let insertDuration = CMTimeCompare(sourceAudioTimeRange.duration, cleanedTimeRange.duration) <= 0
            ? sourceAudioTimeRange.duration
            : cleanedTimeRange.duration
        guard insertDuration.isValid,
              !insertDuration.isIndefinite,
              CMTimeCompare(insertDuration, .zero) > 0 else {
            throw ProcessingError.cannotCreateOutput
        }
        try outputAudioTrack.insertTimeRange(
            CMTimeRange(start: cleanedTimeRange.start, duration: insertDuration),
            of: cleanedAudioTrack,
            at: sourceAudioTimeRange.start
        )

        guard let exporter = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetPassthrough
        ), exporter.supportedFileTypes.contains(.mov) else {
            throw ProcessingError.passthroughUnavailable
        }
        try await exporter.export(to: outputURL, as: .mov)
        try await validateVideoCodecUnchanged(
            sourceVideoTrack: sourceVideoTrack,
            outputURL: outputURL
        )
    }

    private func validateVideoCodecUnchanged(
        sourceVideoTrack: AVAssetTrack,
        outputURL: URL
    ) async throws {
        let originalFormats = try await sourceVideoTrack.load(.formatDescriptions)
        let outputAsset = AVURLAsset(url: outputURL)
        let outputVideoTracks = try await outputAsset.loadTracks(withMediaType: .video)
        guard outputVideoTracks.count == 1,
              let originalFormat = originalFormats.first,
              let outputVideoTrack = outputVideoTracks.first else {
            throw ProcessingError.passthroughUnavailable
        }
        let outputFormats = try await outputVideoTrack.load(.formatDescriptions)
        guard let outputFormat = outputFormats.first,
              CMFormatDescriptionGetMediaSubType(originalFormat)
                == CMFormatDescriptionGetMediaSubType(outputFormat) else {
            throw ProcessingError.passthroughUnavailable
        }
    }
}

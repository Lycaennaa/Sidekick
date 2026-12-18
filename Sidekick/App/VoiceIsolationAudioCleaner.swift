import AVFoundation
import CoreMedia
import Foundation
import VoiceIsolatorMetal

nonisolated struct VoiceIsolationAudioCleaner: Sendable {
    private typealias ProcessingError = VoiceIsolationMediaProcessor.ProcessingError
    private static let sampleRate = 48_000.0

    func clean(
        asset: AVAsset,
        audioTrack: AVAssetTrack,
        timeRange: CMTimeRange,
        model: VoiceIsolatorModel,
        outputURL: URL
    ) throws {
        let (reader, output) = try makeReader(
            asset: asset,
            audioTrack: audioTrack,
            timeRange: timeRange
        )

        guard let processingFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw ProcessingError.cannotCreateOutput
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Self.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let audioFile = try AVAudioFile(
            forWriting: outputURL,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        let stream = try VoiceIsolatorStream(model: model)
        try stream.prepare()
        defer {
            stream.reset(releaseKVPages: true)
            model.trimSharedScratch()
        }

        guard reader.startReading() else {
            throw ProcessingError.unreadableAudio(reader.error?.localizedDescription ?? "The reader did not start.")
        }
        var wroteSamples = 0
        while let sampleBuffer = output.copyNextSampleBuffer() {
            let samples = try Self.floatSamples(from: sampleBuffer)
            guard !samples.isEmpty else { continue }
            let isolatedSamples = try stream.push(samples)
            try Self.write(isolatedSamples, to: audioFile, format: processingFormat)
            let (newCount, overflow) = wroteSamples.addingReportingOverflow(isolatedSamples.count)
            guard !overflow else { throw ProcessingError.invalidAudioSamples }
            wroteSamples = newCount
        }
        guard reader.status == .completed else {
            throw ProcessingError.unreadableAudio(reader.error?.localizedDescription ?? "The reader stopped early.")
        }
        let tail = try stream.flush()
        try Self.write(tail, to: audioFile, format: processingFormat)
        let (finalCount, overflow) = wroteSamples.addingReportingOverflow(tail.count)
        guard !overflow, finalCount > 0 else { throw ProcessingError.invalidAudioSamples }
    }

    private func makeReader(
        asset: AVAsset,
        audioTrack: AVAssetTrack,
        timeRange: CMTimeRange
    ) throws -> (AVAssetReader, AVAssetReaderTrackOutput) {
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = timeRange
        let output = AVAssetReaderTrackOutput(
            track: audioTrack,
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: Self.sampleRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
        )
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ProcessingError.unsupportedMedia }
        reader.add(output)
        return (reader, output)
    }

    private static func floatSamples(from sampleBuffer: CMSampleBuffer) throws -> [Float] {
        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frameCount > 0,
              let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
            throw ProcessingError.invalidAudioSamples
        }
        let (expectedByteCount, overflow) = frameCount.multipliedReportingOverflow(by: MemoryLayout<Float>.size)
        guard !overflow,
              CMBlockBufferGetDataLength(blockBuffer) == expectedByteCount else {
            throw ProcessingError.invalidAudioSamples
        }
        var samples = [Float](repeating: 0, count: frameCount)
        let status = samples.withUnsafeMutableBytes { destination in
            guard let baseAddress = destination.baseAddress else { return kCMBlockBufferBadCustomBlockSourceErr }
            return CMBlockBufferCopyDataBytes(
                blockBuffer,
                atOffset: 0,
                dataLength: expectedByteCount,
                destination: baseAddress
            )
        }
        guard status == kCMBlockBufferNoErr else { throw ProcessingError.invalidAudioSamples }
        return samples
    }

    private static func write(
        _ samples: [Float],
        to audioFile: AVAudioFile,
        format: AVAudioFormat
    ) throws {
        guard !samples.isEmpty,
              let frameCapacity = AVAudioFrameCount(exactly: samples.count),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCapacity),
              let channelData = buffer.floatChannelData else {
            if samples.isEmpty { return }
            throw ProcessingError.cannotCreateOutput
        }
        buffer.frameLength = frameCapacity
        samples.withUnsafeBufferPointer { source in
            if let baseAddress = source.baseAddress {
                channelData[0].update(from: baseAddress, count: samples.count)
            }
        }
        try audioFile.write(from: buffer)
    }
}

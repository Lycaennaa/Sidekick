import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Metal
@testable import VoiceIsolatorMetal
import XCTest

final class VoiceIsolationMediaProcessorTests: XCTestCase {
    private var projectTempDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("build/test-tmp", isDirectory: true)
    }

    private func configuredModelURL() throws -> URL {
        guard let modelPath = ProcessInfo.processInfo.environment["VOICE_ISOLATOR_WVI"],
              FileManager.default.isReadableFile(atPath: modelPath) else {
            throw XCTSkip("Configure VOICE_ISOLATOR_WVI with a converted .wvi model to run the Metal integration test.")
        }
        guard let device = MTLCreateSystemDefaultDevice(), device.argumentBuffersSupport == .tier2 else {
            throw XCTSkip("Voice isolation requires Apple Silicon Metal tier-2 argument buffers.")
        }
        return URL(fileURLWithPath: modelPath)
    }

    func testSharedModelServesConcurrentStreamsAndMappingOutlivesModelWhenAvailable() async throws {
        let modelURL = try configuredModelURL()
        var retainedModel: VoiceIsolatorModel? = try VoiceIsolatorModel(wviURL: modelURL, mmapNoCopy: true)
        let weakModel = WeakObjectReference(try XCTUnwrap(retainedModel))
        guard retainedModel?.backingHandle != nil else {
            throw XCTSkip("The configured model did not use zero-copy mmap.")
        }
        let weakBackingOwner = WeakObjectReference(try XCTUnwrap(retainedModel?.backingHandle))
        let weightBuffer = try XCTUnwrap(retainedModel?.weightBuffer)
        let samples = (0..<12_000).map { Float(sin(Double($0) * 0.015)) * 0.05 }

        let outputs = try await concurrentClipOutputs(
            model: try XCTUnwrap(retainedModel),
            samples: samples
        )

        XCTAssertEqual(outputs.count, 2)
        XCTAssertGreaterThan(outputs[0].count, 0)
        XCTAssertEqual(outputs[0].count, outputs[1].count)
        XCTAssertTrue(outputs.allSatisfy { $0.allSatisfy(\.isFinite) })
        XCTAssertTrue(zip(outputs[0], outputs[1]).allSatisfy { abs($0.0 - $0.1) < 1e-3 })

        retainedModel = nil
        XCTAssertNil(weakModel.value)
        XCTAssertGreaterThan(weightBuffer.length, 0)
        XCTAssertNotNil(weakBackingOwner.value)
    }

    private func concurrentClipOutputs(model: VoiceIsolatorModel, samples: [Float]) async throws -> [[Float]] {
        try await withThrowingTaskGroup(of: [Float].self) { group in
            for _ in 0..<2 {
                group.addTask {
                    try model.isolateClip(samples, blockFrames: 8)
                }
            }

            var outputs: [[Float]] = []
            for try await output in group {
                outputs.append(output)
            }
            return outputs
        }
    }

    private final class WeakObjectReference {
        weak var value: AnyObject?

        init(_ value: AnyObject) {
            self.value = value
        }
    }

    func testOutputNameFitsFilesystemLimitForLongMultibyteStem() throws {
        let baseName = String(repeating: "é", count: 125)
        let boundedBaseName = try XCTUnwrap(
            VoiceIsolationMediaProcessor.baseNameFittingOutputComponent(
                baseName,
                suffix: "-cleaned",
                fileExtension: "wav",
                maximumComponentBytes: 255
            )
        )
        let longestOutputName = "\(boundedBaseName)-cleaned-10000.wav"
        XCTAssertNotEqual(boundedBaseName, baseName)
        XCTAssertTrue(baseName.hasPrefix(boundedBaseName))
        XCTAssertLessThanOrEqual(
            longestOutputName.decomposedStringWithCanonicalMapping.utf8.count,
            255
        )
    }

    func testDefaultProcessorCleansRealAudioWhenModelIsAvailable() async throws {
        let modelURL = try configuredModelURL()

        let directory = projectTempDirectory.appendingPathComponent(
            "voice-isolation-processor-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let inputURL = directory.appendingPathComponent("recording.wav")
        try writeTone(to: inputURL)
        let requestURL = try XCTUnwrap(
            FinderVoiceIsolationRequestURL.make(action: .cleanAudio, for: inputURL)
        )
        let request = try XCTUnwrap(FinderVoiceIsolationRequestURL.request(from: requestURL))
        let outputURL = try await VoiceIsolationMediaProcessor().process(
            request,
            modelURL: modelURL
        )

        XCTAssertEqual(outputURL.lastPathComponent, "recording-cleaned.wav")
        XCTAssertGreaterThan(try outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0, 44)
        let cleanedAudio = try AVAudioFile(forReading: outputURL)
        XCTAssertEqual(cleanedAudio.fileFormat.sampleRate, 48_000)
        XCTAssertEqual(cleanedAudio.fileFormat.channelCount, 1)
        XCTAssertGreaterThan(cleanedAudio.length, 0)
    }

    func testDefaultProcessorCleansAudioInRealVideoAndPreservesVideoCodecWhenModelIsAvailable() async throws {
        let modelURL = try configuredModelURL()
        let directory = projectTempDirectory.appendingPathComponent(
            "voice-isolation-video-processor-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let videoOnlyURL = directory.appendingPathComponent("video-only.mov")
        let sourceAudioURL = directory.appendingPathComponent("source.wav")
        let inputURL = directory.appendingPathComponent("interview.mov")
        try await writeVideo(to: videoOnlyURL)
        try writeTone(to: sourceAudioURL, sampleCount: 12_000)
        try await composeVideoWithAudio(videoURL: videoOnlyURL, audioURL: sourceAudioURL, outputURL: inputURL)

        let inputAsset = AVURLAsset(url: inputURL)
        let inputVideoTracks = try await inputAsset.loadTracks(withMediaType: .video)
        let inputVideoTrack = try XCTUnwrap(inputVideoTracks.first)
        let inputVideoFormats = try await inputVideoTrack.load(.formatDescriptions)
        let inputVideoCodec = CMFormatDescriptionGetMediaSubType(try XCTUnwrap(inputVideoFormats.first))
        let requestURL = try XCTUnwrap(
            FinderVoiceIsolationRequestURL.make(action: .cleanAudioInVideo, for: inputURL)
        )
        let request = try XCTUnwrap(FinderVoiceIsolationRequestURL.request(from: requestURL))
        let outputURL = try await VoiceIsolationMediaProcessor().process(request, modelURL: modelURL)

        XCTAssertEqual(outputURL.lastPathComponent, "interview-audio-cleaned.mov")
        let outputAsset = AVURLAsset(url: outputURL)
        let outputVideoTracks = try await outputAsset.loadTracks(withMediaType: .video)
        let outputAudioTracks = try await outputAsset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(outputVideoTracks.count, 1)
        XCTAssertEqual(outputAudioTracks.count, 1)

        let outputVideoTrack = try XCTUnwrap(outputVideoTracks.first)
        let outputVideoFormats = try await outputVideoTrack.load(.formatDescriptions)
        let outputVideoCodec = CMFormatDescriptionGetMediaSubType(try XCTUnwrap(outputVideoFormats.first))
        XCTAssertEqual(outputVideoCodec, inputVideoCodec)

        let outputAudioTrack = try XCTUnwrap(outputAudioTracks.first)
        let outputAudioTimeRange = try await outputAudioTrack.load(.timeRange)
        XCTAssertGreaterThan(CMTimeGetSeconds(outputAudioTimeRange.duration), 0)
        let reader = try AVAssetReader(asset: outputAsset)
        let audioOutput = AVAssetReaderTrackOutput(track: outputAudioTrack, outputSettings: nil)
        XCTAssertTrue(reader.canAdd(audioOutput))
        reader.add(audioOutput)
        XCTAssertTrue(
            reader.startReading(),
            reader.error?.localizedDescription ?? "Could not read the cleaned audio track."
        )
        let audioSample = try XCTUnwrap(audioOutput.copyNextSampleBuffer())
        XCTAssertGreaterThan(CMSampleBufferGetNumSamples(audioSample), 0)
        reader.cancelReading()
    }

    private func writeVideo(to url: URL) async throws {
        let width = 64
        let height = 64
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let videoInput = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height
            ]
        )
        videoInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
        )
        guard writer.canAdd(videoInput) else { throw FixtureError.cannotAddWriterInput }
        writer.add(videoInput)
        guard writer.startWriting() else { throw writer.error ?? FixtureError.writerCouldNotStart }
        writer.startSession(atSourceTime: .zero)

        for frame in 0..<8 {
            var attempts = 0
            while attempts < 500, !videoInput.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(10))
                attempts += 1
            }
            guard videoInput.isReadyForMoreMediaData else { throw FixtureError.writerInputTimedOut }
            let pixelBuffer = try makePixelBuffer(width: width, height: height, frame: frame)
            let presentationTime = CMTime(value: Int64(frame), timescale: 30)
            guard adaptor.append(pixelBuffer, withPresentationTime: presentationTime) else {
                throw writer.error ?? FixtureError.writerFailed
            }
        }

        videoInput.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? FixtureError.writerFailed
        }
    }

    private func makePixelBuffer(width: Int, height: Int, frame: Int) throws -> CVPixelBuffer {
        var optionalPixelBuffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes,
            &optionalPixelBuffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer = optionalPixelBuffer else {
            throw FixtureError.pixelBufferCreationFailed
        }
        guard CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else {
            throw FixtureError.pixelBufferLockFailed
        }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            throw FixtureError.pixelBufferBaseAddressUnavailable
        }

        let pixels = baseAddress.assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        for row in 0..<height {
            for column in 0..<width {
                let offset = row * bytesPerRow + column * 4
                pixels[offset] = UInt8((column + frame) % 256)
                pixels[offset + 1] = UInt8((row + frame) % 256)
                pixels[offset + 2] = UInt8((column + row + frame) % 256)
                pixels[offset + 3] = 255
            }
        }
        return pixelBuffer
    }

    private func composeVideoWithAudio(videoURL: URL, audioURL: URL, outputURL: URL) async throws {
        let videoAsset = AVURLAsset(url: videoURL)
        let videoTracks = try await videoAsset.loadTracks(withMediaType: .video)
        let videoTrack = try XCTUnwrap(videoTracks.first)
        let videoTimeRange = try await videoTrack.load(.timeRange)
        let videoTransform = try await videoTrack.load(.preferredTransform)

        let audioAsset = AVURLAsset(url: audioURL)
        let audioTracks = try await audioAsset.loadTracks(withMediaType: .audio)
        let audioTrack = try XCTUnwrap(audioTracks.first)
        let audioTimeRange = try await audioTrack.load(.timeRange)
        let duration = CMTimeCompare(videoTimeRange.duration, audioTimeRange.duration) <= 0
            ? videoTimeRange.duration
            : audioTimeRange.duration
        guard duration.isValid, !duration.isIndefinite, CMTimeCompare(duration, .zero) > 0 else {
            throw FixtureError.invalidMediaDuration
        }

        let composition = AVMutableComposition()
        guard let compositionVideoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ), let compositionAudioTrack = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw FixtureError.compositionTrackCreationFailed
        }
        try compositionVideoTrack.insertTimeRange(
            CMTimeRange(start: videoTimeRange.start, duration: duration),
            of: videoTrack,
            at: .zero
        )
        compositionVideoTrack.preferredTransform = videoTransform
        try compositionAudioTrack.insertTimeRange(
            CMTimeRange(start: audioTimeRange.start, duration: duration),
            of: audioTrack,
            at: .zero
        )
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw FixtureError.exporterUnavailable
        }
        guard exporter.supportedFileTypes.contains(.mov) else { throw FixtureError.exportTypeUnavailable }
        try await exporter.export(to: outputURL, as: .mov)
    }

    private enum FixtureError: Error {
        case cannotAddWriterInput
        case writerCouldNotStart
        case writerInputTimedOut
        case writerFailed
        case pixelBufferCreationFailed
        case pixelBufferLockFailed
        case pixelBufferBaseAddressUnavailable
        case invalidMediaDuration
        case compositionTrackCreationFailed
        case exporterUnavailable
        case exportTypeUnavailable
    }

    private func writeTone(to url: URL, sampleCount: Int = 4_800) throws {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 1,
            interleaved: false
        ), let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(sampleCount)
        ), let channel = buffer.floatChannelData?[0] else {
            XCTFail("Could not create a mono Float32 test buffer.")
            return
        }
        buffer.frameLength = AVAudioFrameCount(sampleCount)
        for index in 0..<sampleCount {
            channel[index] = Float(sin(Double(index) * 2 * .pi * 440 / 48_000)) * 0.1
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let file = try AVAudioFile(
            forWriting: url,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        try file.write(from: buffer)
    }
}

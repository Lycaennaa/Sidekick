import Foundation

public struct VoiceIsolatorStreamConfig: Sendable {
    public var blockFrames: Int
    public var lookaheadFrames: Int
    public var kvPrecision: KVCachePrecision
    public var windowMode: StreamingWindowMode

    public init(
        blockFrames: Int = 8,
        lookaheadFrames: Int = 2,
        kvPrecision: KVCachePrecision = .q6,
        windowMode: StreamingWindowMode = .slidingWindow(frames: 240)
    ) {
        self.blockFrames = blockFrames
        self.lookaheadFrames = lookaheadFrames
        self.kvPrecision = kvPrecision
        self.windowMode = windowMode
    }
}

/// Real-time 48 kHz mono causal streaming voice isolator backed by a shared `VoiceIsolatorModel`.
/// Not thread-safe: serialize `push`/`flush`/`reset` calls per stream instance.
/// Multiple stream instances (e.g. outgoing mic + incoming remote audio) may run concurrently on one shared model.
public final class VoiceIsolatorStream {
    public let model: VoiceIsolatorModel
    public let streamConfig: VoiceIsolatorStreamConfig

    private let dsp: SpectralDSP
    private let runner: VoiceIsolatorMetalRunner
    private let lookaheadIndex: Int
    private let hop: Int
    private let pad: Int
    private let bins: Int

    private var primary: VoiceIsolatorLaneState
    private var secondary: VoiceIsolatorLaneState?
    private var spare: VoiceIsolatorLaneState?

    private var pending: PendingFrameRing
    private var audio: [Float] = []
    private var audioBase: Int = 0
    private var signal: [Float] = []
    private var weights: [Float] = []
    private var synthesisBase: Int = 0
    private var analyzed: Int = 0
    private var synthesized: Int = 0
    private var released: Int = 0
    private var closed: Bool = false

    // Scratch buffer reused across blocks to avoid per-block heap churn
    private var paddedScratch: [Float] = []

    public init(model: VoiceIsolatorModel, config: VoiceIsolatorStreamConfig = .init()) throws {
        guard config.blockFrames >= 1 && config.blockFrames <= 64 else {
            throw VoiceIsolatorError.invalidArgument("blockFrames must be in 1...64")
        }
        guard config.lookaheadFrames >= 0 && config.lookaheadFrames <= ManifestValidator.maxLookaheadFrames else {
            throw VoiceIsolatorError.invalidArgument(
                "lookaheadFrames \(config.lookaheadFrames) outside 0...\(ManifestValidator.maxLookaheadFrames)"
            )
        }
        let choices = model.config.lookaheadChoices.isEmpty ? [model.config.lookaheadFrames] : model.config.lookaheadChoices
        guard let laIdx = choices.firstIndex(of: config.lookaheadFrames) else {
            throw VoiceIsolatorError.invalidArgument("lookaheadFrames \(config.lookaheadFrames) not in \(choices)")
        }
        let (pendingCapacity, capacityOverflow) = config.lookaheadFrames.addingReportingOverflow(config.blockFrames)
        guard !capacityOverflow else {
            throw VoiceIsolatorError.invalidArgument("lookaheadFrames + blockFrames overflow")
        }

        let laneWindow: Int
        switch config.windowMode {
        case .slidingWindow(let f):
            guard f >= 1 && f <= VoiceIsolatorLaneState.maxWindowFrames else {
                throw VoiceIsolatorError.invalidArgument(
                    "slidingWindow frames \(f) outside 1...\(VoiceIsolatorLaneState.maxWindowFrames)"
                )
            }
            laneWindow = f
        case .upstreamDualLane:
            laneWindow = 800
        }

        self.model = model
        self.streamConfig = config
        self.lookaheadIndex = laIdx
        self.hop = model.config.hopLength
        self.pad = model.config.nFFT / 2
        self.bins = model.config.bins
        self.dsp = try SpectralDSP(
            fftSize: model.config.nFFT,
            hop: model.config.hopLength,
            correctionBound: model.config.correctionBound
        )
        self.runner = try VoiceIsolatorMetalRunner(model: model, maxBlockFrames: config.blockFrames)
        self.primary = try VoiceIsolatorLaneState(
            model: model,
            windowFrames: laneWindow,
            maxBlockFrames: config.blockFrames,
            kvPrecision: config.kvPrecision
        )
        self.pending = try PendingFrameRing(
            frameCapacity: pendingCapacity,
            bins: model.config.bins
        )
        self.paddedScratch.reserveCapacity((config.blockFrames - 1) * hop + model.config.nFFT)
    }

    /// Algorithmic latency in samples (excluding inference and audio I/O buffering).
    public var latencySamples: Int {
        model.config.nFFT + streamConfig.lookaheadFrames * hop
    }

    /// Total GPU bytes currently allocated by this stream (KV cache pages + Mamba states + scratch, excluding shared weights).
    public var streamAllocatedBytes: Int {
        primary.allocatedBytes + (secondary?.allocatedBytes ?? 0) + (spare?.allocatedBytes ?? 0) + runner.scratchBytes
    }

    /// Warm up Metal pipelines and command submission before live audio starts.
    public func prepare() throws {
        let count = streamConfig.blockFrames
        memset(runner.spectrumPointer, 0, count * bins * 2 * MemoryLayout<Float>.stride)
        try runner.run(frames: count, lookaheadIndex: lookaheadIndex, lane: primary)
        reset(releaseKVPages: true)
    }

    /// Reset stream state. When `releaseKVPages` is true, frees all KV cache pages immediately.
    public func reset(releaseKVPages: Bool = true) {
        primary.reset(releaseKVPages: releaseKVPages)
        secondary?.reset(releaseKVPages: releaseKVPages)
        secondary = nil
        spare?.reset(releaseKVPages: releaseKVPages)
        if releaseKVPages { spare = nil }
        pending.reset()
        audio.removeAll(keepingCapacity: !releaseKVPages)
        signal.removeAll(keepingCapacity: !releaseKVPages)
        weights.removeAll(keepingCapacity: !releaseKVPages)
        audioBase = 0
        synthesisBase = 0
        analyzed = 0
        synthesized = 0
        released = 0
        closed = false
    }

    /// Push arbitrary chunk of mono 48 kHz Float32 PCM samples and return newly finalized isolated samples.
    public func push(_ samples: [Float]) throws -> [Float] {
        try samples.withUnsafeBufferPointer { buf in
            try push(buf)
        }
    }

    public func push(_ samples: UnsafeBufferPointer<Float>) throws -> [Float] {
        guard !closed else {
            throw VoiceIsolatorError.executionFailed("Stream was flushed; call reset() before pushing again")
        }
        if samples.count > 0 {
            audio.append(contentsOf: samples)
        }
        let total = audioBase + audio.count
        let limit = total >= pad ? (total - pad) / hop + 1 : 0
        try advance(to: limit)
        let out = release(upTo: synthesized * hop - pad)
        trim()
        return out
    }

    /// Finalize stream with zero-padded analysis tail and return remaining samples.
    public func flush() throws -> [Float] {
        guard !closed else { return [] }
        closed = true
        let total = audioBase + audio.count
        guard total > 0 else { return [] }
        try advance(to: total / hop + 1)
        synthesizePending(final: true)
        let out = release(upTo: total)
        trim()
        return out
    }

    private func advance(to limit: Int) throws {
        while analyzed < limit {
            switch streamConfig.windowMode {
            case .slidingWindow:
                let count = min(streamConfig.blockFrames, limit - analyzed)
                try processBlockSliding(count: count)
            case .upstreamDualLane:
                let window = 600
                let crossfade = 200
                let fadeStart = window - crossfade
                let pos = analyzed % window
                let toBoundary = (pos < fadeStart ? fadeStart : window) - pos
                let count = min(streamConfig.blockFrames, limit - analyzed, toBoundary)
                try processBlockDualLane(count: count, pos: pos, window: window, crossfade: crossfade, fadeStart: fadeStart)
            }
        }
    }

    public func profileGPU(simulatedFramePos: Int, iterations: Int = 5) throws -> [String: Double] {
        guard simulatedFramePos >= 0 else {
            throw VoiceIsolatorError.invalidArgument("simulatedFramePos must be >= 0")
        }
        let (endPos, overflow) = simulatedFramePos.addingReportingOverflow(streamConfig.blockFrames)
        guard !overflow, endPos <= VoiceIsolatorLaneState.maxFrameEndPos else {
            throw VoiceIsolatorError.invalidArgument(
                "simulatedFramePos \(simulatedFramePos) with blockFrames \(streamConfig.blockFrames) exceeds supported frame range"
            )
        }
        guard iterations > 0 else {
            throw VoiceIsolatorError.invalidArgument("iterations must be > 0")
        }
        let scratchLane = try VoiceIsolatorLaneState(
            model: model,
            windowFrames: primary.windowFrames,
            maxBlockFrames: streamConfig.blockFrames,
            kvPrecision: streamConfig.kvPrecision
        )
        defer { scratchLane.reset(releaseKVPages: true) }
        memset(runner.spectrumPointer, 0, streamConfig.blockFrames * bins * 2 * MemoryLayout<Float>.stride)
        // Warmup once
        _ = try runner.profileGPU(
            frames: streamConfig.blockFrames,
            lookaheadIndex: lookaheadIndex,
            lane: scratchLane,
            simulatedFramePos: simulatedFramePos
        )
        var acc: [String: Double] = [:]
        for _ in 0..<iterations {
            let res = try runner.profileGPU(
                frames: streamConfig.blockFrames,
                lookaheadIndex: lookaheadIndex,
                lane: scratchLane,
                simulatedFramePos: simulatedFramePos
            )
            for (k, v) in res { acc[k, default: 0] += v / Double(iterations) }
        }
        return acc
    }

    private func analyzeFrames(count: Int) {
        let first = analyzed * hop - pad
        let length = (count - 1) * hop + model.config.nFFT
        if paddedScratch.count != length {
            paddedScratch = [Float](repeating: 0, count: length)
        } else {
            paddedScratch.withUnsafeMutableBufferPointer { buf in
                _ = memset(buf.baseAddress!, 0, length * MemoryLayout<Float>.stride)
            }
        }
        let start = max(audioBase, first)
        let end = min(audioBase + audio.count, first + length)
        if start < end {
            audio.withUnsafeBufferPointer { src in
                paddedScratch.withUnsafeMutableBufferPointer { dst in
                    _ = memcpy(
                        dst.baseAddress!.advanced(by: start - first),
                        src.baseAddress!.advanced(by: start - audioBase),
                        (end - start) * MemoryLayout<Float>.stride
                    )
                }
            }
        }
        paddedScratch.withUnsafeBufferPointer { src in
            dsp.analyze(padded: src.baseAddress!, frames: count, outSpectrum: runner.spectrumPointer)
        }
    }

    private func processBlockSliding(count: Int) throws {
        analyzeFrames(count: count)
        try runner.run(frames: count, lookaheadIndex: lookaheadIndex, lane: primary)
        try pending.append(spectra: runner.spectrumPointer, raw: runner.rawOutPointer, count: count)
        analyzed += count
        synthesizePending(final: false)
    }

    private func processBlockDualLane(count: Int, pos: Int, window: Int, crossfade: Int, fadeStart: Int) throws {
        analyzeFrames(count: count)
        if pos >= fadeStart && secondary == nil {
            let nextLane: VoiceIsolatorLaneState
            if let s = spare {
                nextLane = s
                spare = nil
            } else {
                nextLane = try VoiceIsolatorLaneState(
                    model: model,
                    windowFrames: 800,
                    maxBlockFrames: streamConfig.blockFrames,
                    kvPrecision: streamConfig.kvPrecision
                )
            }
            nextLane.resetCopyingMamba(from: primary)
            secondary = nextLane
        }

        try runner.run(frames: count, lookaheadIndex: lookaheadIndex, lane: primary)
        let stagedStart = try pending.stageRaw(runner.rawOutPointer, count: count)

        if let sec = secondary {
            try runner.run(frames: count, lookaheadIndex: lookaheadIndex, lane: sec)
            pending.blendStagedRaw(
                at: stagedStart,
                with: runner.rawOutPointer,
                count: count,
                firstFade: pos - fadeStart,
                crossfade: crossfade
            )
            if pos + count == window {
                primary.reset(releaseKVPages: true)
                spare = primary
                primary = sec
                secondary = nil
            }
        }

        pending.commitStaged(spectra: runner.spectrumPointer, at: stagedStart, count: count)
        analyzed += count
        synthesizePending(final: false)
    }

    private func synthesizePending(final: Bool) {
        let count = final ? pending.count : max(0, pending.count - streamConfig.lookaheadFrames)
        guard count > 0 else { return }
        let needed = (synthesized + count - 1) * hop - synthesisBase + model.config.nFFT
        if needed > signal.count {
            let add = needed - signal.count
            signal.append(contentsOf: repeatElement(Float(0), count: add))
            weights.append(contentsOf: repeatElement(Float(0), count: add))
        }
        signal.withUnsafeMutableBufferPointer { sigBuf in
            weights.withUnsafeMutableBufferPointer { wBuf in
                pending.consume(count: count, lookaheadFrames: streamConfig.lookaheadFrames) { i, sp, rw in
                    let offset = (synthesized + i) * hop - synthesisBase
                    dsp.addCorrection(
                        spectrum: sp,
                        raw: rw,
                        at: offset,
                        signal: sigBuf.baseAddress!,
                        weights: wBuf.baseAddress!
                    )
                }
            }
        }
        synthesized += count
    }

    private func release(upTo limit: Int) -> [Float] {
        let end = min(limit, audioBase + audio.count)
        guard end > released else { return [] }
        let start = released
        released = end
        let n = end - start
        var out = [Float](repeating: 0, count: n)
        audio.withUnsafeBufferPointer { aBuf in
            signal.withUnsafeBufferPointer { sBuf in
                weights.withUnsafeBufferPointer { wBuf in
                    for i in 0..<n {
                        let sample = start + i
                        let idx = sample + pad - synthesisBase
                        out[i] = aBuf[sample - audioBase] + sBuf[idx] / max(wBuf[idx], 1.0e-11)
                    }
                }
            }
        }
        return out
    }

    private func trim() {
        let keepAudio = min(released, max(0, analyzed * hop - pad))
        if keepAudio > audioBase {
            audio.removeFirst(keepAudio - audioBase)
            audioBase = keepAudio
        }
        let keepSynth = min(synthesized * hop, released + pad)
        if keepSynth > synthesisBase {
            let drop = min(keepSynth - synthesisBase, signal.count)
            signal.removeFirst(drop)
            weights.removeFirst(drop)
            synthesisBase += drop
        }
    }
}

/// Preallocated contiguous ring buffer storing pending STFT spectra and decoder outputs
/// across streaming lookahead without per-frame heap allocations.
internal struct PendingFrameRing {
    let frameCapacity: Int
    let spectrumStride: Int
    let rawStride: Int

    private var spectra: [Float]
    private var raw: [Float]
    private var head: Int = 0
    private(set) var count: Int = 0

    static let maxFrameCapacity = 128
    static let maxTotalFloats = 64 * 1024 * 1024

    init(frameCapacity: Int, bins: Int) throws {
        guard frameCapacity >= 1, frameCapacity <= Self.maxFrameCapacity else {
            throw VoiceIsolatorError.invalidArgument(
                "PendingFrameRing frameCapacity \(frameCapacity) outside 1...\(Self.maxFrameCapacity)"
            )
        }
        guard bins > 0 else {
            throw VoiceIsolatorError.invalidArgument("PendingFrameRing bins must be > 0")
        }
        let (specStride, specStrideOv) = bins.multipliedReportingOverflow(by: 2)
        let (rawStride, rawStrideOv) = bins.multipliedReportingOverflow(by: 4)
        let (specCount, specCountOv) = frameCapacity.multipliedReportingOverflow(by: specStride)
        let (rawCount, rawCountOv) = frameCapacity.multipliedReportingOverflow(by: rawStride)
        let (totalFloats, totalOv) = specCount.addingReportingOverflow(rawCount)
        guard !specStrideOv, !rawStrideOv, !specCountOv, !rawCountOv, !totalOv,
              totalFloats <= Self.maxTotalFloats else {
            throw VoiceIsolatorError.invalidArgument(
                "PendingFrameRing allocation size exceeds safe bounds (capacity=\(frameCapacity), bins=\(bins))"
            )
        }
        self.frameCapacity = frameCapacity
        self.spectrumStride = specStride
        self.rawStride = rawStride
        self.spectra = [Float](repeating: 0, count: specCount)
        self.raw = [Float](repeating: 0, count: rawCount)
    }

    mutating func reset() {
        head = 0
        count = 0
    }

    mutating func append(spectra srcSpec: UnsafePointer<Float>, raw srcRaw: UnsafePointer<Float>, count frames: Int) throws {
        let start = try stageRaw(srcRaw, count: frames)
        commitStaged(spectra: srcSpec, at: start, count: frames)
    }

    mutating func stageRaw(_ srcRaw: UnsafePointer<Float>, count frames: Int) throws -> Int {
        guard frames >= 0, count + frames <= frameCapacity else {
            throw VoiceIsolatorError.executionFailed(
                "Pending frame ring overflow (count=\(count), adding=\(frames), capacity=\(frameCapacity))"
            )
        }
        let start = (head + count) % frameCapacity
        copy(from: srcRaw, count: frames, stride: rawStride, into: &raw, atFrame: start)
        return start
    }

    mutating func blendStagedRaw(
        at startFrame: Int,
        with secondaryRaw: UnsafePointer<Float>,
        count frames: Int,
        firstFade: Int,
        crossfade: Int
    ) {
        let stride = rawStride
        let cap = frameCapacity
        raw.withUnsafeMutableBufferPointer { dst in
            for f in 0..<frames {
                let w = Float(firstFade + f + 1) / Float(crossfade)
                let oneMinusW = 1.0 - w
                let dstBase = ((startFrame + f) % cap) * stride
                let srcBase = f * stride
                for i in 0..<stride {
                    dst[dstBase + i] = oneMinusW * dst[dstBase + i] + w * secondaryRaw[srcBase + i]
                }
            }
        }
    }

    mutating func commitStaged(spectra srcSpec: UnsafePointer<Float>, at startFrame: Int, count frames: Int) {
        copy(from: srcSpec, count: frames, stride: spectrumStride, into: &spectra, atFrame: startFrame)
        count += frames
    }

    mutating func consume(
        count consumeCount: Int,
        lookaheadFrames: Int,
        _ body: (_ index: Int, _ spectrum: UnsafePointer<Float>, _ raw: UnsafePointer<Float>) -> Void
    ) {
        guard consumeCount > 0 else { return }
        let last = count - 1
        let cap = frameCapacity
        let specStride = spectrumStride
        let rStride = rawStride
        let curHead = head
        spectra.withUnsafeBufferPointer { specBuf in
            raw.withUnsafeBufferPointer { rawBuf in
                let specBase = specBuf.baseAddress!
                let rawBase = rawBuf.baseAddress!
                for i in 0..<consumeCount {
                    let srcSlot = (curHead + i) % cap
                    let corSlot = (curHead + min(i + lookaheadFrames, last)) % cap
                    body(
                        i,
                        specBase.advanced(by: srcSlot * specStride),
                        rawBase.advanced(by: corSlot * rStride)
                    )
                }
            }
        }
        head = (head + consumeCount) % cap
        count -= consumeCount
        if count == 0 { head = 0 }
    }

    private func copy(
        from src: UnsafePointer<Float>,
        count frames: Int,
        stride: Int,
        into dst: inout [Float],
        atFrame startFrame: Int
    ) {
        guard frames > 0 else { return }
        let firstPart = min(frames, frameCapacity - startFrame)
        let secondPart = frames - firstPart
        dst.withUnsafeMutableBufferPointer { dstBuf in
            let base = dstBuf.baseAddress!
            _ = memcpy(
                base.advanced(by: startFrame * stride),
                src,
                firstPart * stride * MemoryLayout<Float>.stride
            )
            if secondPart > 0 {
                _ = memcpy(
                    base,
                    src.advanced(by: firstPart * stride),
                    secondPart * stride * MemoryLayout<Float>.stride
                )
            }
        }
    }
}

public extension VoiceIsolatorModel {
    /// High-throughput batch clip isolation for outgoing & incoming voice notes.
    /// Uses large GPU frame blocks (`blockFrames = 32` by default) to amortize weight bandwidth 4x,
    /// then immediately frees all temporary KV cache and GPU scratch buffers before returning.
    func isolateClip(
        _ samples: [Float],
        blockFrames: Int = 32,
        lookaheadFrames: Int = 2,
        kvPrecision: KVCachePrecision = .q6,
        windowMode: StreamingWindowMode = .slidingWindow(frames: 240)
    ) throws -> [Float] {
        guard !samples.isEmpty else { return [] }
        return try autoreleasepool {
            let stream = try VoiceIsolatorStream(
                model: self,
                config: VoiceIsolatorStreamConfig(
                    blockFrames: blockFrames,
                    lookaheadFrames: lookaheadFrames,
                    kvPrecision: kvPrecision,
                    windowMode: windowMode
                )
            )
            var out: [Float] = []
            out.reserveCapacity(samples.count)
            let chunkSamples = blockFrames * config.hopLength
            var offset = 0
            while offset < samples.count {
                let end = min(offset + chunkSamples, samples.count)
                let part = try samples.withUnsafeBufferPointer { buf in
                    let slice = UnsafeBufferPointer(start: buf.baseAddress!.advanced(by: offset), count: end - offset)
                    return try stream.push(slice)
                }
                out.append(contentsOf: part)
                offset = end
            }
            let tail = try stream.flush()
            out.append(contentsOf: tail)
            stream.reset(releaseKVPages: true)
            trimSharedScratch()
            return out
        }
    }
}

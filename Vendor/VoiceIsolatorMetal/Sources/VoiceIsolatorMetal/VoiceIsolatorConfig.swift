import Foundation

public enum VoiceIsolatorError: Error, LocalizedError {
    case invalidFormat(String)
    case missingTensor(String)
    case metalUnavailable(String)
    case shaderCompilation(String)
    case executionFailed(String)
    case invalidArgument(String)

    public var errorDescription: String? {
        switch self {
        case .invalidFormat(let msg): return "Invalid model format: \(msg)"
        case .missingTensor(let msg): return "Missing tensor: \(msg)"
        case .metalUnavailable(let msg): return "Metal unavailable: \(msg)"
        case .shaderCompilation(let msg): return "Shader compilation failed: \(msg)"
        case .executionFailed(let msg): return "Execution failed: \(msg)"
        case .invalidArgument(let msg): return "Invalid argument: \(msg)"
        }
    }
}

public enum WeightPrecision: UInt32, Sendable, CaseIterable {
    case fp16 = 0
    case q8 = 1     // Symmetric int8, group size 32, fp16 scale (34 bytes / 32 weights)
    case q4 = 2     // Asymmetric uint4, group size 32, fp16 scale + min (20 bytes / 32 weights)
    case mixed = 3  // Q8 for attention/mamba/encoder, Q4 for FFN + decoder hidden

    public var label: String {
        switch self {
        case .fp16: return "fp16"
        case .q8: return "q8"
        case .q4: return "q4"
        case .mixed: return "mixed"
        }
    }

    public init?(label: String) {
        switch label.lowercased() {
        case "fp16", "f16": self = .fp16
        case "q8", "int8", "q8_0": self = .q8
        case "q4", "int4", "q4_1": self = .q4
        case "mixed", "q8q4": self = .mixed
        default: return nil
        }
    }
}

public enum KVCachePrecision: UInt32, Sendable, CaseIterable {
    case fp16 = 0   // 128 bytes / head (64 halfs)
    case q8 = 1     // 68 bytes / head (64 int8 + 2 half scales, group 32)
    case q6 = 2     // 52 bytes / head (48 packed 6-bit + 2 half scales, group 32)
    case q5 = 4     // 44 bytes / head (40 packed 5-bit + 2 half scales, group 32)
    case q4 = 3     // 40 bytes / head (32 packed 4-bit + 2*(half scale, half min), group 32)

    public var label: String {
        switch self {
        case .fp16: return "fp16"
        case .q8: return "q8"
        case .q6: return "q6"
        case .q5: return "q5"
        case .q4: return "q4"
        }
    }

    public var bytesPerHead: Int {
        switch self {
        case .fp16: return 128
        case .q8: return 68
        case .q6: return 52
        case .q5: return 44
        case .q4: return 40
        }
    }

    public init?(label: String) {
        switch label.lowercased() {
        case "fp16", "f16": self = .fp16
        case "q8", "int8", "q8_0": self = .q8
        case "q6", "int6": self = .q6
        case "q5", "int5": self = .q5
        case "q4", "int4", "q4_1": self = .q4
        default: return nil
        }
    }
}

public enum StreamingWindowMode: Sendable, Equatable {
    /// Single-lane circular sliding window of `frames` frames (10 ms/frame).
    /// Constant latency with zero 2x crossfade spikes.
    case slidingWindow(frames: Int)
    /// Exact upstream Inworld dual-lane 600-frame window with 200-frame crossfade.
    /// Matches upstream golden reference within floating-point precision.
    case upstreamDualLane

    public var label: String {
        switch self {
        case .slidingWindow(let f): return "sliding-\(f)"
        case .upstreamDualLane: return "dual-lane"
        }
    }
}

public struct VoiceIsolatorConfig: Sendable, Codable {
    public let width: Int
    public let numHeads: Int
    public let nFFT: Int
    public let hopLength: Int
    public let sampleRate: Int
    public let bandPlan: [[Int]]
    public let blockTypes: [String]
    public let correctionBound: Float
    public let exclusiveSelfAttention: Bool
    public let exclusiveAxes: String
    public let mambaState: Int
    public let mambaConv: Int
    public let mambaExpand: Int
    public let causal: Bool
    public let lookaheadFrames: Int
    public let lookaheadChoices: [Int]
    public let attentionWindowFrames: Int

    public var headDim: Int { width / numHeads }
    public var bins: Int { nFFT / 2 + 1 }
    public var mambaInner: Int { mambaExpand * width }
    public var dtRank: Int { (width + 15) / 16 }
    public var exclusiveTime: Bool { exclusiveSelfAttention && (exclusiveAxes == "time" || exclusiveAxes == "both") }
    public var exclusiveBand: Bool { exclusiveSelfAttention && (exclusiveAxes == "band" || exclusiveAxes == "both") }

    enum CodingKeys: String, CodingKey {
        case width
        case numHeads = "num_heads"
        case nFFT = "n_fft"
        case hopLength = "hop_length"
        case sampleRate = "sample_rate"
        case bandPlan = "band_plan"
        case blockTypes = "block_types"
        case correctionBound = "correction_bound"
        case exclusiveSelfAttention = "exclusive_self_attention"
        case exclusiveAxes = "exclusive_axes"
        case mambaState = "mamba_state"
        case mambaConv = "mamba_conv"
        case mambaExpand = "mamba_expand"
        case causal
        case lookaheadFrames = "lookahead_frames"
        case lookaheadChoices = "lookahead_frames_choices"
        case attentionWindowFrames = "attention_window_frames"
    }

    public func makeBandLayout() -> BandLayout {
        let totalBins = max(0, bins)
        guard nFFT > 0, sampleRate > 0, totalBins > 0 else {
            return BandLayout(edges: [], totalBins: totalBins)
        }
        let hzPerBin = Double(sampleRate) / Double(nFFT)
        func roundHalfToEven(_ hz: Int) -> Int {
            guard hz > 0, hzPerBin > 0 else { return 0 }
            let scaled = rint(Double(hz) / hzPerBin)
            guard scaled.isFinite else { return totalBins }
            if scaled <= 0 { return 0 }
            if scaled >= Double(totalBins) { return totalBins }
            return Int(scaled)
        }
        var edges: [(start: Int, end: Int)] = []
        var start = 0
        for pair in bandPlan where pair.count == 2 {
            let w = max(1, roundHalfToEven(pair[0]))
            let upto = min(totalBins, roundHalfToEven(pair[1]))
            while start < upto {
                let end = start + min(w, upto - start)
                edges.append((start, end))
                start = end
            }
        }
        if start < totalBins {
            edges.append((start, totalBins))
        }
        return BandLayout(edges: edges, totalBins: totalBins)
    }
}

public struct BandLayout: Sendable {
    public let edges: [(start: Int, end: Int)]
    public let totalBins: Int
    public let maxBandBins: Int
    public let binOffsets: [Int]        // per-band start bin
    public let binCounts: [Int]         // per-band bin count
    public let encoderInputOffsets: [Int] // cumulative 2*binCount offsets (total = 2*totalBins)
    public let decoderChannelBands: [UInt8] // length = 4*totalBins, maps output channel -> band index
    public let decoderChannelLocalOffset: [UInt16] // unused if packed directly by global channel

    public var bandCount: Int { edges.count }

    public init(edges: [(start: Int, end: Int)], totalBins: Int) {
        let clampedTotalBins = max(0, totalBins)
        var normalizedEdges: [(start: Int, end: Int)] = []
        normalizedEdges.reserveCapacity(edges.count)
        var cursor = 0
        for edge in edges {
            guard cursor < clampedTotalBins else { break }
            let start = min(max(edge.start, cursor), clampedTotalBins)
            let end = min(max(edge.end, start), clampedTotalBins)
            if end > start {
                if start > cursor {
                    normalizedEdges.append((cursor, start))
                }
                normalizedEdges.append((start, end))
                cursor = end
            }
        }
        if cursor < clampedTotalBins {
            normalizedEdges.append((cursor, clampedTotalBins))
        }
        self.edges = normalizedEdges
        self.totalBins = clampedTotalBins
        let counts = normalizedEdges.map { $0.end - $0.start }
        self.maxBandBins = counts.max() ?? 0
        self.binOffsets = normalizedEdges.map(\.start)
        self.binCounts = counts
        var encOff: [Int] = []
        encOff.reserveCapacity(normalizedEdges.count)
        var acc = 0
        for width in counts {
            encOff.append(acc)
            let (nIn, mulOv) = width.multipliedReportingOverflow(by: 2)
            if !mulOv {
                let (nextAcc, addOv) = acc.addingReportingOverflow(nIn)
                acc = addOv ? Int.max : nextAcc
            } else {
                acc = Int.max
            }
        }
        self.encoderInputOffsets = encOff
        var chBands: [UInt8] = []
        var chLocal: [UInt16] = []
        let (reserved, resOv) = clampedTotalBins.multipliedReportingOverflow(by: 4)
        if !resOv {
            chBands.reserveCapacity(reserved)
            chLocal.reserveCapacity(reserved)
        }
        for (bandIdx, width) in counts.enumerated() {
            let (count, mulOv) = width.multipliedReportingOverflow(by: 4)
            guard !mulOv else { continue }
            let clampedBand = UInt8(clamping: bandIdx)
            for local in 0..<count {
                chBands.append(clampedBand)
                chLocal.append(UInt16(clamping: local))
            }
        }
        self.decoderChannelBands = chBands
        self.decoderChannelLocalOffset = chLocal
    }
}

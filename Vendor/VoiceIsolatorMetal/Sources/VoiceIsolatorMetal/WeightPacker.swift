import Foundation
import Metal
private struct Float16Bits {
    let bitPattern: UInt16

    var isFinite: Bool { bitPattern & 0x7c00 != 0x7c00 }
    var floatValue: Float { Self.float32(from: bitPattern) }

    init(_ value: Float) {
        bitPattern = Self.half(from: value)
    }

    private static func half(from value: Float) -> UInt16 {
        let source = value.bitPattern
        let sign = UInt16((source >> 16) & 0x8000)
        let sourceExponent = (source >> 23) & 0xff
        let fraction = source & 0x7f_ffff

        if sourceExponent == 0xff {
            return sign | 0x7c00 | (fraction == 0 ? 0 : 0x0200)
        }
        if sourceExponent == 0 {
            return sign
        }

        var halfExponent = Int(sourceExponent) - 127 + 15
        let significand = fraction | 0x80_0000
        if halfExponent >= 31 {
            return sign | 0x7c00
        }
        if halfExponent <= 0 {
            guard halfExponent >= -10 else { return sign }
            let shift = UInt32(14 - halfExponent)
            let truncated = significand >> shift
            let remainderMask = (UInt32(1) << shift) - 1
            let remainder = significand & remainderMask
            let halfway = UInt32(1) << (shift - 1)
            let roundsUp = remainder > halfway || (remainder == halfway && (truncated & 1) != 0)
            return sign | UInt16(truncated + (roundsUp ? 1 : 0))
        }

        var halfFraction = fraction >> 13
        let remainder = fraction & 0x1fff
        if remainder > 0x1000 || (remainder == 0x1000 && (halfFraction & 1) != 0) {
            halfFraction += 1
            if halfFraction == 0x400 {
                halfFraction = 0
                halfExponent += 1
            }
        }
        if halfExponent >= 31 {
            return sign | 0x7c00
        }
        return sign | UInt16(halfExponent << 10) | UInt16(halfFraction)
    }

    private static func float32(from half: UInt16) -> Float {
        let sign = UInt32(half & 0x8000) << 16
        let exponent = (half >> 10) & 0x1f
        let fraction = UInt32(half & 0x03ff)

        if exponent == 0 {
            guard fraction != 0 else { return Float(bitPattern: sign) }
            var normalizedFraction = fraction
            var floatExponent = -14
            while normalizedFraction & 0x0400 == 0 {
                normalizedFraction <<= 1
                floatExponent -= 1
            }
            normalizedFraction &= 0x03ff
            return Float(bitPattern: sign | (UInt32(floatExponent + 127) << 23) | (normalizedFraction << 13))
        }
        if exponent == 0x1f {
            return Float(bitPattern: sign | 0x7f80_0000 | (fraction << 13))
        }
        return Float(bitPattern: sign | (UInt32(exponent + 112) << 23) | (fraction << 13))
    }
}

/// Encoding for a 2D weight matrix stored in the packed `.wvi` blob.
public enum MatrixStorageFormat: UInt32, Codable, Sendable {
    case f32 = 0
    case fp16 = 1
    case q8 = 2   // int8[rows, cols] + half[rows, cols/32]
    case q4 = 3   // uint8[rows, cols/2] (low nibble even, high nibble odd) + half2[rows, cols/32] (scale, min)
}

public struct PackedTensorRef: Codable, Sendable {
    public let offset: Int       // byte offset in weight blob (64-byte aligned)
    public let byteCount: Int
    public let format: MatrixStorageFormat
    public let rows: Int
    public let cols: Int
    public let scalesOffset: Int // byte offset for q8/q4 scales (0 if unused)
}

public struct Mamba1PackedRefs: Codable, Sendable {
    public let inProj: PackedTensorRef     // [2048, 512]
    public let convW: PackedTensorRef      // [1024, 4] F32
    public let convB: PackedTensorRef      // [1024] F32
    public let xProj: PackedTensorRef      // [64, 1024] FP16
    public let dtW: PackedTensorRef        // [1024, 32] F32
    public let dtB: PackedTensorRef        // [1024] F32
    public let negExpA: PackedTensorRef    // [1024, 16] F32
    public let dSkip: PackedTensorRef      // [1024] F32
    public let outProj: PackedTensorRef    // [512, 1024]
}

public struct TransformerBlockRefs: Codable, Sendable {
    public let timeNorm1W: PackedTensorRef
    public let timeNorm1B: PackedTensorRef
    public let timeQkvW: PackedTensorRef
    public let timeQkvB: PackedTensorRef
    public let timeProjW: PackedTensorRef
    public let timeProjB: PackedTensorRef
    public let timeNorm2W: PackedTensorRef
    public let timeNorm2B: PackedTensorRef
    public let timeFfn1W: PackedTensorRef
    public let timeFfn1B: PackedTensorRef
    public let timeFfn2W: PackedTensorRef
    public let timeFfn2B: PackedTensorRef

    public let bandNorm1W: PackedTensorRef
    public let bandNorm1B: PackedTensorRef
    public let bandQkvW: PackedTensorRef
    public let bandQkvB: PackedTensorRef
    public let bandProjW: PackedTensorRef
    public let bandProjB: PackedTensorRef
    public let bandNorm2W: PackedTensorRef
    public let bandNorm2B: PackedTensorRef
    public let bandFfn1W: PackedTensorRef
    public let bandFfn1B: PackedTensorRef
    public let bandFfn2W: PackedTensorRef
    public let bandFfn2B: PackedTensorRef
}

public struct MambaBlockRefs: Codable, Sendable {
    public let timeFwd: Mamba1PackedRefs
    public let timeOutputProjW: PackedTensorRef
    public let timeOutputProjB: PackedTensorRef
    public let timeNormW: PackedTensorRef
    public let timeNormB: PackedTensorRef

    public let freqFwd: Mamba1PackedRefs
    public let freqBwd: Mamba1PackedRefs
    public let freqOutputProjW: PackedTensorRef
    public let freqOutputProjB: PackedTensorRef
    public let freqNormW: PackedTensorRef
    public let freqNormB: PackedTensorRef
}

public enum BlockPackedRefs: Codable, Sendable {
    case transformer(TransformerBlockRefs)
    case mamba(MambaBlockRefs)
}

public struct PackedWeightManifest: Codable, Sendable {
    public let version: Int
    public let precision: String
    public let config: VoiceIsolatorConfig
    public let blobByteCount: Int

    // Encoder
    public let encNormW: PackedTensorRef        // [2050] F32
    public let encNormB: PackedTensorRef        // [2050] F32
    public let encWeight: PackedTensorRef       // sum_b (512 * 2 * bins_b) FP16
    public let encBiasLookahead: PackedTensorRef // [3, 46, 512] F32
    public let encBandMeta: PackedTensorRef     // [46] uint4(binStart, binCount, inputOff, weightElemOff)

    // Blocks
    public let blocks: [BlockPackedRefs]

    // Decoder
    public let decFilmScale: PackedTensorRef    // [512] F32
    public let decFilmShift: PackedTensorRef    // [512] F32
    public let decNormW: PackedTensorRef        // [46, 512] F32
    public let decNormB: PackedTensorRef        // [46, 512] F32
    public let decHiddenW: PackedTensorRef      // [46 * 512, 512] (quantized)
    public let decHiddenB: PackedTensorRef      // [46, 512] F32
    public let decOutW: PackedTensorRef         // [4100, 512] (quantized or FP16)
    public let decOutB: PackedTensorRef         // [4100] F32
    public let decChannelBands: PackedTensorRef // [4100] uint8
}

/// Converts a GGUF F32 Voice Isolator checkpoint into a compact, 64-byte-aligned `.wvi` file
/// ready for direct zero-copy mmap loading into a single Metal buffer.
public enum WeightPacker {
    public static let magic = Data("WVI1".utf8)
    public static let headerAlignment = 16384 // 16 KiB page-aligned blob start for Apple Silicon mmap bytesNoCopy

    internal final class BlobBuilder {
        var data = Data()

        init(capacity: Int) {
            data.reserveCapacity(capacity)
        }

        private func align64() {
            let rem = data.count & 63
            if rem != 0 {
                data.append(Data(count: 64 - rem))
            }
        }

        func appendF32(_ values: [Float], rows: Int, cols: Int = 1) throws -> PackedTensorRef {
            guard values.allSatisfy(\.isFinite) else {
                throw VoiceIsolatorError.invalidFormat("Non-finite F32 tensor value encountered during weight packing")
            }
            align64()
            let off = data.count
            values.withUnsafeBytes { data.append(contentsOf: $0) }
            return PackedTensorRef(
                offset: off, byteCount: data.count - off,
                format: .f32, rows: rows, cols: cols, scalesOffset: 0
            )
        }

        func appendRaw(_ bytes: Data, rows: Int, cols: Int = 1) -> PackedTensorRef {
            align64()
            let off = data.count
            data.append(bytes)
            return PackedTensorRef(
                offset: off, byteCount: bytes.count,
                format: .f32, rows: rows, cols: cols, scalesOffset: 0
            )
        }

        func appendFP16(_ values: [Float], rows: Int, cols: Int) throws -> PackedTensorRef {
            align64()
            let off = data.count
            var halfs = [UInt16](repeating: 0, count: values.count)
            for i in 0..<values.count {
                let v = values[i]
                guard v.isFinite else {
                    throw VoiceIsolatorError.invalidFormat("Non-finite weight encountered during FP16 packing")
                }
                let h = Float16Bits(v)
                guard h.isFinite else {
                    throw VoiceIsolatorError.invalidFormat("Weight value \(v) overflows FP16 range")
                }
                halfs[i] = h.bitPattern
            }
            halfs.withUnsafeBytes { data.append(contentsOf: $0) }
            return PackedTensorRef(
                offset: off, byteCount: data.count - off,
                format: .fp16, rows: rows, cols: cols, scalesOffset: 0
            )
        }

        func appendMatrix(_ values: [Float], rows: Int, cols: Int, format: MatrixStorageFormat, transposeForGemm: Bool = false) throws -> PackedTensorRef {
            let N = rows
            let K = cols
            guard values.count == N * K else {
                throw VoiceIsolatorError.invalidFormat("Matrix element count \(values.count) != \(N)x\(K)")
            }
            switch format {
            case .f32:
                return try appendF32(values, rows: N, cols: K)
            case .fp16:
                if !transposeForGemm {
                    return try appendFP16(values, rows: N, cols: K)
                }
                align64()
                let off = data.count
                var halfs = [UInt16](repeating: 0, count: K * N)
                try values.withUnsafeBufferPointer { src in
                    for n in 0..<N {
                        let srcRow = n * K
                        for k in 0..<K {
                            let v = src[srcRow + k]
                            guard v.isFinite else {
                                throw VoiceIsolatorError.invalidFormat("Non-finite weight encountered during FP16 matrix packing")
                            }
                            let h = Float16Bits(v)
                            guard h.isFinite else {
                                throw VoiceIsolatorError.invalidFormat("Weight value \(v) overflows FP16 range")
                            }
                            halfs[k * N + n] = h.bitPattern
                        }
                    }
                }
                halfs.withUnsafeBytes { data.append(contentsOf: $0) }
                return PackedTensorRef(
                    offset: off, byteCount: data.count - off,
                    format: .fp16, rows: N, cols: K, scalesOffset: 0
                )
            case .q8:
                guard K % 32 == 0 else {
                    throw VoiceIsolatorError.invalidFormat("Q8 requires cols multiple of 32 (got \(K))")
                }
                let groupsPerRow = K / 32
                var qData = [Int8](repeating: 0, count: N * K)
                var scales = [UInt16](repeating: 0, count: N * groupsPerRow)
                try values.withUnsafeBufferPointer { src in
                    for n in 0..<N {
                        let rowOff = n * K
                        for g in 0..<groupsPerRow {
                            let base = rowOff + g * 32
                            var maxAbs: Float = 0
                            for i in 0..<32 {
                                let v = src[base + i]
                                guard v.isFinite else {
                                    throw VoiceIsolatorError.invalidFormat("Non-finite weight encountered during Q8 quantization")
                                }
                                let a = abs(v)
                                if a > maxAbs { maxAbs = a }
                            }
                            let scale = max(maxAbs / 127.0, 1e-8)
                            let scale16 = Float16Bits(scale)
                            guard scale16.isFinite else {
                                throw VoiceIsolatorError.invalidFormat("Q8 quantization scale \(scale) overflows FP16")
                            }
                            let effScale = scale16.floatValue
                            let invScale = effScale > 0 ? (1.0 / effScale) : 0
                            if transposeForGemm {
                                scales[g * N + n] = scale16.bitPattern
                                for i in 0..<32 {
                                    let scaled = roundf(src[base + i] * invScale)
                                    guard scaled.isFinite else {
                                        throw VoiceIsolatorError.invalidFormat("Non-finite scaled weight during Q8 quantization")
                                    }
                                    let q = Int(max(-127.0, min(127.0, scaled)))
                                    qData[(g * 32 + i) * N + n] = Int8(q)
                                }
                            } else {
                                scales[n * groupsPerRow + g] = scale16.bitPattern
                                for i in 0..<32 {
                                    let scaled = roundf(src[base + i] * invScale)
                                    guard scaled.isFinite else {
                                        throw VoiceIsolatorError.invalidFormat("Non-finite scaled weight during Q8 quantization")
                                    }
                                    let q = Int(max(-127.0, min(127.0, scaled)))
                                    qData[base + i] = Int8(q)
                                }
                            }
                        }
                    }
                }
                align64()
                let wOff = data.count
                qData.withUnsafeBytes { data.append(contentsOf: $0) }
                let wBytes = data.count - wOff
                align64()
                let sOff = data.count
                scales.withUnsafeBytes { data.append(contentsOf: $0) }
                return PackedTensorRef(
                    offset: wOff, byteCount: wBytes,
                    format: .q8, rows: N, cols: K, scalesOffset: sOff
                )
            case .q4:
                guard K % 32 == 0 else {
                    throw VoiceIsolatorError.invalidFormat("Q4 requires cols multiple of 32 (got \(K))")
                }
                let groupsPerRow = K / 32
                if transposeForGemm {
                    guard N % 2 == 0 else {
                        throw VoiceIsolatorError.invalidFormat("Transposed Q4 requires even rows (got \(N))")
                    }
                    var qData = [UInt8](repeating: 0, count: K * (N / 2))
                    var scaleMins = [UInt16](repeating: 0, count: groupsPerRow * N * 2)
                    try values.withUnsafeBufferPointer { src in
                        for n in 0..<N {
                            let rowOff = n * K
                            let nPair = n >> 1
                            let isHigh = (n & 1) != 0
                            for g in 0..<groupsPerRow {
                                let base = rowOff + g * 32
                                var minV = src[base]
                                var maxV = src[base]
                                guard minV.isFinite else {
                                    throw VoiceIsolatorError.invalidFormat("Non-finite weight encountered during Q4 quantization")
                                }
                                for i in 1..<32 {
                                    let v = src[base + i]
                                    guard v.isFinite else {
                                        throw VoiceIsolatorError.invalidFormat("Non-finite weight encountered during Q4 quantization")
                                    }
                                    if v < minV { minV = v }
                                    if v > maxV { maxV = v }
                                }
                                let range = maxV - minV
                                guard range.isFinite else {
                                    throw VoiceIsolatorError.invalidFormat("Q4 quantization range overflow")
                                }
                                let scale = max(range / 15.0, 1e-8)
                                let scale16 = Float16Bits(scale)
                                let min16 = Float16Bits(minV)
                                guard scale16.isFinite, min16.isFinite else {
                                    throw VoiceIsolatorError.invalidFormat("Q4 quantization scale/min overflows FP16")
                                }
                                let effScale = scale16.floatValue
                                let effMin = min16.floatValue
                                let smIdx = (g * N + n) * 2
                                scaleMins[smIdx] = scale16.bitPattern
                                scaleMins[smIdx + 1] = min16.bitPattern
                                let invScale = effScale > 0 ? (1.0 / effScale) : 0
                                for i in 0..<32 {
                                    let scaled = roundf((src[base + i] - effMin) * invScale)
                                    guard scaled.isFinite else {
                                        throw VoiceIsolatorError.invalidFormat("Non-finite scaled weight during Q4 quantization")
                                    }
                                    let q = UInt8(max(0.0, min(15.0, scaled)))
                                    let dstIdx = (g * 32 + i) * (N >> 1) + nPair
                                    if isHigh {
                                        qData[dstIdx] |= (q << 4)
                                    } else {
                                        qData[dstIdx] |= q
                                    }
                                }
                            }
                        }
                    }
                    align64()
                    let wOff = data.count
                    qData.withUnsafeBytes { data.append(contentsOf: $0) }
                    let wBytes = data.count - wOff
                    align64()
                    let sOff = data.count
                    scaleMins.withUnsafeBytes { data.append(contentsOf: $0) }
                    return PackedTensorRef(
                        offset: wOff, byteCount: wBytes,
                        format: .q4, rows: N, cols: K, scalesOffset: sOff
                    )
                }
                var qData = [UInt8](repeating: 0, count: N * (K / 2))
                var scaleMins = [UInt16](repeating: 0, count: N * groupsPerRow * 2)
                try values.withUnsafeBufferPointer { src in
                    for r in 0..<N {
                        let rowOff = r * K
                        let qRowOff = r * (K / 2)
                        for g in 0..<groupsPerRow {
                            let base = rowOff + g * 32
                            var minV = src[base]
                            var maxV = src[base]
                            guard minV.isFinite else {
                                throw VoiceIsolatorError.invalidFormat("Non-finite weight encountered during Q4 quantization")
                            }
                            for i in 1..<32 {
                                let v = src[base + i]
                                guard v.isFinite else {
                                    throw VoiceIsolatorError.invalidFormat("Non-finite weight encountered during Q4 quantization")
                                }
                                if v < minV { minV = v }
                                if v > maxV { maxV = v }
                            }
                            let range = maxV - minV
                            guard range.isFinite else {
                                throw VoiceIsolatorError.invalidFormat("Q4 quantization range overflow")
                            }
                            let scale = max(range / 15.0, 1e-8)
                            let scale16 = Float16Bits(scale)
                            let min16 = Float16Bits(minV)
                            guard scale16.isFinite, min16.isFinite else {
                                throw VoiceIsolatorError.invalidFormat("Q4 quantization scale/min overflows FP16")
                            }
                            let effScale = scale16.floatValue
                            let effMin = min16.floatValue
                            let smIdx = (r * groupsPerRow + g) * 2
                            scaleMins[smIdx] = scale16.bitPattern
                            scaleMins[smIdx + 1] = min16.bitPattern
                            let invScale = effScale > 0 ? (1.0 / effScale) : 0
                            let qBase = qRowOff + g * 16
                            for i in 0..<16 {
                                let s0 = roundf((src[base + 2 * i] - effMin) * invScale)
                                let s1 = roundf((src[base + 2 * i + 1] - effMin) * invScale)
                                guard s0.isFinite, s1.isFinite else {
                                    throw VoiceIsolatorError.invalidFormat("Non-finite scaled weight during Q4 quantization")
                                }
                                let q0 = UInt8(max(0.0, min(15.0, s0)))
                                let q1 = UInt8(max(0.0, min(15.0, s1)))
                                qData[qBase + i] = q0 | (q1 << 4)
                            }
                        }
                    }
                }
                align64()
                let wOff = data.count
                qData.withUnsafeBytes { data.append(contentsOf: $0) }
                let wBytes = data.count - wOff
                align64()
                let sOff = data.count
                scaleMins.withUnsafeBytes { data.append(contentsOf: $0) }
                return PackedTensorRef(
                    offset: wOff, byteCount: wBytes,
                    format: .q4, rows: N, cols: K, scalesOffset: sOff
                )
            }
        }
    }

    public static func convert(ggufURL: URL, to outputURL: URL, precision: WeightPrecision) throws -> PackedWeightManifest {
        let reader = try GGUFReader(url: ggufURL)
        let config = try reader.decodeConfig()
        let layout = try ManifestValidator.validateConfig(config)
        let width = config.width
        let bands = layout.bandCount
        let mambaInner = config.mambaInner
        let mambaState = config.mambaState
        let mambaConv = config.mambaConv
        let dtRank = config.dtRank

        let defaultMatFormat: MatrixStorageFormat
        let ffnDecFormat: MatrixStorageFormat
        switch precision {
        case .fp16:
            defaultMatFormat = .fp16
            ffnDecFormat = .fp16
        case .q8:
            defaultMatFormat = .q8
            ffnDecFormat = .q8
        case .q4:
            defaultMatFormat = .q4
            ffnDecFormat = .q4
        case .mixed:
            defaultMatFormat = .q8
            ffnDecFormat = .q4
        }

        let estimatedBytes: Int
        switch precision {
        case .fp16: estimatedBytes = 128 * 1024 * 1024
        case .q8: estimatedBytes = 72 * 1024 * 1024
        case .mixed: estimatedBytes = 56 * 1024 * 1024
        case .q4: estimatedBytes = 44 * 1024 * 1024
        }
        let blob = BlobBuilder(capacity: estimatedBytes)

        // 1. Encoder
        var encNormW: [Float] = []
        var encNormB: [Float] = []
        var encWeightAll: [Float] = []
        var encBandBiasBase = [Float](repeating: 0, count: bands * width)
        var bandMetaData = Data(capacity: bands * 16)
        encNormW.reserveCapacity(layout.totalBins * 2)
        encNormB.reserveCapacity(layout.totalBins * 2)
        encWeightAll.reserveCapacity(layout.totalBins * 2 * width)

        let bandEmbedding = try reader.readF32("band_embedding", expectedCount: bands * width)
        var weightElemOffset = 0
        for b in 0..<bands {
            let (binStart, binEnd) = layout.edges[b]
            let binCount = binEnd - binStart
            let nIn = 2 * binCount
            let lnW = try reader.readF32("encoders.\(b).0.weight", expectedCount: nIn)
            let lnB = try reader.readF32("encoders.\(b).0.bias", expectedCount: nIn)
            let linW = try reader.readF32("encoders.\(b).1.weight", expectedCount: width * nIn)
            let linB = try reader.readF32("encoders.\(b).1.bias", expectedCount: width)
            encNormW.append(contentsOf: lnW)
            encNormB.append(contentsOf: lnB)
            encWeightAll.append(contentsOf: linW)
            for o in 0..<width {
                encBandBiasBase[b * width + o] = linB[o] + bandEmbedding[b * width + o]
            }
            var meta = SIMD4<UInt32>(
                UInt32(binStart),
                UInt32(binCount),
                UInt32(layout.encoderInputOffsets[b]),
                UInt32(weightElemOffset)
            )
            withUnsafeBytes(of: &meta) { bandMetaData.append(contentsOf: $0) }
            weightElemOffset += width * nIn
        }

        let choicesCount = max(1, config.lookaheadChoices.count)
        var encBiasLookahead = [Float](repeating: 0, count: choicesCount * bands * width)
        if config.lookaheadChoices.isEmpty {
            encBiasLookahead = encBandBiasBase
        } else {
            let laEmb = try reader.readF32("lookahead_embedding.weight", expectedCount: choicesCount * width)
            for c in 0..<choicesCount {
                for b in 0..<bands {
                    for o in 0..<width {
                        encBiasLookahead[(c * bands + b) * width + o] =
                            encBandBiasBase[b * width + o] + laEmb[c * width + o]
                    }
                }
            }
        }

        let encNormWRef = try blob.appendF32(encNormW, rows: encNormW.count)
        let encNormBRef = try blob.appendF32(encNormB, rows: encNormB.count)
        let encWeightRef = try blob.appendFP16(encWeightAll, rows: encWeightAll.count, cols: 1)
        let encBiasRef = try blob.appendF32(encBiasLookahead, rows: choicesCount * bands, cols: width)
        let encMetaRef = blob.appendRaw(bandMetaData, rows: bands, cols: 4)

        // Helper for Mamba1 (v3: convW [4, inner] F32, dtW [dtRank, inner] FP16, negExpA [state, inner] F32 — 100% coalesced across channels!)
        func packMamba1(prefix: String) throws -> Mamba1PackedRefs {
            let inProj = try reader.readF32("\(prefix).in_proj.weight", expectedCount: 2 * mambaInner * width)
            let convW = try reader.readF32("\(prefix).conv1d.weight", expectedCount: mambaInner * mambaConv)
            var convWT = [Float](repeating: 0, count: mambaConv * mambaInner)
            for c in 0..<mambaInner {
                for k in 0..<mambaConv {
                    convWT[k * mambaInner + c] = convW[c * mambaConv + k]
                }
            }
            let convB = try reader.readF32("\(prefix).conv1d.bias", expectedCount: mambaInner)
            let xProj = try reader.readF32("\(prefix).x_proj.weight", expectedCount: (dtRank + 2 * mambaState) * mambaInner)
            let dtW = try reader.readF32("\(prefix).dt_proj.weight", expectedCount: mambaInner * dtRank)
            let dtB = try reader.readF32("\(prefix).dt_proj.bias", expectedCount: mambaInner)
            let aLog = try reader.readF32("\(prefix).A_log", expectedCount: mambaInner * mambaState)
            var negExpAT = [Float](repeating: 0, count: mambaState * mambaInner)
            for c in 0..<mambaInner {
                for n in 0..<mambaState {
                    let negExp = -expf(aLog[c * mambaState + n])
                    guard negExp.isFinite else {
                        throw VoiceIsolatorError.invalidFormat("Non-finite -exp(A_log) for \(prefix).A_log")
                    }
                    negExpAT[n * mambaInner + c] = negExp
                }
            }
            let dSkip = try reader.readF32("\(prefix).D", expectedCount: mambaInner)
            let outProj = try reader.readF32("\(prefix).out_proj.weight", expectedCount: width * mambaInner)
            return Mamba1PackedRefs(
                inProj: try blob.appendMatrix(inProj, rows: 2 * mambaInner, cols: width, format: defaultMatFormat, transposeForGemm: true),
                convW: try blob.appendF32(convWT, rows: mambaConv, cols: mambaInner),
                convB: try blob.appendF32(convB, rows: mambaInner),
                xProj: try blob.appendMatrix(xProj, rows: dtRank + 2 * mambaState, cols: mambaInner, format: .fp16, transposeForGemm: true),
                dtW: try blob.appendMatrix(dtW, rows: mambaInner, cols: dtRank, format: .fp16, transposeForGemm: true),
                dtB: try blob.appendF32(dtB, rows: mambaInner),
                negExpA: try blob.appendF32(negExpAT, rows: mambaState, cols: mambaInner),
                dSkip: try blob.appendF32(dSkip, rows: mambaInner),
                outProj: try blob.appendMatrix(outProj, rows: width, cols: mambaInner, format: defaultMatFormat, transposeForGemm: true)
            )
        }

        // 2. Blocks
        var blockRefs: [BlockPackedRefs] = []
        blockRefs.reserveCapacity(config.blockTypes.count)
        for (i, kind) in config.blockTypes.enumerated() {
            let p = "blocks.\(i)"
            if kind == "transformer" {
                let t = "\(p).time_transformer"
                let b = "\(p).band_transformer"
                let ref = TransformerBlockRefs(
                    timeNorm1W: try blob.appendF32(try reader.readF32("\(t).norm1.weight", expectedCount: width), rows: width),
                    timeNorm1B: try blob.appendF32(try reader.readF32("\(t).norm1.bias", expectedCount: width), rows: width),
                    timeQkvW: try blob.appendMatrix(try reader.readF32("\(t).attn.qkv.weight", expectedCount: 3 * width * width), rows: 3 * width, cols: width, format: defaultMatFormat, transposeForGemm: true),
                    timeQkvB: try blob.appendF32(try reader.readF32("\(t).attn.qkv.bias", expectedCount: 3 * width), rows: 3 * width),
                    timeProjW: try blob.appendMatrix(try reader.readF32("\(t).attn.proj.weight", expectedCount: width * width), rows: width, cols: width, format: defaultMatFormat, transposeForGemm: true),
                    timeProjB: try blob.appendF32(try reader.readF32("\(t).attn.proj.bias", expectedCount: width), rows: width),
                    timeNorm2W: try blob.appendF32(try reader.readF32("\(t).norm2.weight", expectedCount: width), rows: width),
                    timeNorm2B: try blob.appendF32(try reader.readF32("\(t).norm2.bias", expectedCount: width), rows: width),
                    timeFfn1W: try blob.appendMatrix(try reader.readF32("\(t).ffn.0.weight", expectedCount: 4 * width * width), rows: 4 * width, cols: width, format: ffnDecFormat, transposeForGemm: true),
                    timeFfn1B: try blob.appendF32(try reader.readF32("\(t).ffn.0.bias", expectedCount: 4 * width), rows: 4 * width),
                    timeFfn2W: try blob.appendMatrix(try reader.readF32("\(t).ffn.3.weight", expectedCount: width * 4 * width), rows: width, cols: 4 * width, format: ffnDecFormat, transposeForGemm: true),
                    timeFfn2B: try blob.appendF32(try reader.readF32("\(t).ffn.3.bias", expectedCount: width), rows: width),

                    bandNorm1W: try blob.appendF32(try reader.readF32("\(b).norm1.weight", expectedCount: width), rows: width),
                    bandNorm1B: try blob.appendF32(try reader.readF32("\(b).norm1.bias", expectedCount: width), rows: width),
                    bandQkvW: try blob.appendMatrix(try reader.readF32("\(b).self_attn.in_proj_weight", expectedCount: 3 * width * width), rows: 3 * width, cols: width, format: defaultMatFormat, transposeForGemm: true),
                    bandQkvB: try blob.appendF32(try reader.readF32("\(b).self_attn.in_proj_bias", expectedCount: 3 * width), rows: 3 * width),
                    bandProjW: try blob.appendMatrix(try reader.readF32("\(b).self_attn.out_proj.weight", expectedCount: width * width), rows: width, cols: width, format: defaultMatFormat, transposeForGemm: true),
                    bandProjB: try blob.appendF32(try reader.readF32("\(b).self_attn.out_proj.bias", expectedCount: width), rows: width),
                    bandNorm2W: try blob.appendF32(try reader.readF32("\(b).norm2.weight", expectedCount: width), rows: width),
                    bandNorm2B: try blob.appendF32(try reader.readF32("\(b).norm2.bias", expectedCount: width), rows: width),
                    bandFfn1W: try blob.appendMatrix(try reader.readF32("\(b).linear1.weight", expectedCount: 4 * width * width), rows: 4 * width, cols: width, format: ffnDecFormat, transposeForGemm: true),
                    bandFfn1B: try blob.appendF32(try reader.readF32("\(b).linear1.bias", expectedCount: 4 * width), rows: 4 * width),
                    bandFfn2W: try blob.appendMatrix(try reader.readF32("\(b).linear2.weight", expectedCount: width * 4 * width), rows: width, cols: 4 * width, format: ffnDecFormat, transposeForGemm: true),
                    bandFfn2B: try blob.appendF32(try reader.readF32("\(b).linear2.bias", expectedCount: width), rows: width)
                )
                blockRefs.append(.transformer(ref))
            } else if kind == "mamba" {
                let tm = "\(p).time_mamba"
                let fm = "\(p).freq_mamba"
                let ref = MambaBlockRefs(
                    timeFwd: try packMamba1(prefix: "\(tm).forward_blocks"),
                    timeOutputProjW: try blob.appendMatrix(try reader.readF32("\(tm).output_proj.weight", expectedCount: width * width), rows: width, cols: width, format: defaultMatFormat, transposeForGemm: true),
                    timeOutputProjB: try blob.appendF32(try reader.readF32("\(tm).output_proj.bias", expectedCount: width), rows: width),
                    timeNormW: try blob.appendF32(try reader.readF32("\(tm).norm.weight", expectedCount: width), rows: width),
                    timeNormB: try blob.appendF32(try reader.readF32("\(tm).norm.bias", expectedCount: width), rows: width),

                    freqFwd: try packMamba1(prefix: "\(fm).forward_blocks"),
                    freqBwd: try packMamba1(prefix: "\(fm).backward_blocks"),
                    freqOutputProjW: try blob.appendMatrix(try reader.readF32("\(fm).output_proj.weight", expectedCount: width * 2 * width), rows: width, cols: 2 * width, format: defaultMatFormat, transposeForGemm: true),
                    freqOutputProjB: try blob.appendF32(try reader.readF32("\(fm).output_proj.bias", expectedCount: width), rows: width),
                    freqNormW: try blob.appendF32(try reader.readF32("\(fm).norm.weight", expectedCount: width), rows: width),
                    freqNormB: try blob.appendF32(try reader.readF32("\(fm).norm.bias", expectedCount: width), rows: width)
                )
                blockRefs.append(.mamba(ref))
            } else {
                throw VoiceIsolatorError.invalidFormat("Unsupported block type \(kind)")
            }
        }

        // 3. Decoder
        let condW = try reader.readF32("denoise_decoder.condition.weight", expectedCount: 2 * width * 2)
        let condB = try reader.readF32("denoise_decoder.condition.bias", expectedCount: 2 * width)
        var filmScale = [Float](repeating: 0, count: width)
        var filmShift = [Float](repeating: 0, count: width)
        for j in 0..<width {
            filmScale[j] = 1.0 + condW[j * 2] + condB[j]
            filmShift[j] = condW[(width + j) * 2] + condB[width + j]
        }

        var decNormW: [Float] = []
        var decNormB: [Float] = []
        var decHiddenW: [Float] = []
        var decHiddenB: [Float] = []
        var decOutW: [Float] = []
        var decOutB: [Float] = []
        decNormW.reserveCapacity(bands * width)
        decNormB.reserveCapacity(bands * width)
        decHiddenW.reserveCapacity(bands * width * width)
        decHiddenB.reserveCapacity(bands * width)
        decOutW.reserveCapacity(4 * layout.totalBins * width)
        decOutB.reserveCapacity(4 * layout.totalBins)

        for b in 0..<bands {
            let (binStart, binEnd) = layout.edges[b]
            let nOut = 4 * (binEnd - binStart)
            let hp = "denoise_decoder.heads.\(b)"
            decNormW.append(contentsOf: try reader.readF32("\(hp).0.weight", expectedCount: width))
            decNormB.append(contentsOf: try reader.readF32("\(hp).0.bias", expectedCount: width))
            decHiddenW.append(contentsOf: try reader.readF32("\(hp).1.weight", expectedCount: width * width))
            decHiddenB.append(contentsOf: try reader.readF32("\(hp).1.bias", expectedCount: width))
            decOutW.append(contentsOf: try reader.readF32("\(hp).3.weight", expectedCount: nOut * width))
            decOutB.append(contentsOf: try reader.readF32("\(hp).3.bias", expectedCount: nOut))
        }

        // Keep decoder final projection in FP16 for FP16/mixed/Q8, or Q8 for Q4, to keep waveform noise floor spotless.
        let decOutFormat: MatrixStorageFormat = (precision == .fp16) ? .fp16 : (precision == .q4 ? .q8 : defaultMatFormat)

        let manifest = PackedWeightManifest(
            version: 3,
            precision: precision.label,
            config: config,
            blobByteCount: 0, // filled below
            encNormW: encNormWRef,
            encNormB: encNormBRef,
            encWeight: encWeightRef,
            encBiasLookahead: encBiasRef,
            encBandMeta: encMetaRef,
            blocks: blockRefs,
            decFilmScale: try blob.appendF32(filmScale, rows: width),
            decFilmShift: try blob.appendF32(filmShift, rows: width),
            decNormW: try blob.appendF32(decNormW, rows: bands, cols: width),
            decNormB: try blob.appendF32(decNormB, rows: bands, cols: width),
            decHiddenW: try blob.appendMatrix(decHiddenW, rows: bands * width, cols: width, format: ffnDecFormat),
            decHiddenB: try blob.appendF32(decHiddenB, rows: bands, cols: width),
            decOutW: try blob.appendMatrix(decOutW, rows: 4 * layout.totalBins, cols: width, format: decOutFormat),
            decOutB: try blob.appendF32(decOutB, rows: 4 * layout.totalBins),
            decChannelBands: blob.appendRaw(Data(layout.decoderChannelBands), rows: 4 * layout.totalBins)
        )

        // Pad blob to page size for clean mmap bytesNoCopy
        let pageMask = headerAlignment - 1
        let rem = blob.data.count & pageMask
        if rem != 0 {
            blob.data.append(Data(count: headerAlignment - rem))
        }

        let finalManifest = PackedWeightManifest(
            version: manifest.version,
            precision: manifest.precision,
            config: manifest.config,
            blobByteCount: blob.data.count,
            encNormW: manifest.encNormW,
            encNormB: manifest.encNormB,
            encWeight: manifest.encWeight,
            encBiasLookahead: manifest.encBiasLookahead,
            encBandMeta: manifest.encBandMeta,
            blocks: manifest.blocks,
            decFilmScale: manifest.decFilmScale,
            decFilmShift: manifest.decFilmShift,
            decNormW: manifest.decNormW,
            decNormB: manifest.decNormB,
            decHiddenW: manifest.decHiddenW,
            decHiddenB: manifest.decHiddenB,
            decOutW: manifest.decOutW,
            decOutB: manifest.decOutB,
            decChannelBands: manifest.decChannelBands
        )

        let manifestJSON = try JSONEncoder().encode(finalManifest)
        let headerSize = 4 + 8 + manifestJSON.count // magic(4) + jsonLen(4) + blobOffset(4) + json
        let blobOffset = ((headerSize + pageMask) / headerAlignment) * headerAlignment
        guard let jsonLenU32 = UInt32(exactly: manifestJSON.count),
              let blobOffU32 = UInt32(exactly: blobOffset) else {
            throw VoiceIsolatorError.invalidFormat("WVI header exceeds 32-bit offset limit")
        }

        var fileData = Data(capacity: blobOffset + blob.data.count)
        fileData.append(magic)
        var jsonLenLE = jsonLenU32.littleEndian
        var blobOffLE = blobOffU32.littleEndian
        withUnsafeBytes(of: &jsonLenLE) { fileData.append(contentsOf: $0) }
        withUnsafeBytes(of: &blobOffLE) { fileData.append(contentsOf: $0) }
        fileData.append(manifestJSON)
        if fileData.count < blobOffset {
            fileData.append(Data(count: blobOffset - fileData.count))
        }
        fileData.append(blob.data)

        try fileData.write(to: outputURL, options: .atomic)
        return finalManifest
    }

    /// Load a `.wvi` file directly into a single Metal buffer using zero-copy mmap (`makeBuffer(bytesNoCopy:)`),
    /// or copied shared buffer when `mmapNoCopy == false`.
    public static func load(
        url: URL,
        device: MTLDevice,
        mmapNoCopy: Bool = true
    ) throws -> (manifest: PackedWeightManifest, buffer: MTLBuffer, backingHandle: AnyObject?) {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else {
            throw VoiceIsolatorError.invalidFormat("Cannot open \(url.path): errno \(errno)")
        }
        var st = stat()
        guard fstat(fd, &st) == 0 else {
            close(fd)
            throw VoiceIsolatorError.invalidFormat("fstat failed for \(url.path)")
        }
        let fileSize = Int(st.st_size)
        guard fileSize >= 16 else {
            close(fd)
            throw VoiceIsolatorError.invalidFormat("File too small: \(url.path)")
        }
        let mapped = mmap(nil, fileSize, PROT_READ, MAP_PRIVATE, fd, 0)
        close(fd)
        guard mapped != MAP_FAILED, let basePtr = mapped else {
            throw VoiceIsolatorError.invalidFormat("mmap failed for \(url.path): errno \(errno)")
        }

        let holder = MmapHolder(pointer: basePtr, length: fileSize)
        return try withExtendedLifetime(holder) {
            let raw = UnsafeRawBufferPointer(start: basePtr, count: fileSize)
            guard Data(raw[0..<4]) == magic else {
                throw VoiceIsolatorError.invalidFormat("Invalid WVI magic")
            }
            let jsonLen = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self)))
            let blobOffset = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
            let (jsonEnd, jsonOverflow) = 12.addingReportingOverflow(jsonLen)
            guard !jsonOverflow, jsonEnd <= blobOffset, blobOffset <= fileSize else {
                throw VoiceIsolatorError.invalidFormat("Corrupt WVI header")
            }
            let jsonData = Data(bytesNoCopy: basePtr.advanced(by: 12), count: jsonLen, deallocator: .none)
            let manifest = try JSONDecoder().decode(PackedWeightManifest.self, from: jsonData)
            guard manifest.blobByteCount > 0 else {
                throw VoiceIsolatorError.invalidFormat("Invalid WVI blob size \(manifest.blobByteCount)")
            }
            let (blobEnd, blobOverflow) = blobOffset.addingReportingOverflow(manifest.blobByteCount)
            guard !blobOverflow, blobEnd <= fileSize else {
                throw VoiceIsolatorError.invalidFormat("Truncated WVI blob")
            }

            let blobPtr = basePtr.advanced(by: blobOffset)
            let blobSlice = UnsafeRawBufferPointer(start: blobPtr, count: manifest.blobByteCount)
            try ManifestValidator.validateManifest(manifest, blob: blobSlice)

            if mmapNoCopy {
                let pageMask = Int(getpagesize()) - 1
                if (Int(bitPattern: blobPtr) & pageMask) == 0 && (manifest.blobByteCount & pageMask) == 0 {
                    if let buf = device.makeBuffer(
                        bytesNoCopy: blobPtr,
                        length: manifest.blobByteCount,
                        options: .storageModeShared,
                        deallocator: { _, _ in _ = holder }
                    ) {
                        return (manifest, buf, holder)
                    }
                }
            }

            guard let buf = device.makeBuffer(
                bytes: blobPtr,
                length: manifest.blobByteCount,
                options: .storageModeShared
            ) else {
                throw VoiceIsolatorError.metalUnavailable("Failed to allocate weight MTLBuffer")
            }
            return (manifest, buf, nil)
        }
    }
}

/// Owns a read-only mmap for a no-copy Metal buffer. Pointer and length are immutable; deinit alone calls munmap.
/// `@unchecked Sendable` permits retention and release on Metal's callback thread. The model retains the backing
/// handle, and the buffer deallocator captures it too, so the mapping remains valid until both owners release it.
private final class MmapHolder: @unchecked Sendable {
    let pointer: UnsafeMutableRawPointer
    let length: Int

    init(pointer: UnsafeMutableRawPointer, length: Int) {
        self.pointer = pointer
        self.length = length
    }

    deinit {
        munmap(pointer, length)
    }
}

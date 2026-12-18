import Foundation
import Metal

// -----------------------------------------------------------------------------
// GPU Parameter structs matching MSL layouts
// -----------------------------------------------------------------------------

private struct EncoderParamsGPU {
    var T: UInt32
    var totalBins: UInt32
    var bands: UInt32
    var width: UInt32
    var lookaheadIndex: UInt32
}

private struct LayerNormParamsGPU {
    var M: UInt32
    var reserved: UInt32
}

private struct GemmParamsGPU {
    var M: UInt32
    var N: UInt32
    var K: UInt32
    var outStride: UInt32
    var outColOffset: UInt32
    var flags: UInt32
}

private struct TimeAttnParamsGPU {
    var T: UInt32
    var frameOffset: UInt32
    var count: UInt32
    var startPos: UInt32
    var windowFrames: UInt32
    var capMask: UInt32
    var bands: UInt32
    var heads: UInt32
    var exclusive: UInt32
}

private struct BandAttnParamsGPU {
    var T: UInt32
    var bands: UInt32
    var heads: UInt32
}

private struct MambaParamsGPU {
    var T: UInt32
    var bands: UInt32
    var inner: UInt32
    var direction: UInt32
    var isTime: UInt32
}

private struct DecoderParamsGPU {
    var T: UInt32
    var bands: UInt32
    var width: UInt32
    var channels: UInt32
}

/// Per-stream lightweight I/O runner (~0.19 MiB); intermediate GPU scratch is shared on `VoiceIsolatorModel`.
final class VoiceIsolatorMetalRunner {
    let model: VoiceIsolatorModel
    let queue: MTLCommandQueue
    let maxBlockFrames: Int

    let spectrumBuf: MTLBuffer   // F32 [T, bins*2] (per-stream CPU->GPU STFT input)
    let rawOutBuf: MTLBuffer     // F32 [T, bins*4] (per-stream GPU->CPU decoder output)
    private var ropeScratch: [Float]

    init(model: VoiceIsolatorModel, maxBlockFrames: Int) throws {
        self.model = model
        self.queue = model.sharedQueue
        self.maxBlockFrames = maxBlockFrames

        let bins = model.config.bins
        let dev = model.device

        func makeShared(_ bytes: Int) throws -> MTLBuffer {
            guard let b = dev.makeBuffer(length: max(64, bytes), options: .storageModeShared) else {
                throw VoiceIsolatorError.metalUnavailable("Failed to allocate I/O buffer (\(bytes) bytes)")
            }
            return b
        }

        self.spectrumBuf = try makeShared(maxBlockFrames * bins * 2 * 4)
        self.rawOutBuf = try makeShared(maxBlockFrames * bins * 4 * 4)
        self.ropeScratch = [Float](repeating: 0, count: 8 * model.config.headDim)
    }

    deinit {
        spectrumBuf.setPurgeableState(.empty)
        rawOutBuf.setPurgeableState(.empty)
    }

    var scratchBytes: Int {
        spectrumBuf.length + rawOutBuf.length
    }

    var spectrumPointer: UnsafeMutablePointer<Float> {
        spectrumBuf.contents().bindMemory(to: Float.self, capacity: maxBlockFrames * model.config.bins * 2)
    }

    var rawOutPointer: UnsafePointer<Float> {
        UnsafePointer(rawOutBuf.contents().bindMemory(to: Float.self, capacity: maxBlockFrames * model.config.bins * 4))
    }

    private func encodeGemm(
        enc: MTLComputeCommandEncoder,
        input: MTLBuffer,
        inputFP16: Bool,
        weight: PackedTensorRef,
        bias: PackedTensorRef?,
        residual: MTLBuffer?,
        output: MTLBuffer,
        outputFP16: Bool,
        M: Int,
        outStride: Int? = nil,
        outColOffset: Int = 0,
        applyGelu: Bool = false
    ) throws {
        let N = weight.rows
        let K = weight.cols
        var flags: UInt32 = 0
        if bias != nil { flags |= 1 }
        if residual != nil { flags |= 2 }
        if applyGelu { flags |= 4 }

        var params = GemmParamsGPU(
            M: UInt32(M),
            N: UInt32(N),
            K: UInt32(K),
            outStride: UInt32(outStride ?? N),
            outColOffset: UInt32(outColOffset),
            flags: flags
        )

        let wb = model.weightBuffer

        // Dedicated high-occupancy 16x32 kernel for narrow N=64 Mamba xProj
        if weight.format == .fp16 && N == 64 && inputFP16 && !outputFP16 && bias == nil && residual == nil && !applyGelu && outColOffset == 0 {
            enc.setComputePipelineState(model.gemm16N32FP16)
            enc.setBuffer(input, offset: 0, index: 0)
            enc.setBuffer(wb, offset: weight.offset, index: 1)
            enc.setBuffer(output, offset: 0, index: 2)
            enc.setBytes(&params, length: MemoryLayout<GemmParamsGPU>.stride, index: 3)
            enc.dispatchThreadgroups(
                MTLSize(width: (N + 31) / 32, height: (M + 15) / 16, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1)
            )
            return
        }

        let set = try model.gemm32Set(for: weight.format)
        let pipeline = try set.pipeline(inputFP16: inputFP16, outputFP16: outputFP16)
        let dummy = output
        switch weight.format {
        case .fp16:
            enc.setComputePipelineState(pipeline)
            enc.setBuffer(input, offset: 0, index: 0)
            enc.setBuffer(wb, offset: weight.offset, index: 1)
            enc.setBuffer(bias != nil ? wb : dummy, offset: bias?.offset ?? 0, index: 2)
            enc.setBuffer(residual ?? dummy, offset: 0, index: 3)
            enc.setBuffer(output, offset: 0, index: 4)
            enc.setBytes(&params, length: MemoryLayout<GemmParamsGPU>.stride, index: 5)
        case .q8, .q4:
            enc.setComputePipelineState(pipeline)
            enc.setBuffer(input, offset: 0, index: 0)
            enc.setBuffer(wb, offset: weight.offset, index: 1)
            enc.setBuffer(wb, offset: weight.scalesOffset, index: 2)
            enc.setBuffer(bias != nil ? wb : dummy, offset: bias?.offset ?? 0, index: 3)
            enc.setBuffer(residual ?? dummy, offset: 0, index: 4)
            enc.setBuffer(output, offset: 0, index: 5)
            enc.setBytes(&params, length: MemoryLayout<GemmParamsGPU>.stride, index: 6)
        case .f32:
            throw VoiceIsolatorError.invalidFormat("Unexpected F32 weight in main GEMM")
        }

        enc.dispatchThreadgroups(
            MTLSize(width: (N + 63) / 64, height: (M + 31) / 32, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 128, height: 1, depth: 1)
        )
    }

    private func encodeLayerNormF32ToF16(
        enc: MTLComputeCommandEncoder,
        input: MTLBuffer,
        weight: PackedTensorRef,
        bias: PackedTensorRef,
        output: MTLBuffer,
        M: Int
    ) {
        var params = LayerNormParamsGPU(M: UInt32(M), reserved: 0)
        enc.setComputePipelineState(model.layerNormF32ToF16)
        enc.setBuffer(input, offset: 0, index: 0)
        enc.setBuffer(model.weightBuffer, offset: weight.offset, index: 1)
        enc.setBuffer(model.weightBuffer, offset: bias.offset, index: 2)
        enc.setBuffer(output, offset: 0, index: 3)
        enc.setBytes(&params, length: MemoryLayout<LayerNormParamsGPU>.stride, index: 4)
        enc.dispatchThreadgroups(
            MTLSize(width: (M + 3) / 4, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 128, height: 1, depth: 1)
        )
    }

    private func encodeLayerNormF16ResF32(
        enc: MTLComputeCommandEncoder,
        input: MTLBuffer,
        weight: PackedTensorRef,
        bias: PackedTensorRef,
        residual: MTLBuffer,
        output: MTLBuffer,
        M: Int
    ) {
        var params = LayerNormParamsGPU(M: UInt32(M), reserved: 0)
        enc.setComputePipelineState(model.layerNormF16ResF32)
        enc.setBuffer(input, offset: 0, index: 0)
        enc.setBuffer(model.weightBuffer, offset: weight.offset, index: 1)
        enc.setBuffer(model.weightBuffer, offset: bias.offset, index: 2)
        enc.setBuffer(residual, offset: 0, index: 3)
        enc.setBuffer(output, offset: 0, index: 4)
        enc.setBytes(&params, length: MemoryLayout<LayerNormParamsGPU>.stride, index: 5)
        enc.dispatchThreadgroups(
            MTLSize(width: (M + 3) / 4, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 128, height: 1, depth: 1)
        )
    }

    private func fillRopeCS(startPos: Int, count: Int) {
        let halfHead = model.config.headDim / 2
        let twoPi = 2.0 * Double.pi
        for f in 0..<count {
            let pos = Double(startPos + f)
            let base = f * (2 * halfHead)
            for i in 0..<halfHead {
                let angle = (pos * model.ropeInvFreqs[i]).truncatingRemainder(dividingBy: twoPi)
                ropeScratch[base + i] = Float(cos(angle))
                ropeScratch[base + halfHead + i] = Float(sin(angle))
            }
        }
    }

    private func encodeTimeAttention(
        enc: MTLComputeCommandEncoder,
        kvCache: PagedLayerKVCache,
        lane: VoiceIsolatorLaneState,
        frames: Int,
        scratch: SharedScratchBuffers
    ) throws {
        let bands = model.layout.bandCount
        let heads = model.config.numHeads
        let pipeline = try model.timeAttnPipeline(for: lane.kvPrecision)
        if !kvCache.activeResources.isEmpty {
            enc.useResources(kvCache.activeResources, usage: [.read, .write])
        }
        enc.setComputePipelineState(pipeline)
        var fOff = 0
        while fOff < frames {
            let chunk = min(8, frames - fOff)
            fillRopeCS(startPos: lane.framePos + fOff, count: chunk)
            var taParams = TimeAttnParamsGPU(
                T: UInt32(frames),
                frameOffset: UInt32(fOff),
                count: UInt32(chunk),
                startPos: UInt32(lane.framePos + fOff),
                windowFrames: UInt32(lane.windowFrames),
                capMask: UInt32(lane.capacity - 1),
                bands: UInt32(bands),
                heads: UInt32(heads),
                exclusive: model.config.exclusiveTime ? 1 : 0
            )
            enc.setBuffer(scratch.wideBufA, offset: 0, index: 0)
            enc.setBuffer(kvCache.pageTableBuffer, offset: 0, index: 1)
            ropeScratch.withUnsafeBytes { raw in
                enc.setBytes(raw.baseAddress!, length: chunk * model.config.headDim * 4, index: 2)
            }
            enc.setBuffer(scratch.wideBufB, offset: 0, index: 3)
            enc.setBytes(&taParams, length: MemoryLayout<TimeAttnParamsGPU>.stride, index: 4)
            enc.dispatchThreadgroups(
                MTLSize(width: bands * heads, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1)
            )
            fOff += chunk
        }
    }

    private func encodeMamba1(
        input: MTLBuffer,
        weights: Mamba1PackedRefs,
        convState: MTLBuffer?,
        ssmState: MTLBuffer?,
        outputBuf: MTLBuffer,
        outStride: Int,
        outColOffset: Int,
        T: Int,
        isTime: Bool,
        direction: Int,
        scratch: SharedScratchBuffers,
        stage: (_ key: String, _ encode: (MTLComputeCommandEncoder) throws -> Void) throws -> Void
    ) throws {
        let bands = model.layout.bandCount
        let M = bands * T
        let inner = model.config.mambaInner
        let wb = model.weightBuffer
        let numSeqs = isTime ? bands : T

        try stage("7_mamba_gemm") { enc in
            try encodeGemm(
                enc: enc, input: input, inputFP16: false, weight: weights.inProj,
                bias: nil, residual: nil, output: scratch.wideBufA, outputFP16: true, M: M
            )
        }

        try stage("8_mamba_conv") { enc in
            var mParams = MambaParamsGPU(
                T: UInt32(T),
                bands: UInt32(bands),
                inner: UInt32(inner),
                direction: UInt32(direction),
                isTime: isTime ? 1 : 0
            )
            enc.setComputePipelineState(model.mambaConvSilu)
            enc.setBuffer(scratch.wideBufA, offset: 0, index: 0)
            enc.setBuffer(wb, offset: weights.convW.offset, index: 1)
            enc.setBuffer(wb, offset: weights.convB.offset, index: 2)
            enc.setBuffer(convState ?? scratch.normBuf, offset: 0, index: 3)
            enc.setBuffer(scratch.wideBufB, offset: 0, index: 4)
            enc.setBytes(&mParams, length: MemoryLayout<MambaParamsGPU>.stride, index: 5)
            enc.dispatchThreads(
                MTLSize(width: inner, height: numSeqs, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1)
            )
        }

        try stage("7_mamba_gemm") { enc in
            try encodeGemm(
                enc: enc, input: scratch.wideBufB, inputFP16: true, weight: weights.xProj,
                bias: nil, residual: nil, output: scratch.xProjBuf, outputFP16: false, M: M
            )
        }

        try stage(isTime ? "9a_mamba_tscan" : "9b_mamba_fscan") { enc in
            var mParams = MambaParamsGPU(
                T: UInt32(T),
                bands: UInt32(bands),
                inner: UInt32(inner),
                direction: UInt32(direction),
                isTime: isTime ? 1 : 0
            )
            enc.setComputePipelineState(model.mambaFusedScan)
            enc.setBuffer(scratch.wideBufB, offset: 0, index: 0) // in-place u -> y!
            enc.setBuffer(scratch.wideBufA, offset: 0, index: 1)
            enc.setBuffer(scratch.xProjBuf, offset: 0, index: 2)
            enc.setBuffer(wb, offset: weights.dtW.offset, index: 3)
            enc.setBuffer(wb, offset: weights.dtB.offset, index: 4)
            enc.setBuffer(wb, offset: weights.negExpA.offset, index: 5)
            enc.setBuffer(wb, offset: weights.dSkip.offset, index: 6)
            enc.setBuffer(ssmState ?? scratch.xProjBuf, offset: 0, index: 7)
            enc.setBytes(&mParams, length: MemoryLayout<MambaParamsGPU>.stride, index: 8)
            enc.dispatchThreadgroups(
                MTLSize(width: inner / 64, height: numSeqs, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1)
            )
        }

        try stage("7_mamba_gemm") { enc in
            try encodeGemm(
                enc: enc,
                input: scratch.wideBufB,
                inputFP16: true,
                weight: weights.outProj,
                bias: nil,
                residual: input,
                output: outputBuf,
                outputFP16: true,
                M: M,
                outStride: outStride,
                outColOffset: outColOffset
            )
        }
    }

    /// Single source of truth for encoding Encoder -> 7 Dual-Path Blocks -> Band Decoder.
    /// Used both by `run` (single command buffer) and `profileGPU` (per-stage timing).
    private func encodeModelGraph(
        frames: Int,
        lookaheadIndex: Int,
        lane: VoiceIsolatorLaneState,
        scratch: SharedScratchBuffers,
        stage: (_ key: String, _ encode: (MTLComputeCommandEncoder) throws -> Void) throws -> Void
    ) throws {
        let m = model.manifest
        let wb = model.weightBuffer
        let bands = model.layout.bandCount
        let width = model.config.width
        let heads = model.config.numHeads
        let bins = model.config.bins
        let M = bands * frames

        // 1. Encoder
        try stage("1_encoder") { enc in
            var encParams = EncoderParamsGPU(
                T: UInt32(frames),
                totalBins: UInt32(bins),
                bands: UInt32(bands),
                width: UInt32(width),
                lookaheadIndex: UInt32(lookaheadIndex)
            )
            enc.setComputePipelineState(model.encoderLayerNorm)
            enc.setBuffer(spectrumBuf, offset: 0, index: 0)
            enc.setBuffer(wb, offset: m.encNormW.offset, index: 1)
            enc.setBuffer(wb, offset: m.encNormB.offset, index: 2)
            enc.setBuffer(wb, offset: m.encBandMeta.offset, index: 3)
            enc.setBuffer(scratch.encNormedBuf, offset: 0, index: 4)
            enc.setBytes(&encParams, length: MemoryLayout<EncoderParamsGPU>.stride, index: 5)
            enc.dispatchThreadgroups(
                MTLSize(width: bands, height: frames, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1)
            )

            enc.setComputePipelineState(model.encoderLinear)
            enc.setBuffer(scratch.encNormedBuf, offset: 0, index: 0)
            enc.setBuffer(wb, offset: m.encWeight.offset, index: 1)
            enc.setBuffer(wb, offset: m.encBiasLookahead.offset, index: 2)
            enc.setBuffer(wb, offset: m.encBandMeta.offset, index: 3)
            enc.setBuffer(scratch.xBuf, offset: 0, index: 4)
            enc.setBytes(&encParams, length: MemoryLayout<EncoderParamsGPU>.stride, index: 5)
            enc.dispatchThreadgroups(
                MTLSize(width: bands, height: frames, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1)
            )
        }

        // 2. Dual-Path Blocks
        var attnIdx = 0
        var mambaIdx = 0
        for block in m.blocks {
            switch block {
            case .transformer(let tb):
                try stage("2_layernorm") { enc in
                    encodeLayerNormF32ToF16(enc: enc, input: scratch.xBuf, weight: tb.timeNorm1W, bias: tb.timeNorm1B, output: scratch.normBuf, M: M)
                }
                try stage("3_tr_qkv_proj") { enc in
                    try encodeGemm(enc: enc, input: scratch.normBuf, inputFP16: true, weight: tb.timeQkvW, bias: tb.timeQkvB, residual: nil, output: scratch.wideBufA, outputFP16: true, M: M)
                }
                let kvCache = lane.kvCaches[attnIdx]
                attnIdx += 1
                try stage("4_time_attn") { enc in
                    try encodeTimeAttention(enc: enc, kvCache: kvCache, lane: lane, frames: frames, scratch: scratch)
                }
                try stage("3_tr_qkv_proj") { enc in
                    try encodeGemm(enc: enc, input: scratch.wideBufB, inputFP16: true, weight: tb.timeProjW, bias: tb.timeProjB, residual: scratch.xBuf, output: scratch.xBuf, outputFP16: false, M: M)
                }
                try stage("2_layernorm") { enc in
                    encodeLayerNormF32ToF16(enc: enc, input: scratch.xBuf, weight: tb.timeNorm2W, bias: tb.timeNorm2B, output: scratch.normBuf, M: M)
                }
                try stage("5_tr_ffn") { enc in
                    try encodeGemm(enc: enc, input: scratch.normBuf, inputFP16: true, weight: tb.timeFfn1W, bias: tb.timeFfn1B, residual: nil, output: scratch.wideBufA, outputFP16: true, M: M, applyGelu: true)
                    try encodeGemm(enc: enc, input: scratch.wideBufA, inputFP16: true, weight: tb.timeFfn2W, bias: tb.timeFfn2B, residual: scratch.xBuf, output: scratch.xBuf, outputFP16: false, M: M)
                }

                try stage("2_layernorm") { enc in
                    encodeLayerNormF32ToF16(enc: enc, input: scratch.xBuf, weight: tb.bandNorm1W, bias: tb.bandNorm1B, output: scratch.normBuf, M: M)
                }
                try stage("3_tr_qkv_proj") { enc in
                    try encodeGemm(enc: enc, input: scratch.normBuf, inputFP16: true, weight: tb.bandQkvW, bias: tb.bandQkvB, residual: nil, output: scratch.wideBufA, outputFP16: true, M: M)
                }
                try stage("6_band_attn") { enc in
                    var baParams = BandAttnParamsGPU(T: UInt32(frames), bands: UInt32(bands), heads: UInt32(heads))
                    enc.setComputePipelineState(model.bandAttention)
                    enc.setBuffer(scratch.wideBufA, offset: 0, index: 0)
                    enc.setBuffer(scratch.wideBufB, offset: 0, index: 1)
                    enc.setBytes(&baParams, length: MemoryLayout<BandAttnParamsGPU>.stride, index: 2)
                    enc.dispatchThreadgroups(
                        MTLSize(width: frames, height: heads, depth: 1),
                        threadsPerThreadgroup: MTLSize(width: 192, height: 1, depth: 1)
                    )
                }
                try stage("3_tr_qkv_proj") { enc in
                    try encodeGemm(enc: enc, input: scratch.wideBufB, inputFP16: true, weight: tb.bandProjW, bias: tb.bandProjB, residual: scratch.xBuf, output: scratch.xBuf, outputFP16: false, M: M)
                }
                try stage("2_layernorm") { enc in
                    encodeLayerNormF32ToF16(enc: enc, input: scratch.xBuf, weight: tb.bandNorm2W, bias: tb.bandNorm2B, output: scratch.normBuf, M: M)
                }
                try stage("5_tr_ffn") { enc in
                    try encodeGemm(enc: enc, input: scratch.normBuf, inputFP16: true, weight: tb.bandFfn1W, bias: tb.bandFfn1B, residual: nil, output: scratch.wideBufA, outputFP16: true, M: M, applyGelu: true)
                    try encodeGemm(enc: enc, input: scratch.wideBufA, inputFP16: true, weight: tb.bandFfn2W, bias: tb.bandFfn2B, residual: scratch.xBuf, output: scratch.xBuf, outputFP16: false, M: M)
                }

            case .mamba(let mb):
                try encodeMamba1(
                    input: scratch.xBuf, weights: mb.timeFwd,
                    convState: lane.mambaConvStates[mambaIdx], ssmState: lane.mambaSsmStates[mambaIdx],
                    outputBuf: scratch.normBuf, outStride: width, outColOffset: 0,
                    T: frames, isTime: true, direction: 0, scratch: scratch, stage: stage
                )
                mambaIdx += 1
                try stage("7_mamba_gemm") { enc in
                    try encodeGemm(enc: enc, input: scratch.normBuf, inputFP16: true, weight: mb.timeOutputProjW, bias: mb.timeOutputProjB, residual: nil, output: scratch.wideBufB, outputFP16: true, M: M)
                }
                try stage("2_layernorm") { enc in
                    encodeLayerNormF16ResF32(enc: enc, input: scratch.wideBufB, weight: mb.timeNormW, bias: mb.timeNormB, residual: scratch.xBuf, output: scratch.xBuf, M: M)
                }

                try encodeMamba1(
                    input: scratch.xBuf, weights: mb.freqFwd,
                    convState: nil, ssmState: nil,
                    outputBuf: scratch.joinedBuf, outStride: 2 * width, outColOffset: 0,
                    T: frames, isTime: false, direction: 0, scratch: scratch, stage: stage
                )
                try encodeMamba1(
                    input: scratch.xBuf, weights: mb.freqBwd,
                    convState: nil, ssmState: nil,
                    outputBuf: scratch.joinedBuf, outStride: 2 * width, outColOffset: width,
                    T: frames, isTime: false, direction: 1, scratch: scratch, stage: stage
                )
                try stage("7_mamba_gemm") { enc in
                    try encodeGemm(enc: enc, input: scratch.joinedBuf, inputFP16: true, weight: mb.freqOutputProjW, bias: mb.freqOutputProjB, residual: nil, output: scratch.wideBufB, outputFP16: true, M: M)
                }
                try stage("2_layernorm") { enc in
                    encodeLayerNormF16ResF32(enc: enc, input: scratch.wideBufB, weight: mb.freqNormW, bias: mb.freqNormB, residual: scratch.xBuf, output: scratch.xBuf, M: M)
                }
            }
        }

        // 3. Band Decoder
        let channels = bins * 4
        try stage("10_dec_norm") { enc in
            var decParams = DecoderParamsGPU(T: UInt32(frames), bands: UInt32(bands), width: UInt32(width), channels: UInt32(channels))
            enc.setComputePipelineState(model.decoderFilmNorm)
            enc.setBuffer(scratch.xBuf, offset: 0, index: 0)
            enc.setBuffer(wb, offset: m.decFilmScale.offset, index: 1)
            enc.setBuffer(wb, offset: m.decFilmShift.offset, index: 2)
            enc.setBuffer(wb, offset: m.decNormW.offset, index: 3)
            enc.setBuffer(wb, offset: m.decNormB.offset, index: 4)
            enc.setBuffer(scratch.normBuf, offset: 0, index: 5)
            enc.setBytes(&decParams, length: MemoryLayout<DecoderParamsGPU>.stride, index: 6)
            enc.dispatchThreadgroups(
                MTLSize(width: (M + 3) / 4, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 128, height: 1, depth: 1)
            )
        }

        try stage("11_dec_hidden") { enc in
            var decParams = DecoderParamsGPU(T: UInt32(frames), bands: UInt32(bands), width: UInt32(width), channels: UInt32(channels))
            switch m.decHiddenW.format {
            case .fp16:
                enc.setComputePipelineState(model.decoderHidden)
                enc.setBuffer(scratch.normBuf, offset: 0, index: 0)
                enc.setBuffer(wb, offset: m.decHiddenW.offset, index: 1)
                enc.setBuffer(wb, offset: m.decHiddenB.offset, index: 2)
                enc.setBuffer(scratch.xBuf, offset: 0, index: 3)
                enc.setBytes(&decParams, length: MemoryLayout<DecoderParamsGPU>.stride, index: 4)
            case .q8, .q4:
                enc.setComputePipelineState(model.decoderHidden)
                enc.setBuffer(scratch.normBuf, offset: 0, index: 0)
                enc.setBuffer(wb, offset: m.decHiddenW.offset, index: 1)
                enc.setBuffer(wb, offset: m.decHiddenW.scalesOffset, index: 2)
                enc.setBuffer(wb, offset: m.decHiddenB.offset, index: 3)
                enc.setBuffer(scratch.xBuf, offset: 0, index: 4)
                enc.setBytes(&decParams, length: MemoryLayout<DecoderParamsGPU>.stride, index: 5)
            case .f32:
                throw VoiceIsolatorError.invalidFormat("Unexpected F32 decHiddenW")
            }
            enc.dispatchThreadgroups(
                MTLSize(width: width / 64, height: (frames + 7) / 8, depth: bands),
                threadsPerThreadgroup: MTLSize(width: 128, height: 1, depth: 1)
            )
        }

        try stage("12_dec_out") { enc in
            var decParams = DecoderParamsGPU(T: UInt32(frames), bands: UInt32(bands), width: UInt32(width), channels: UInt32(channels))
            switch m.decOutW.format {
            case .fp16:
                enc.setComputePipelineState(model.decoderOut)
                enc.setBuffer(scratch.xBuf, offset: 0, index: 0)
                enc.setBuffer(wb, offset: m.decOutW.offset, index: 1)
                enc.setBuffer(wb, offset: m.decOutB.offset, index: 2)
                enc.setBuffer(wb, offset: m.decChannelBands.offset, index: 3)
                enc.setBuffer(rawOutBuf, offset: 0, index: 4)
                enc.setBytes(&decParams, length: MemoryLayout<DecoderParamsGPU>.stride, index: 5)
            case .q8:
                enc.setComputePipelineState(model.decoderOut)
                enc.setBuffer(scratch.xBuf, offset: 0, index: 0)
                enc.setBuffer(wb, offset: m.decOutW.offset, index: 1)
                enc.setBuffer(wb, offset: m.decOutW.scalesOffset, index: 2)
                enc.setBuffer(wb, offset: m.decOutB.offset, index: 3)
                enc.setBuffer(wb, offset: m.decChannelBands.offset, index: 4)
                enc.setBuffer(rawOutBuf, offset: 0, index: 5)
                enc.setBytes(&decParams, length: MemoryLayout<DecoderParamsGPU>.stride, index: 6)
            default:
                throw VoiceIsolatorError.invalidFormat("Unexpected decOutW format \(m.decOutW.format)")
            }
            enc.dispatchThreadgroups(
                MTLSize(width: (channels + 3) / 4, height: (frames + 7) / 8, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 128, height: 1, depth: 1)
            )
        }
    }

    /// Execute the entire model (Encoder -> 7 Blocks -> Band Decoder) in ONE command buffer.
    func run(frames: Int, lookaheadIndex: Int, lane: VoiceIsolatorLaneState) throws {
        guard frames > 0 && frames <= maxBlockFrames else {
            throw VoiceIsolatorError.invalidArgument("frames \(frames) outside 1...\(maxBlockFrames)")
        }
        try lane.ensureActiveWindowPages(startPos: lane.framePos, count: frames)

        let cmdError: Error? = try model.withSharedScratch(frames: frames) { scratch in
            try autoreleasepool {
                guard let cmd = queue.makeCommandBuffer(),
                      let enc = cmd.makeComputeCommandEncoder() else {
                    throw VoiceIsolatorError.executionFailed("Could not create Metal command buffer/encoder")
                }
                var ended = false
                defer {
                    if !ended { enc.endEncoding() }
                }
                try encodeModelGraph(frames: frames, lookaheadIndex: lookaheadIndex, lane: lane, scratch: scratch) { _, encode in
                    try encode(enc)
                }
                enc.endEncoding()
                ended = true
                cmd.commit()
                cmd.waitUntilCompleted()
                return cmd.error
            }
        }

        if let err = cmdError {
            throw VoiceIsolatorError.executionFailed("Metal command buffer failed: \(err)")
        }
        lane.framePos += frames
    }

    func profileGPU(frames: Int, lookaheadIndex: Int, lane: VoiceIsolatorLaneState, simulatedFramePos: Int) throws -> [String: Double] {
        guard frames > 0 && frames <= maxBlockFrames else {
            throw VoiceIsolatorError.invalidArgument("frames \(frames) outside 1...\(maxBlockFrames)")
        }
        guard simulatedFramePos >= 0 else {
            throw VoiceIsolatorError.invalidArgument("simulatedFramePos must be >= 0")
        }
        let (endPos, endOv) = simulatedFramePos.addingReportingOverflow(frames)
        guard !endOv, endPos <= VoiceIsolatorLaneState.maxFrameEndPos else {
            throw VoiceIsolatorError.invalidArgument(
                "simulatedFramePos \(simulatedFramePos) with frames \(frames) exceeds supported GPU frame limit"
            )
        }
        try lane.ensureActiveWindowPages(startPos: simulatedFramePos, count: frames)
        lane.framePos = simulatedFramePos
        return try model.withSharedScratch(frames: frames) { scratch in
            var totals: [String: Double] = [:]
            try encodeModelGraph(frames: frames, lookaheadIndex: lookaheadIndex, lane: lane, scratch: scratch) { key, encode in
                try autoreleasepool {
                    guard let cmd = queue.makeCommandBuffer(),
                          let enc = cmd.makeComputeCommandEncoder() else {
                        throw VoiceIsolatorError.executionFailed("Could not create Metal command buffer/encoder")
                    }
                    var ended = false
                    defer {
                        if !ended { enc.endEncoding() }
                    }
                    try encode(enc)
                    enc.endEncoding()
                    ended = true
                    cmd.commit()
                    cmd.waitUntilCompleted()
                    if let err = cmd.error {
                        throw VoiceIsolatorError.executionFailed("Metal command buffer failed during \(key): \(err)")
                    }
                    totals[key, default: 0] += (cmd.gpuEndTime - cmd.gpuStartTime) * 1000.0
                }
            }
            return totals
        }
    }
}

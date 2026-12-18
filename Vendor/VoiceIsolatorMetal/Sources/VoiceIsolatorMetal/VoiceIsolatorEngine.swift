import Foundation
import Metal

/// Holds the 3 specialized FP16/FP32 activation pipeline variants for a GEMM kernel.
struct GemmPipelineSet {
    let f16ToF16: MTLComputePipelineState // kInputFP16=true,  kOutputFP16=true
    let f16ToF32: MTLComputePipelineState // kInputFP16=true,  kOutputFP16=false
    let f32ToF16: MTLComputePipelineState // kInputFP16=false, kOutputFP16=true

    func pipeline(inputFP16: Bool, outputFP16: Bool) throws -> MTLComputePipelineState {
        switch (inputFP16, outputFP16) {
        case (true, true): return f16ToF16
        case (true, false): return f16ToF32
        case (false, true): return f32ToF16
        case (false, false):
            throw VoiceIsolatorError.executionFailed("Unsupported F32->F32 GEMM path")
        }
    }
}

/// Shared Metal model containing packed weights and compiled pipelines.
/// `@unchecked Sendable` invariant: model configuration and weights are immutable; `pipeLock` protects lazy
/// pipeline caches; `scratchLock` protects shared scratch through GPU command completion. Model methods have no
/// executor affinity; each stream confines its mutable processing state to one caller and is not thread-safe.
public final class VoiceIsolatorModel: @unchecked Sendable {
    public let device: MTLDevice
    public let sharedQueue: MTLCommandQueue
    public let manifest: PackedWeightManifest
    public let config: VoiceIsolatorConfig
    public let layout: BandLayout
    public let weightBuffer: MTLBuffer
    // The model retains the optional mmap owner, and Metal's buffer deallocator retains it if the buffer outlives the model.
    let backingHandle: AnyObject?

    // Compiled pipelines (compiled lazily on demand to minimize driver RAM & cold-load time!)
    private let library: MTLLibrary
    private let pipeLock = NSLock()
    let encoderLayerNorm: MTLComputePipelineState
    let encoderLinear: MTLComputePipelineState
    let layerNormF32ToF16: MTLComputePipelineState
    let layerNormF16ResF32: MTLComputePipelineState
    private var _gemm32FP16: GemmPipelineSet?
    private var _gemm32Q8: GemmPipelineSet?
    private var _gemm32Q4: GemmPipelineSet?
    let gemm16N32FP16: MTLComputePipelineState
    private var _timeAttnPipes: [KVCachePrecision: MTLComputePipelineState] = [:]
    let bandAttention: MTLComputePipelineState
    let mambaConvSilu: MTLComputePipelineState
    let mambaFusedScan: MTLComputePipelineState
    let decoderFilmNorm: MTLComputePipelineState
    let decoderHidden: MTLComputePipelineState
    let decoderOut: MTLComputePipelineState
    let ropeInvFreqs: [Double]
    private let scratchLock = NSLock()
    private var sharedScratch: SharedScratchBuffers?

    /// Load a pre-packed `.wvi` v3 model file (supports zero-copy mmap on Apple Silicon).
    public init(wviURL: URL, mmapNoCopy: Bool = true, device: MTLDevice? = nil) throws {
        guard let dev = device ?? MTLCreateSystemDefaultDevice() else {
            throw VoiceIsolatorError.metalUnavailable("No default Metal device")
        }
        guard dev.argumentBuffersSupport == .tier2 else {
            throw VoiceIsolatorError.metalUnavailable("Metal tier-2 argument buffers required for paged KV cache")
        }
        guard let sharedQueue = dev.makeCommandQueue() else {
            throw VoiceIsolatorError.metalUnavailable("Failed to create shared MTLCommandQueue")
        }
        self.device = dev
        self.sharedQueue = sharedQueue
        let loaded = try WeightPacker.load(url: wviURL, device: dev, mmapNoCopy: mmapNoCopy)
        guard loaded.manifest.version == 3 else {
            throw VoiceIsolatorError.invalidFormat("Expected .wvi version 3 (found v\(loaded.manifest.version)); re-run convert")
        }
        self.manifest = loaded.manifest
        self.config = loaded.manifest.config
        self.layout = loaded.manifest.config.makeBandLayout()
        self.weightBuffer = loaded.buffer
        self.backingHandle = loaded.backingHandle

        let options = MTLCompileOptions()
        options.fastMathEnabled = true
        let library: MTLLibrary
        do {
            library = try dev.makeLibrary(source: MetalShaders.source, options: options)
        } catch {
            throw VoiceIsolatorError.shaderCompilation("\(error)")
        }

        self.library = library

        func makePipe(_ name: String) throws -> MTLComputePipelineState {
            guard let fn = library.makeFunction(name: name) else {
                throw VoiceIsolatorError.shaderCompilation("Missing kernel function \(name)")
            }
            do {
                return try dev.makeComputePipelineState(function: fn)
            } catch {
                throw VoiceIsolatorError.shaderCompilation("Failed to compile \(name): \(error)")
            }
        }

        self.encoderLayerNorm = try makePipe("encoder_layernorm")
        self.encoderLinear = try makePipe("encoder_linear")
        self.layerNormF32ToF16 = try makePipe("layer_norm_512_f32_to_f16")
        self.layerNormF16ResF32 = try makePipe("layer_norm_512_f16_res_f32")
        self.gemm16N32FP16 = try makePipe("gemm16_n32_fp16")
        self.bandAttention = try makePipe("band_attention")
        self.mambaConvSilu = try makePipe("mamba_conv_silu")
        self.mambaFusedScan = try makePipe("mamba_fused_scan")
        self.decoderFilmNorm = try makePipe("decoder_film_norm")

        switch loaded.manifest.decHiddenW.format {
        case .fp16: self.decoderHidden = try makePipe("decoder_hidden_fp16")
        case .q8:   self.decoderHidden = try makePipe("decoder_hidden_q8")
        case .q4:   self.decoderHidden = try makePipe("decoder_hidden_q4")
        case .f32:  throw VoiceIsolatorError.invalidFormat("Unsupported F32 decHiddenW")
        }
        switch loaded.manifest.decOutW.format {
        case .fp16: self.decoderOut = try makePipe("decoder_out_fp16")
        case .q8:   self.decoderOut = try makePipe("decoder_out_q8")
        default:    throw VoiceIsolatorError.invalidFormat("Unsupported decOutW format")
        }

        let halfHead = config.headDim / 2
        self.ropeInvFreqs = (0..<halfHead).map { i in
            pow(10000.0, -Double(i) / Double(halfHead))
        }
    }

    private func compileGemmSet(_ name: String) throws -> GemmPipelineSet {
        func build(_ inFP16: Bool, _ outFP16: Bool) throws -> MTLComputePipelineState {
            let constants = MTLFunctionConstantValues()
            var inFlag = inFP16
            var outFlag = outFP16
            constants.setConstantValue(&inFlag, type: .bool, index: 0)
            constants.setConstantValue(&outFlag, type: .bool, index: 1)
            do {
                let fn = try library.makeFunction(name: name, constantValues: constants)
                return try device.makeComputePipelineState(function: fn)
            } catch {
                throw VoiceIsolatorError.shaderCompilation(
                    "Failed to compile \(name) (inFP16=\(inFP16), outFP16=\(outFP16)): \(error)"
                )
            }
        }
        return GemmPipelineSet(
            f16ToF16: try build(true, true),
            f16ToF32: try build(true, false),
            f32ToF16: try build(false, true)
        )
    }

    func gemm32Set(for format: MatrixStorageFormat) throws -> GemmPipelineSet {
        pipeLock.lock()
        defer { pipeLock.unlock() }
        switch format {
        case .fp16:
            if let s = _gemm32FP16 { return s }
            let s = try compileGemmSet("gemm32_fp16")
            _gemm32FP16 = s
            return s
        case .q8:
            if let s = _gemm32Q8 { return s }
            let s = try compileGemmSet("gemm32_q8")
            _gemm32Q8 = s
            return s
        case .q4:
            if let s = _gemm32Q4 { return s }
            let s = try compileGemmSet("gemm32_q4")
            _gemm32Q4 = s
            return s
        case .f32:
            throw VoiceIsolatorError.invalidFormat("Unexpected F32 weight in main GEMM")
        }
    }

    func timeAttnPipeline(for precision: KVCachePrecision) throws -> MTLComputePipelineState {
        pipeLock.lock()
        defer { pipeLock.unlock() }
        if let p = _timeAttnPipes[precision] { return p }
        let name: String
        switch precision {
        case .fp16: name = "time_attn_fp16"
        case .q8:   name = "time_attn_q8"
        case .q6:   name = "time_attn_q6"
        case .q5:   name = "time_attn_q5"
        case .q4:   name = "time_attn_q4"
        }
        guard let fn = library.makeFunction(name: name) else {
            throw VoiceIsolatorError.shaderCompilation("Missing kernel function \(name)")
        }
        let pipe: MTLComputePipelineState
        do {
            pipe = try device.makeComputePipelineState(function: fn)
        } catch {
            throw VoiceIsolatorError.shaderCompilation("Failed to compile \(name): \(error)")
        }
        _timeAttnPipes[precision] = pipe
        return pipe
    }

    public var attentionLayerCount: Int {
        manifest.blocks.reduce(0) { acc, block in
            if case .transformer = block { return acc + 1 }
            return acc
        }
    }

    public var mambaLayerCount: Int {
        manifest.blocks.reduce(0) { acc, block in
            if case .mamba = block { return acc + 1 }
            return acc
        }
    }

    public var weightBytes: Int {
        weightBuffer.length
    }

    /// Bytes currently held by the model's shared GPU scratch buffers (shared across all concurrent streams).
    public var sharedScratchBytes: Int {
        scratchLock.lock()
        defer { scratchLock.unlock() }
        return sharedScratch?.byteCount ?? 0
    }

    /// Release shared GPU scratch buffers (e.g. after a batch voice-note clip or when idle).
    public func trimSharedScratch() {
        scratchLock.lock()
        sharedScratch = nil
        scratchLock.unlock()
    }

    func withSharedScratch<T>(frames: Int, _ body: (SharedScratchBuffers) throws -> T) throws -> T {
        scratchLock.lock()
        defer { scratchLock.unlock() }
        if let existing = sharedScratch, existing.capacityFrames >= frames {
            return try body(existing)
        }
        let nextCap = max(frames, 8)
        let fresh = try SharedScratchBuffers(model: self, capacityFrames: nextCap)
        sharedScratch = fresh
        return try body(fresh)
    }
}

/// GPU scratch buffers shared across all streams on one `VoiceIsolatorModel`.
/// Eliminates duplicate per-stream scratch on 2-way calls & voice notes and cleanly serializes GPU submission.
final class SharedScratchBuffers {
    let capacityFrames: Int
    let encNormedBuf: MTLBuffer  // F32 [T, bins*2]
    let xBuf: MTLBuffer          // F32 [M, width]
    let normBuf: MTLBuffer       // F16 [M, width]
    let wideBufA: MTLBuffer      // F16 [M, 4*width]
    let wideBufB: MTLBuffer      // F16 [M, 2*width]
    let joinedBuf: MTLBuffer     // F16 [M, 2*width]
    let xProjBuf: MTLBuffer      // F32 [M, 64]

    init(model: VoiceIsolatorModel, capacityFrames: Int) throws {
        self.capacityFrames = capacityFrames
        let bands = model.layout.bandCount
        let M = bands * capacityFrames
        let width = model.config.width
        let mambaInner = model.config.mambaInner
        let xProjCols = model.config.dtRank + 2 * model.config.mambaState
        let bins = model.config.bins
        let dev = model.device
        func makeBuf(_ bytes: Int) throws -> MTLBuffer {
            guard let b = dev.makeBuffer(length: max(64, bytes), options: .storageModePrivate) else {
                throw VoiceIsolatorError.metalUnavailable("Failed to allocate shared scratch (\(bytes) bytes)")
            }
            return b
        }
        self.encNormedBuf = try makeBuf(capacityFrames * bins * 2 * 4)
        self.xBuf = try makeBuf(M * width * 4)
        self.normBuf = try makeBuf(M * width * 2)
        self.wideBufA = try makeBuf(M * max(4 * width, 2 * mambaInner) * 2)
        self.wideBufB = try makeBuf(M * max(2 * width, mambaInner) * 2)
        self.joinedBuf = try makeBuf(M * (2 * width) * 2)
        self.xProjBuf = try makeBuf(M * xProjCols * 4)
    }

    var byteCount: Int {
        encNormedBuf.length + xBuf.length + normBuf.length +
        wideBufA.length + wideBufB.length + joinedBuf.length + xProjBuf.length
    }

    deinit {
        encNormedBuf.setPurgeableState(.empty)
        xBuf.setPurgeableState(.empty)
        normBuf.setPurgeableState(.empty)
        wideBufA.setPurgeableState(.empty)
        wideBufB.setPurgeableState(.empty)
        joinedBuf.setPurgeableState(.empty)
        xProjBuf.setPurgeableState(.empty)
    }
}

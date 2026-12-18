import Foundation

/// Validates `.wvi` v3 configuration and packed tensor references before Metal buffer binding.
internal enum ManifestValidator {
    static let maxBands = 48
    static let maxEncoderSharedInputs = 192
    static let maxLookaheadFrames = 64
    static let maxLookaheadChoices = 64

    static func validateConfig(_ config: VoiceIsolatorConfig) throws -> BandLayout {
        guard config.width == 512 else {
            throw VoiceIsolatorError.invalidFormat("Unsupported model width \(config.width); expected 512")
        }
        guard config.numHeads == 8 else {
            throw VoiceIsolatorError.invalidFormat("Unsupported numHeads \(config.numHeads); expected 8")
        }
        guard config.nFFT >= 2, config.nFFT <= 65536, (config.nFFT & (config.nFFT - 1)) == 0 else {
            throw VoiceIsolatorError.invalidFormat("Unsupported nFFT \(config.nFFT)")
        }
        guard config.hopLength > 0, config.hopLength <= config.nFFT else {
            throw VoiceIsolatorError.invalidFormat("Invalid hopLength \(config.hopLength)")
        }
        guard config.sampleRate > 0 else {
            throw VoiceIsolatorError.invalidFormat("Invalid sampleRate \(config.sampleRate)")
        }
        guard config.correctionBound.isFinite, config.correctionBound >= 0 else {
            throw VoiceIsolatorError.invalidFormat("Invalid correctionBound \(config.correctionBound)")
        }
        guard config.mambaExpand == 2 else {
            throw VoiceIsolatorError.invalidFormat("Unsupported mambaExpand \(config.mambaExpand); expected 2")
        }
        guard config.mambaConv == 4 else {
            throw VoiceIsolatorError.invalidFormat("Unsupported mambaConv \(config.mambaConv); expected 4")
        }
        guard config.mambaState == 16 else {
            throw VoiceIsolatorError.invalidFormat("Unsupported mambaState \(config.mambaState); expected 16")
        }
        guard config.dtRank == 32 else {
            throw VoiceIsolatorError.invalidFormat("Unsupported dtRank \(config.dtRank); expected 32")
        }
        guard config.attentionWindowFrames > 0 else {
            throw VoiceIsolatorError.invalidFormat("Invalid attentionWindowFrames \(config.attentionWindowFrames)")
        }
        guard config.lookaheadFrames >= 0, config.lookaheadFrames <= maxLookaheadFrames else {
            throw VoiceIsolatorError.invalidFormat(
                "Unsupported lookaheadFrames \(config.lookaheadFrames); expected 0...\(maxLookaheadFrames)"
            )
        }
        guard config.lookaheadChoices.count <= maxLookaheadChoices,
              config.lookaheadChoices.allSatisfy({ $0 >= 0 && $0 <= maxLookaheadFrames }) else {
            throw VoiceIsolatorError.invalidFormat(
                "Unsupported lookahead_frames_choices; max \(maxLookaheadChoices) choices in 0...\(maxLookaheadFrames)"
            )
        }

        // Validate bandPlan ratios and pre-check band count before constructing BandLayout
        // so malformed bandPlan values cannot overflow Int(rint(...)) or trap UInt8/UInt16 packing.
        let hzPerBin = Double(config.sampleRate) / Double(config.nFFT)
        let totalBins = config.bins
        var start = 0
        var bandCount = 0
        for pair in config.bandPlan {
            guard pair.count == 2,
                  pair[0] > 0, pair[0] <= config.sampleRate,
                  pair[1] > 0, pair[1] <= config.sampleRate else {
                throw VoiceIsolatorError.invalidFormat("Invalid band_plan entry \(pair)")
            }
            let rawW = rint(Double(pair[0]) / hzPerBin)
            let rawUpto = rint(Double(pair[1]) / hzPerBin)
            guard rawW.isFinite, rawUpto.isFinite else {
                throw VoiceIsolatorError.invalidFormat("Non-finite band_plan bin ratio for \(pair)")
            }
            let w = max(1, min(totalBins, Int(min(rawW, Double(totalBins)))))
            let upto = max(0, min(totalBins, Int(min(rawUpto, Double(totalBins)))))
            while start < upto {
                let bandWidth = min(w, upto - start)
                guard bandWidth * 2 <= maxEncoderSharedInputs else {
                    throw VoiceIsolatorError.invalidFormat(
                        "Band width \(bandWidth) bins exceeds encoder shared memory limit"
                    )
                }
                start += bandWidth
                bandCount += 1
                guard bandCount <= maxBands else {
                    throw VoiceIsolatorError.invalidFormat("Band count exceeds GPU kernel limit of \(maxBands)")
                }
            }
        }
        if start < totalBins {
            let remainderWidth = totalBins - start
            guard remainderWidth * 2 <= maxEncoderSharedInputs else {
                throw VoiceIsolatorError.invalidFormat(
                    "Trailing band width \(remainderWidth) bins exceeds encoder shared memory limit"
                )
            }
            bandCount += 1
        }
        guard bandCount > 0, bandCount <= maxBands else {
            throw VoiceIsolatorError.invalidFormat("Unsupported band count \(bandCount); expected 1...\(maxBands)")
        }

        return config.makeBandLayout()
    }

    static func validateManifest(_ manifest: PackedWeightManifest, blob: UnsafeRawBufferPointer) throws {
        guard manifest.version == 3 else {
            throw VoiceIsolatorError.invalidFormat("Expected .wvi version 3 (found v\(manifest.version)); re-run convert")
        }
        guard manifest.blobByteCount > 0, manifest.blobByteCount == blob.count else {
            throw VoiceIsolatorError.invalidFormat(
                "Manifest blobByteCount \(manifest.blobByteCount) does not match blob size \(blob.count)"
            )
        }

        let layout = try validateConfig(manifest.config)
        let ctx = TensorCheckContext(blob: blob)
        try validateEncoder(manifest, config: manifest.config, layout: layout, ctx: ctx)
        try validateBlocks(manifest, config: manifest.config, ctx: ctx)
        try validateDecoder(manifest, config: manifest.config, layout: layout, ctx: ctx)
    }

    // MARK: - Section Validators

    private static let f32Only: Set<MatrixStorageFormat> = [.f32]
    private static let fp16Only: Set<MatrixStorageFormat> = [.fp16]
    private static let matFormats: Set<MatrixStorageFormat> = [.fp16, .q8, .q4]
    private static let decOutFormats: Set<MatrixStorageFormat> = [.fp16, .q8]

    private struct TensorCheckContext {
        let blob: UnsafeRawBufferPointer

        func checkRange(_ name: String, offset: Int, byteCount: Int) throws {
            guard offset >= 0, byteCount > 0, (offset & 63) == 0 else {
                throw VoiceIsolatorError.invalidFormat("Invalid \(name) range (offset=\(offset), bytes=\(byteCount))")
            }
            let (end, overflow) = offset.addingReportingOverflow(byteCount)
            guard !overflow, end <= blob.count else {
                throw VoiceIsolatorError.invalidFormat(
                    "\(name) exceeds WVI blob bounds (offset=\(offset), bytes=\(byteCount), blob=\(blob.count))"
                )
            }
        }

        func checkRef(
            _ name: String,
            _ ref: PackedTensorRef,
            rows: Int,
            cols: Int = 1,
            allowedFormats: Set<MatrixStorageFormat>,
            rawByteCount: Int? = nil,
            gemmTransposed: Bool = false
        ) throws {
            guard ref.rows == rows, ref.cols == cols else {
                throw VoiceIsolatorError.invalidFormat(
                    "\(name) shape mismatch: got [\(ref.rows), \(ref.cols)], expected [\(rows), \(cols)]"
                )
            }
            guard allowedFormats.contains(ref.format) else {
                throw VoiceIsolatorError.invalidFormat("\(name) has unsupported format \(ref.format)")
            }
            if let rawByteCount {
                guard ref.byteCount == rawByteCount, ref.scalesOffset == 0 else {
                    throw VoiceIsolatorError.invalidFormat(
                        "\(name) invalid byteCount/scalesOffset (got \(ref.byteCount)/\(ref.scalesOffset), expected \(rawByteCount)/0)"
                    )
                }
                try checkRange(name, offset: ref.offset, byteCount: ref.byteCount)
                return
            }

            let (dataBytes, scalesBytes) = try expectedByteSizes(
                name: name, format: ref.format, rows: rows, cols: cols, gemmTransposed: gemmTransposed
            )
            if gemmTransposed {
                guard rows % 64 == 0, cols % 32 == 0 else {
                    throw VoiceIsolatorError.invalidFormat(
                        "\(name) GEMM dimensions [\(rows), \(cols)] violate kernel tiling alignment"
                    )
                }
            }
            guard ref.byteCount == dataBytes else {
                throw VoiceIsolatorError.invalidFormat(
                    "\(name) byteCount mismatch: got \(ref.byteCount), expected \(dataBytes)"
                )
            }
            try checkRange(name, offset: ref.offset, byteCount: ref.byteCount)
            if scalesBytes > 0 {
                try checkRange("\(name).scales", offset: ref.scalesOffset, byteCount: scalesBytes)
            } else {
                guard ref.scalesOffset == 0 else {
                    throw VoiceIsolatorError.invalidFormat("\(name) unexpected non-zero scalesOffset \(ref.scalesOffset)")
                }
            }
        }

        private func expectedByteSizes(
            name: String,
            format: MatrixStorageFormat,
            rows: Int,
            cols: Int,
            gemmTransposed: Bool
        ) throws -> (dataBytes: Int, scalesBytes: Int) {
            switch format {
            case .f32:
                let (elems, ov1) = rows.multipliedReportingOverflow(by: cols)
                let (bytes, ov2) = elems.multipliedReportingOverflow(by: 4)
                guard !ov1, !ov2 else { throw VoiceIsolatorError.invalidFormat("\(name) byte size overflow") }
                return (bytes, 0)
            case .fp16:
                let (elems, ov1) = rows.multipliedReportingOverflow(by: cols)
                let (bytes, ov2) = elems.multipliedReportingOverflow(by: 2)
                guard !ov1, !ov2 else { throw VoiceIsolatorError.invalidFormat("\(name) byte size overflow") }
                return (bytes, 0)
            case .q8:
                guard cols % 32 == 0 else {
                    throw VoiceIsolatorError.invalidFormat("\(name) Q8 cols \(cols) not divisible by 32")
                }
                let groups = cols / 32
                let (bytes, ov1) = rows.multipliedReportingOverflow(by: cols)
                let (scCount, ov2) = rows.multipliedReportingOverflow(by: groups)
                let (scBytes, ov3) = scCount.multipliedReportingOverflow(by: 2)
                guard !ov1, !ov2, !ov3 else { throw VoiceIsolatorError.invalidFormat("\(name) Q8 byte size overflow") }
                return (bytes, scBytes)
            case .q4:
                guard cols % 32 == 0 else {
                    throw VoiceIsolatorError.invalidFormat("\(name) Q4 cols \(cols) not divisible by 32")
                }
                if gemmTransposed {
                    guard rows % 2 == 0 else {
                        throw VoiceIsolatorError.invalidFormat("\(name) transposed Q4 rows \(rows) must be even")
                    }
                }
                let groups = cols / 32
                let (bytes, ov1) = rows.multipliedReportingOverflow(by: cols / 2)
                let (scCount, ov2) = rows.multipliedReportingOverflow(by: groups)
                let (scBytes, ov3) = scCount.multipliedReportingOverflow(by: 4)
                guard !ov1, !ov2, !ov3 else { throw VoiceIsolatorError.invalidFormat("\(name) Q4 byte size overflow") }
                return (bytes, scBytes)
            }
        }
    }

    private static func validateEncoder(
        _ manifest: PackedWeightManifest,
        config: VoiceIsolatorConfig,
        layout: BandLayout,
        ctx: TensorCheckContext
    ) throws {
        let width = config.width
        let bands = layout.bandCount
        let bins = layout.totalBins
        let choicesCount = max(1, config.lookaheadChoices.count)
        let encWeightElems = width * 2 * bins

        try ctx.checkRef("encNormW", manifest.encNormW, rows: 2 * bins, allowedFormats: f32Only)
        try ctx.checkRef("encNormB", manifest.encNormB, rows: 2 * bins, allowedFormats: f32Only)
        try ctx.checkRef("encWeight", manifest.encWeight, rows: encWeightElems, cols: 1, allowedFormats: fp16Only)
        try ctx.checkRef("encBiasLookahead", manifest.encBiasLookahead, rows: choicesCount * bands, cols: width, allowedFormats: f32Only)
        try ctx.checkRef("encBandMeta", manifest.encBandMeta, rows: bands, cols: 4, allowedFormats: f32Only, rawByteCount: bands * 16)

        for b in 0..<bands {
            let off = manifest.encBandMeta.offset + b * 16
            let binStart = Int(UInt32(littleEndian: ctx.blob.loadUnaligned(fromByteOffset: off, as: UInt32.self)))
            let binCount = Int(UInt32(littleEndian: ctx.blob.loadUnaligned(fromByteOffset: off + 4, as: UInt32.self)))
            let inOff = Int(UInt32(littleEndian: ctx.blob.loadUnaligned(fromByteOffset: off + 8, as: UInt32.self)))
            let wBase = Int(UInt32(littleEndian: ctx.blob.loadUnaligned(fromByteOffset: off + 12, as: UInt32.self)))
            let (binEnd, ov0) = binStart.addingReportingOverflow(binCount)
            let (nIn, ov1) = binCount.multipliedReportingOverflow(by: 2)
            let (inEnd, ov2) = inOff.addingReportingOverflow(nIn)
            let (wElems, ov3) = width.multipliedReportingOverflow(by: nIn)
            let (wEnd, ov4) = wBase.addingReportingOverflow(wElems)
            guard !ov0, !ov1, !ov2, !ov3, !ov4,
                  binCount > 0, binEnd <= bins, nIn <= maxEncoderSharedInputs,
                  inEnd <= 2 * bins, wEnd <= encWeightElems else {
                throw VoiceIsolatorError.invalidFormat("encBandMeta[\(b)] has out-of-bounds indices")
            }
        }
    }

    private static func validateBlocks(
        _ manifest: PackedWeightManifest,
        config: VoiceIsolatorConfig,
        ctx: TensorCheckContext
    ) throws {
        guard manifest.blocks.count == config.blockTypes.count else {
            throw VoiceIsolatorError.invalidFormat(
                "Manifest block count \(manifest.blocks.count) != config block_types count \(config.blockTypes.count)"
            )
        }
        for (idx, block) in manifest.blocks.enumerated() {
            let expectedType = config.blockTypes[idx]
            switch (expectedType, block) {
            case ("transformer", .transformer(let tb)):
                try validateTransformerBlock(tb, index: idx, width: config.width, ctx: ctx)
            case ("mamba", .mamba(let mb)):
                try validateMambaBlock(mb, index: idx, config: config, ctx: ctx)
            default:
                throw VoiceIsolatorError.invalidFormat("Block \(idx) type mismatch against config.block_types (\(expectedType))")
            }
        }
    }

    private static func validateTransformerBlock(
        _ tb: TransformerBlockRefs,
        index: Int,
        width: Int,
        ctx: TensorCheckContext
    ) throws {
        let p = "blocks[\(index)]"
        try ctx.checkRef("\(p).timeNorm1W", tb.timeNorm1W, rows: width, allowedFormats: f32Only)
        try ctx.checkRef("\(p).timeNorm1B", tb.timeNorm1B, rows: width, allowedFormats: f32Only)
        try ctx.checkRef("\(p).timeQkvW", tb.timeQkvW, rows: 3 * width, cols: width, allowedFormats: matFormats, gemmTransposed: true)
        try ctx.checkRef("\(p).timeQkvB", tb.timeQkvB, rows: 3 * width, allowedFormats: f32Only)
        try ctx.checkRef("\(p).timeProjW", tb.timeProjW, rows: width, cols: width, allowedFormats: matFormats, gemmTransposed: true)
        try ctx.checkRef("\(p).timeProjB", tb.timeProjB, rows: width, allowedFormats: f32Only)
        try ctx.checkRef("\(p).timeNorm2W", tb.timeNorm2W, rows: width, allowedFormats: f32Only)
        try ctx.checkRef("\(p).timeNorm2B", tb.timeNorm2B, rows: width, allowedFormats: f32Only)
        try ctx.checkRef("\(p).timeFfn1W", tb.timeFfn1W, rows: 4 * width, cols: width, allowedFormats: matFormats, gemmTransposed: true)
        try ctx.checkRef("\(p).timeFfn1B", tb.timeFfn1B, rows: 4 * width, allowedFormats: f32Only)
        try ctx.checkRef("\(p).timeFfn2W", tb.timeFfn2W, rows: width, cols: 4 * width, allowedFormats: matFormats, gemmTransposed: true)
        try ctx.checkRef("\(p).timeFfn2B", tb.timeFfn2B, rows: width, allowedFormats: f32Only)

        try ctx.checkRef("\(p).bandNorm1W", tb.bandNorm1W, rows: width, allowedFormats: f32Only)
        try ctx.checkRef("\(p).bandNorm1B", tb.bandNorm1B, rows: width, allowedFormats: f32Only)
        try ctx.checkRef("\(p).bandQkvW", tb.bandQkvW, rows: 3 * width, cols: width, allowedFormats: matFormats, gemmTransposed: true)
        try ctx.checkRef("\(p).bandQkvB", tb.bandQkvB, rows: 3 * width, allowedFormats: f32Only)
        try ctx.checkRef("\(p).bandProjW", tb.bandProjW, rows: width, cols: width, allowedFormats: matFormats, gemmTransposed: true)
        try ctx.checkRef("\(p).bandProjB", tb.bandProjB, rows: width, allowedFormats: f32Only)
        try ctx.checkRef("\(p).bandNorm2W", tb.bandNorm2W, rows: width, allowedFormats: f32Only)
        try ctx.checkRef("\(p).bandNorm2B", tb.bandNorm2B, rows: width, allowedFormats: f32Only)
        try ctx.checkRef("\(p).bandFfn1W", tb.bandFfn1W, rows: 4 * width, cols: width, allowedFormats: matFormats, gemmTransposed: true)
        try ctx.checkRef("\(p).bandFfn1B", tb.bandFfn1B, rows: 4 * width, allowedFormats: f32Only)
        try ctx.checkRef("\(p).bandFfn2W", tb.bandFfn2W, rows: width, cols: 4 * width, allowedFormats: matFormats, gemmTransposed: true)
        try ctx.checkRef("\(p).bandFfn2B", tb.bandFfn2B, rows: width, allowedFormats: f32Only)
    }

    private static func validateMambaBlock(
        _ mb: MambaBlockRefs,
        index: Int,
        config: VoiceIsolatorConfig,
        ctx: TensorCheckContext
    ) throws {
        let p = "blocks[\(index)]"
        let width = config.width
        try validateMamba1(mb.timeFwd, prefix: "\(p).timeFwd", config: config, ctx: ctx)
        try ctx.checkRef("\(p).timeOutputProjW", mb.timeOutputProjW, rows: width, cols: width, allowedFormats: matFormats, gemmTransposed: true)
        try ctx.checkRef("\(p).timeOutputProjB", mb.timeOutputProjB, rows: width, allowedFormats: f32Only)
        try ctx.checkRef("\(p).timeNormW", mb.timeNormW, rows: width, allowedFormats: f32Only)
        try ctx.checkRef("\(p).timeNormB", mb.timeNormB, rows: width, allowedFormats: f32Only)

        try validateMamba1(mb.freqFwd, prefix: "\(p).freqFwd", config: config, ctx: ctx)
        try validateMamba1(mb.freqBwd, prefix: "\(p).freqBwd", config: config, ctx: ctx)
        try ctx.checkRef("\(p).freqOutputProjW", mb.freqOutputProjW, rows: width, cols: 2 * width, allowedFormats: matFormats, gemmTransposed: true)
        try ctx.checkRef("\(p).freqOutputProjB", mb.freqOutputProjB, rows: width, allowedFormats: f32Only)
        try ctx.checkRef("\(p).freqNormW", mb.freqNormW, rows: width, allowedFormats: f32Only)
        try ctx.checkRef("\(p).freqNormB", mb.freqNormB, rows: width, allowedFormats: f32Only)
    }

    private static func validateMamba1(
        _ m: Mamba1PackedRefs,
        prefix: String,
        config: VoiceIsolatorConfig,
        ctx: TensorCheckContext
    ) throws {
        let width = config.width
        let mambaInner = config.mambaInner
        let mambaState = config.mambaState
        let mambaConv = config.mambaConv
        let dtRank = config.dtRank

        try ctx.checkRef("\(prefix).inProj", m.inProj, rows: 2 * mambaInner, cols: width, allowedFormats: matFormats, gemmTransposed: true)
        try ctx.checkRef("\(prefix).convW", m.convW, rows: mambaConv, cols: mambaInner, allowedFormats: f32Only)
        try ctx.checkRef("\(prefix).convB", m.convB, rows: mambaInner, allowedFormats: f32Only)
        try ctx.checkRef("\(prefix).xProj", m.xProj, rows: dtRank + 2 * mambaState, cols: mambaInner, allowedFormats: matFormats, gemmTransposed: true)
        try ctx.checkRef("\(prefix).dtW", m.dtW, rows: mambaInner, cols: dtRank, allowedFormats: fp16Only)
        try ctx.checkRef("\(prefix).dtB", m.dtB, rows: mambaInner, allowedFormats: f32Only)
        try ctx.checkRef("\(prefix).negExpA", m.negExpA, rows: mambaState, cols: mambaInner, allowedFormats: f32Only)
        try ctx.checkRef("\(prefix).dSkip", m.dSkip, rows: mambaInner, allowedFormats: f32Only)
        try ctx.checkRef("\(prefix).outProj", m.outProj, rows: width, cols: mambaInner, allowedFormats: matFormats, gemmTransposed: true)
    }

    private static func validateDecoder(
        _ manifest: PackedWeightManifest,
        config: VoiceIsolatorConfig,
        layout: BandLayout,
        ctx: TensorCheckContext
    ) throws {
        let width = config.width
        let bands = layout.bandCount
        let channels = 4 * layout.totalBins

        try ctx.checkRef("decFilmScale", manifest.decFilmScale, rows: width, allowedFormats: f32Only)
        try ctx.checkRef("decFilmShift", manifest.decFilmShift, rows: width, allowedFormats: f32Only)
        try ctx.checkRef("decNormW", manifest.decNormW, rows: bands, cols: width, allowedFormats: f32Only)
        try ctx.checkRef("decNormB", manifest.decNormB, rows: bands, cols: width, allowedFormats: f32Only)
        try ctx.checkRef("decHiddenW", manifest.decHiddenW, rows: bands * width, cols: width, allowedFormats: matFormats)
        try ctx.checkRef("decHiddenB", manifest.decHiddenB, rows: bands, cols: width, allowedFormats: f32Only)
        try ctx.checkRef("decOutW", manifest.decOutW, rows: channels, cols: width, allowedFormats: decOutFormats)
        try ctx.checkRef("decOutB", manifest.decOutB, rows: channels, allowedFormats: f32Only)
        try ctx.checkRef("decChannelBands", manifest.decChannelBands, rows: channels, allowedFormats: f32Only, rawByteCount: channels)

        let chBase = manifest.decChannelBands.offset
        for ch in 0..<channels {
            if Int(ctx.blob[chBase + ch]) >= bands {
                throw VoiceIsolatorError.invalidFormat(
                    "decChannelBands[\(ch)] out of range (band \(ctx.blob[chBase + ch]) >= \(bands))"
                )
            }
        }
    }
}

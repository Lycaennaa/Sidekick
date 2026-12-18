import Foundation

enum MetalShaders {
    static let source: String = #"""
    #include <metal_stdlib>
    #include <metal_simdgroup_matrix>
    using namespace metal;

    // Function constants for zero-overhead FP16/FP32 GEMM activation specialization
    constant bool kInputFP16 [[function_constant(0)]];
    constant bool kOutputFP16 [[function_constant(1)]];

    // -------------------------------------------------------------------------
    // Math helpers
    // -------------------------------------------------------------------------

    inline float fast_erf(float x) {
        const float sign = x < 0.0f ? -1.0f : 1.0f;
        const float a = fabs(x);
        const float t = 1.0f / (1.0f + 0.3275911f * a);
        const float poly = (((((1.061405429f * t - 1.453152027f) * t) + 1.421413741f) * t
                            - 0.284496736f) * t + 0.254829592f) * t;
        return sign * (1.0f - poly * exp(-a * a));
    }

    inline float exact_gelu(float x) {
        return 0.5f * x * (1.0f + fast_erf(x * 0.7071067811865475f));
    }

    inline float silu_f(float x) {
        if (x >= 0.0f) {
            return x / (1.0f + exp(-x));
        } else {
            const float e = exp(x);
            return x * e / (1.0f + e);
        }
    }

    inline float softplus_f(float x) {
        return x > 20.0f ? x : log(1.0f + exp(x));
    }

    // -------------------------------------------------------------------------
    // Encoder: per-band LayerNorm + dense per-band linear + bias/band/lookahead
    // -------------------------------------------------------------------------

    struct EncoderParams {
        uint T;
        uint totalBins;
        uint bands;
        uint width;
        uint lookaheadIndex;
    };

    kernel void encoder_layernorm(
        device const float *spectrum [[buffer(0)]],
        device const float *normW [[buffer(1)]],
        device const float *normB [[buffer(2)]],
        device const uint4 *bandMeta [[buffer(3)]],
        device float *encNormed [[buffer(4)]],
        constant EncoderParams &p [[buffer(5)]],
        uint2 tgPos [[threadgroup_position_in_grid]],
        ushort lane [[thread_index_in_simdgroup]]) {
        const uint b = tgPos.x;
        const uint t = tgPos.y;
        const uint4 meta = bandMeta[b];
        const uint nIn = meta.y * 2u;
        const uint inOff = meta.z;
        const uint frameBase = t * (p.totalBins * 2u) + inOff;

        float sum = 0.0f;
        for (uint i = lane; i < nIn; i += 32u) {
            sum += spectrum[frameBase + i];
        }
        const float mean = simd_sum(sum) / float(nIn);

        float varSum = 0.0f;
        for (uint i = lane; i < nIn; i += 32u) {
            const float d = spectrum[frameBase + i] - mean;
            varSum += d * d;
        }
        const float invStd = rsqrt(simd_sum(varSum) / float(nIn) + 1.0e-5f);

        for (uint i = lane; i < nIn; i += 32u) {
            const float x = (spectrum[frameBase + i] - mean) * invStd;
            encNormed[frameBase + i] = x * normW[inOff + i] + normB[inOff + i];
        }
    }

    kernel void encoder_linear(
        device const float *encNormed [[buffer(0)]],
        device const half *encWeight [[buffer(1)]],
        device const float *encBiasLookahead [[buffer(2)]],
        device const uint4 *bandMeta [[buffer(3)]],
        device float *outX [[buffer(4)]],
        constant EncoderParams &p [[buffer(5)]],
        uint2 tgPos [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]]) {
        const uint b = tgPos.x;
        const uint t = tgPos.y;
        const uint4 meta = bandMeta[b];
        const uint nIn = meta.y * 2u;
        const uint inOff = meta.z;
        const uint wBase = meta.w;
        const uint frameBase = t * (p.totalBins * 2u) + inOff;

        threadgroup float xShared[192];
        if (tid < nIn) {
            xShared[tid] = encNormed[frameBase + tid];
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        const uint biasBase = (p.lookaheadIndex * p.bands + b) * p.width;
        const uint outBase = (b * p.T + t) * p.width;

        for (uint o = tid; o < p.width; o += 256u) {
            device const half *wRow = encWeight + wBase + o * nIn;
            float acc = encBiasLookahead[biasBase + o];
            uint k = 0;
            for (; k + 3 < nIn; k += 4) {
                acc += xShared[k]     * float(wRow[k])
                     + xShared[k + 1] * float(wRow[k + 1])
                     + xShared[k + 2] * float(wRow[k + 2])
                     + xShared[k + 3] * float(wRow[k + 3]);
            }
            for (; k < nIn; ++k) {
                acc += xShared[k] * float(wRow[k]);
            }
            outX[outBase + o] = acc;
        }
    }

    // -------------------------------------------------------------------------
    // LayerNorm (width = 512): specialized FP32->FP16 and FP16+Res(FP32)->FP32
    // -------------------------------------------------------------------------

    struct LayerNormParams {
        uint M;
        uint reserved;
    };

    // Zero-barrier single-simdgroup LayerNorm: 4 rows per 128-thread TG, register-only simd_sum!
    kernel void layer_norm_512_f32_to_f16(
        device const float *input [[buffer(0)]],
        device const float *weight [[buffer(1)]],
        device const float *bias [[buffer(2)]],
        device half *output [[buffer(3)]],
        constant LayerNormParams &p [[buffer(4)]],
        uint tgId [[threadgroup_position_in_grid]],
        ushort lane [[thread_index_in_simdgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
        const uint row = tgId * 4u + sg;
        if (row >= p.M) return;
        const uint rowBase = row * 512u + lane * 4u;
        const float4 v0 = *reinterpret_cast<device const float4 *>(input + rowBase +   0u);
        const float4 v1 = *reinterpret_cast<device const float4 *>(input + rowBase + 128u);
        const float4 v2 = *reinterpret_cast<device const float4 *>(input + rowBase + 256u);
        const float4 v3 = *reinterpret_cast<device const float4 *>(input + rowBase + 384u);
        const float4 vSum = v0 + v1 + v2 + v3;
        const float mean = simd_sum(vSum.x + vSum.y + vSum.z + vSum.w) * (1.0f / 512.0f);
        const float ex2 = simd_sum(dot(v0, v0) + dot(v1, v1) + dot(v2, v2) + dot(v3, v3)) * (1.0f / 512.0f);
        const float invStd = rsqrt(max(ex2 - mean * mean, 0.0f) + 1.0e-5f);

        const uint wOff = lane * 4u;
        *reinterpret_cast<device half4 *>(output + rowBase +   0u) = half4((v0 - mean) * invStd * (*reinterpret_cast<device const float4 *>(weight + wOff +   0u)) + (*reinterpret_cast<device const float4 *>(bias + wOff +   0u)));
        *reinterpret_cast<device half4 *>(output + rowBase + 128u) = half4((v1 - mean) * invStd * (*reinterpret_cast<device const float4 *>(weight + wOff + 128u)) + (*reinterpret_cast<device const float4 *>(bias + wOff + 128u)));
        *reinterpret_cast<device half4 *>(output + rowBase + 256u) = half4((v2 - mean) * invStd * (*reinterpret_cast<device const float4 *>(weight + wOff + 256u)) + (*reinterpret_cast<device const float4 *>(bias + wOff + 256u)));
        *reinterpret_cast<device half4 *>(output + rowBase + 384u) = half4((v3 - mean) * invStd * (*reinterpret_cast<device const float4 *>(weight + wOff + 384u)) + (*reinterpret_cast<device const float4 *>(bias + wOff + 384u)));
    }

    kernel void layer_norm_512_f16_res_f32(
        device const half *input [[buffer(0)]],
        device const float *weight [[buffer(1)]],
        device const float *bias [[buffer(2)]],
        device const float *residual [[buffer(3)]],
        device float *output [[buffer(4)]],
        constant LayerNormParams &p [[buffer(5)]],
        uint tgId [[threadgroup_position_in_grid]],
        ushort lane [[thread_index_in_simdgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
        const uint row = tgId * 4u + sg;
        if (row >= p.M) return;
        const uint rowBase = row * 512u + lane * 4u;
        const float4 v0 = float4(*reinterpret_cast<device const half4 *>(input + rowBase +   0u));
        const float4 v1 = float4(*reinterpret_cast<device const half4 *>(input + rowBase + 128u));
        const float4 v2 = float4(*reinterpret_cast<device const half4 *>(input + rowBase + 256u));
        const float4 v3 = float4(*reinterpret_cast<device const half4 *>(input + rowBase + 384u));
        const float4 vSum = v0 + v1 + v2 + v3;
        const float mean = simd_sum(vSum.x + vSum.y + vSum.z + vSum.w) * (1.0f / 512.0f);
        const float ex2 = simd_sum(dot(v0, v0) + dot(v1, v1) + dot(v2, v2) + dot(v3, v3)) * (1.0f / 512.0f);
        const float invStd = rsqrt(max(ex2 - mean * mean, 0.0f) + 1.0e-5f);

        const uint wOff = lane * 4u;
        *reinterpret_cast<device float4 *>(output + rowBase +   0u) = (v0 - mean) * invStd * (*reinterpret_cast<device const float4 *>(weight + wOff +   0u)) + (*reinterpret_cast<device const float4 *>(bias + wOff +   0u)) + (*reinterpret_cast<device const float4 *>(residual + rowBase +   0u));
        *reinterpret_cast<device float4 *>(output + rowBase + 128u) = (v1 - mean) * invStd * (*reinterpret_cast<device const float4 *>(weight + wOff + 128u)) + (*reinterpret_cast<device const float4 *>(bias + wOff + 128u)) + (*reinterpret_cast<device const float4 *>(residual + rowBase + 128u));
        *reinterpret_cast<device float4 *>(output + rowBase + 256u) = (v2 - mean) * invStd * (*reinterpret_cast<device const float4 *>(weight + wOff + 256u)) + (*reinterpret_cast<device const float4 *>(bias + wOff + 256u)) + (*reinterpret_cast<device const float4 *>(residual + rowBase + 256u));
        *reinterpret_cast<device float4 *>(output + rowBase + 384u) = (v3 - mean) * invStd * (*reinterpret_cast<device const float4 *>(weight + wOff + 384u)) + (*reinterpret_cast<device const float4 *>(bias + wOff + 384u)) + (*reinterpret_cast<device const float4 *>(residual + rowBase + 384u));
    }

    // -------------------------------------------------------------------------
    // High-throughput Coalesced [K, N] GEMM Kernels (FP16/FP32 specialized!)
    // - gemm64_q8 / gemm64_fp16: 8 simdgroups (256 threads), BM=64 BN=64 BK=32
    //   2x weight reuse across 64 rows, ONLY 8 accumulators/sg (zero register spill!)
    // - gemm32_q8 / gemm32_fp16 / gemm32_q4: 4 simdgroups (128 threads), BM=32 BN=64 BK=32
    // - gemm16_n32_fp16: 2 simdgroups (64 threads), BM=16 BN=32 BK=32 for Mamba xProj (N=64)
    // -------------------------------------------------------------------------

    struct GemmParams {
        uint M;
        uint N;
        uint K;
        uint outStride;
        uint outColOffset;
        uint flags; // bit 0: hasBias, bit 1: addResidual, bit 2: applyGelu
    };

    constant uint SA_32 = 40; // stride for As[BM][32] (halfs, 16-byte aligned, avoids bank conflict)
    constant uint SB_64 = 72; // stride for Bs[32][64] (halfs, 16-byte aligned, avoids bank conflict)
    constant uint SB_32 = 40; // stride for Bs[32][32] (halfs, 16-byte aligned, avoids bank conflict)

    // Store 4 horizontally adjacent 8x8 tiles (8 x 32 block) in 1 barrier, specialized FP16/FP32 output
    inline void gemm_store_row4(
        simdgroup_float8x8 t0, simdgroup_float8x8 t1, simdgroup_float8x8 t2, simdgroup_float8x8 t3,
        threadgroup float *csRow,
        device const float *bias,
        device const float *residual,
        device uchar *C_raw,
        constant GemmParams &p,
        uint mBase, uint nBase, ushort lane, bool isLast) {
        simdgroup_store(t0, csRow + 0u,  32);
        simdgroup_store(t1, csRow + 8u,  32);
        simdgroup_store(t2, csRow + 16u, 32);
        simdgroup_store(t3, csRow + 24u, 32);
        simdgroup_barrier(mem_flags::mem_threadgroup);

        const bool hasBias = (p.flags & 1u) != 0u;
        const bool addRes = (p.flags & 2u) != 0u;
        const bool doGelu = (p.flags & 4u) != 0u;

        const uint rLocal = lane >> 2;
        const uint cLocal = (lane & 3u) << 3;
        const uint m = mBase + rLocal;
        if (m < p.M) {
            const uint n = nBase + cLocal;
            if (n + 7u < p.N) {
                float4 v0 = *reinterpret_cast<threadgroup float4 *>(csRow + rLocal * 32u + cLocal);
                float4 v1 = *reinterpret_cast<threadgroup float4 *>(csRow + rLocal * 32u + cLocal + 4u);
                if (hasBias) {
                    v0 += *reinterpret_cast<device const float4 *>(bias + n);
                    v1 += *reinterpret_cast<device const float4 *>(bias + n + 4u);
                }
                if (doGelu) {
                    v0 = float4(exact_gelu(v0.x), exact_gelu(v0.y), exact_gelu(v0.z), exact_gelu(v0.w));
                    v1 = float4(exact_gelu(v1.x), exact_gelu(v1.y), exact_gelu(v1.z), exact_gelu(v1.w));
                }
                if (addRes) {
                    const uint rIdx = m * p.N + n;
                    v0 += *reinterpret_cast<device const float4 *>(residual + rIdx);
                    v1 += *reinterpret_cast<device const float4 *>(residual + rIdx + 4u);
                }
                const uint outIdx = m * p.outStride + p.outColOffset + n;
                if (kOutputFP16) {
                    device half *C16 = reinterpret_cast<device half *>(C_raw);
                    *reinterpret_cast<device half4 *>(C16 + outIdx) = half4(v0);
                    *reinterpret_cast<device half4 *>(C16 + outIdx + 4u) = half4(v1);
                } else {
                    device float *C32 = reinterpret_cast<device float *>(C_raw);
                    *reinterpret_cast<device float4 *>(C32 + outIdx) = v0;
                    *reinterpret_cast<device float4 *>(C32 + outIdx + 4u) = v1;
                }
            }
        }
        if (!isLast) {
            simdgroup_barrier(mem_flags::mem_threadgroup);
        }
    }

    // --- 4-simdgroup 32x64 GEMMs (for smaller M such as blk=4, and Q4) ---
    kernel void gemm32_fp16(
        device const uchar *A_raw [[buffer(0)]],
        device const half *WT [[buffer(1)]],
        device const float *bias [[buffer(2)]],
        device const float *residual [[buffer(3)]],
        device uchar *C_raw [[buffer(4)]],
        constant GemmParams &p [[buffer(5)]],
        uint2 tgPos [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
        const uint n0 = tgPos.x * 64u;
        const uint m0 = tgPos.y * 32u;

        threadgroup half smem[32 * SA_32 + 32 * SB_64];
        threadgroup half *As = smem;
        threadgroup half *Bs = smem + 32 * SA_32;

        simdgroup_float8x8 c00 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c01 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c02 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c03 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c10 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c11 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c12 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c13 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);

        const uint aRow = tid >> 2;
        const uint aCol = (tid & 3u) << 3;
        const uint bK = tid >> 2;
        const uint bN = (tid & 3u) << 4;
        const uint sgM = (sg >> 1) * 16u;
        const uint sgN = (sg & 1u) * 32u;

        const bool aValid = (m0 + aRow) < p.M;
        const uint aRowBase = (m0 + aRow) * p.K + aCol;

        for (uint k0 = 0; k0 < p.K; k0 += 32u) {
            threadgroup half4 *aDst = reinterpret_cast<threadgroup half4 *>(As + aRow * SA_32 + aCol);
            if (aValid) {
                if (kInputFP16) {
                    device const half4 *aPtr = reinterpret_cast<device const half4 *>(
                        reinterpret_cast<device const half *>(A_raw) + aRowBase + k0);
                    aDst[0] = aPtr[0]; aDst[1] = aPtr[1];
                } else {
                    device const float4 *aPtr = reinterpret_cast<device const float4 *>(
                        reinterpret_cast<device const float *>(A_raw) + aRowBase + k0);
                    aDst[0] = half4(aPtr[0]); aDst[1] = half4(aPtr[1]);
                }
            } else {
                aDst[0] = half4(0.0h); aDst[1] = half4(0.0h);
            }

            device const half4 *wPtr = reinterpret_cast<device const half4 *>(WT + (k0 + bK) * p.N + n0 + bN);
            threadgroup half4 *bDst = reinterpret_cast<threadgroup half4 *>(Bs + bK * SB_64 + bN);
            bDst[0] = wPtr[0]; bDst[1] = wPtr[1]; bDst[2] = wPtr[2]; bDst[3] = wPtr[3];

            threadgroup_barrier(mem_flags::mem_threadgroup);

            #pragma unroll
            for (uint kk = 0; kk < 32u; kk += 8u) {
                simdgroup_half8x8 a0, a1, b0, b1, b2, b3;
                simdgroup_load(a0, As + (sgM + 0u) * SA_32 + kk, SA_32, ulong2(0), false);
                simdgroup_load(a1, As + (sgM + 8u) * SA_32 + kk, SA_32, ulong2(0), false);
                simdgroup_load(b0, Bs + kk * SB_64 + sgN +  0u, SB_64, ulong2(0), false);
                simdgroup_load(b1, Bs + kk * SB_64 + sgN +  8u, SB_64, ulong2(0), false);
                simdgroup_load(b2, Bs + kk * SB_64 + sgN + 16u, SB_64, ulong2(0), false);
                simdgroup_load(b3, Bs + kk * SB_64 + sgN + 24u, SB_64, ulong2(0), false);
                simdgroup_multiply_accumulate(c00, a0, b0, c00); simdgroup_multiply_accumulate(c01, a0, b1, c01);
                simdgroup_multiply_accumulate(c02, a0, b2, c02); simdgroup_multiply_accumulate(c03, a0, b3, c03);
                simdgroup_multiply_accumulate(c10, a1, b0, c10); simdgroup_multiply_accumulate(c11, a1, b1, c11);
                simdgroup_multiply_accumulate(c12, a1, b2, c12); simdgroup_multiply_accumulate(c13, a1, b3, c13);
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
        }

        threadgroup float *csRow = reinterpret_cast<threadgroup float *>(smem) + sg * 256u;
        gemm_store_row4(c00, c01, c02, c03, csRow, bias, residual, C_raw, p, m0 + sgM + 0u, n0 + sgN, lane, false);
        gemm_store_row4(c10, c11, c12, c13, csRow, bias, residual, C_raw, p, m0 + sgM + 8u, n0 + sgN, lane, true);
    }

    kernel void gemm32_q8(
        device const uchar *A_raw [[buffer(0)]],
        device const char *WT [[buffer(1)]],
        device const half *scalesT [[buffer(2)]],
        device const float *bias [[buffer(3)]],
        device const float *residual [[buffer(4)]],
        device uchar *C_raw [[buffer(5)]],
        constant GemmParams &p [[buffer(6)]],
        uint2 tgPos [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
        const uint n0 = tgPos.x * 64u;
        const uint m0 = tgPos.y * 32u;

        threadgroup half smem[32 * SA_32 + 32 * SB_64];
        threadgroup half *As = smem;
        threadgroup half *Bs = smem + 32 * SA_32;

        simdgroup_float8x8 c00 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c01 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c02 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c03 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c10 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c11 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c12 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c13 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);

        const uint aRow = tid >> 2;
        const uint aCol = (tid & 3u) << 3;
        const uint bK = tid >> 2;
        const uint bN = (tid & 3u) << 4;
        const uint sgM = (sg >> 1) * 16u;
        const uint sgN = (sg & 1u) * 32u;

        const bool aValid = (m0 + aRow) < p.M;
        const uint aRowBase = (m0 + aRow) * p.K + aCol;

        for (uint k0 = 0; k0 < p.K; k0 += 32u) {
            threadgroup half4 *aDst = reinterpret_cast<threadgroup half4 *>(As + aRow * SA_32 + aCol);
            if (aValid) {
                if (kInputFP16) {
                    device const half4 *aPtr = reinterpret_cast<device const half4 *>(
                        reinterpret_cast<device const half *>(A_raw) + aRowBase + k0);
                    aDst[0] = aPtr[0]; aDst[1] = aPtr[1];
                } else {
                    device const float4 *aPtr = reinterpret_cast<device const float4 *>(
                        reinterpret_cast<device const float *>(A_raw) + aRowBase + k0);
                    aDst[0] = half4(aPtr[0]); aDst[1] = half4(aPtr[1]);
                }
            } else {
                aDst[0] = half4(0.0h); aDst[1] = half4(0.0h);
            }

            device const half4 *scPtr = reinterpret_cast<device const half4 *>(scalesT + (k0 >> 5) * p.N + n0 + bN);
            device const char4 *wPtr = reinterpret_cast<device const char4 *>(WT + (k0 + bK) * p.N + n0 + bN);
            threadgroup half4 *bDst = reinterpret_cast<threadgroup half4 *>(Bs + bK * SB_64 + bN);
            bDst[0] = half4(wPtr[0]) * scPtr[0];
            bDst[1] = half4(wPtr[1]) * scPtr[1];
            bDst[2] = half4(wPtr[2]) * scPtr[2];
            bDst[3] = half4(wPtr[3]) * scPtr[3];

            threadgroup_barrier(mem_flags::mem_threadgroup);

            #pragma unroll
            for (uint kk = 0; kk < 32u; kk += 8u) {
                simdgroup_half8x8 a0, a1, b0, b1, b2, b3;
                simdgroup_load(a0, As + (sgM + 0u) * SA_32 + kk, SA_32, ulong2(0), false);
                simdgroup_load(a1, As + (sgM + 8u) * SA_32 + kk, SA_32, ulong2(0), false);
                simdgroup_load(b0, Bs + kk * SB_64 + sgN +  0u, SB_64, ulong2(0), false);
                simdgroup_load(b1, Bs + kk * SB_64 + sgN +  8u, SB_64, ulong2(0), false);
                simdgroup_load(b2, Bs + kk * SB_64 + sgN + 16u, SB_64, ulong2(0), false);
                simdgroup_load(b3, Bs + kk * SB_64 + sgN + 24u, SB_64, ulong2(0), false);
                simdgroup_multiply_accumulate(c00, a0, b0, c00); simdgroup_multiply_accumulate(c01, a0, b1, c01);
                simdgroup_multiply_accumulate(c02, a0, b2, c02); simdgroup_multiply_accumulate(c03, a0, b3, c03);
                simdgroup_multiply_accumulate(c10, a1, b0, c10); simdgroup_multiply_accumulate(c11, a1, b1, c11);
                simdgroup_multiply_accumulate(c12, a1, b2, c12); simdgroup_multiply_accumulate(c13, a1, b3, c13);
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
        }

        threadgroup float *csRow = reinterpret_cast<threadgroup float *>(smem) + sg * 256u;
        gemm_store_row4(c00, c01, c02, c03, csRow, bias, residual, C_raw, p, m0 + sgM + 0u, n0 + sgN, lane, false);
        gemm_store_row4(c10, c11, c12, c13, csRow, bias, residual, C_raw, p, m0 + sgM + 8u, n0 + sgN, lane, true);
    }

    kernel void gemm32_q4(
        device const uchar *A_raw [[buffer(0)]],
        device const uchar *WT [[buffer(1)]],
        device const half2 *scaleMinsT [[buffer(2)]],
        device const float *bias [[buffer(3)]],
        device const float *residual [[buffer(4)]],
        device uchar *C_raw [[buffer(5)]],
        constant GemmParams &p [[buffer(6)]],
        uint2 tgPos [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
        const uint n0 = tgPos.x * 64u;
        const uint m0 = tgPos.y * 32u;

        threadgroup half smem[32 * SA_32 + 32 * SB_64];
        threadgroup half *As = smem;
        threadgroup half *Bs = smem + 32 * SA_32;

        simdgroup_float8x8 c00 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c01 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c02 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c03 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c10 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c11 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c12 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c13 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);

        const uint aRow = tid >> 2;
        const uint aCol = (tid & 3u) << 3;
        const uint bK = tid >> 2;
        const uint bN = (tid & 3u) << 4;
        const uint sgM = (sg >> 1) * 16u;
        const uint sgN = (sg & 1u) * 32u;

        const bool aValid = (m0 + aRow) < p.M;
        const uint aRowBase = (m0 + aRow) * p.K + aCol;

        for (uint k0 = 0; k0 < p.K; k0 += 32u) {
            threadgroup half4 *aDst = reinterpret_cast<threadgroup half4 *>(As + aRow * SA_32 + aCol);
            if (aValid) {
                if (kInputFP16) {
                    device const half4 *aPtr = reinterpret_cast<device const half4 *>(
                        reinterpret_cast<device const half *>(A_raw) + aRowBase + k0);
                    aDst[0] = aPtr[0]; aDst[1] = aPtr[1];
                } else {
                    device const float4 *aPtr = reinterpret_cast<device const float4 *>(
                        reinterpret_cast<device const float *>(A_raw) + aRowBase + k0);
                    aDst[0] = half4(aPtr[0]); aDst[1] = half4(aPtr[1]);
                }
            } else {
                aDst[0] = half4(0.0h); aDst[1] = half4(0.0h);
            }

            device const half4 *sm4 = reinterpret_cast<device const half4 *>(scaleMinsT + (k0 >> 5) * p.N + n0 + bN);
            device const uchar4 *wPtr = reinterpret_cast<device const uchar4 *>(WT + (k0 + bK) * (p.N >> 1) + ((n0 + bN) >> 1));
            const uchar4 p0 = wPtr[0];
            const uchar4 p1 = wPtr[1];
            threadgroup half4 *bDst = reinterpret_cast<threadgroup half4 *>(Bs + bK * SB_64 + bN);
            const half4 s0 = sm4[0], s1 = sm4[1], s2 = sm4[2], s3 = sm4[3];
            const half4 s4 = sm4[4], s5 = sm4[5], s6 = sm4[6], s7 = sm4[7];
            bDst[0] = half4(p0.x & 15u, p0.x >> 4, p0.y & 15u, p0.y >> 4) * half4(s0.x, s0.z, s1.x, s1.z) + half4(s0.y, s0.w, s1.y, s1.w);
            bDst[1] = half4(p0.z & 15u, p0.z >> 4, p0.w & 15u, p0.w >> 4) * half4(s2.x, s2.z, s3.x, s3.z) + half4(s2.y, s2.w, s3.y, s3.w);
            bDst[2] = half4(p1.x & 15u, p1.x >> 4, p1.y & 15u, p1.y >> 4) * half4(s4.x, s4.z, s5.x, s5.z) + half4(s4.y, s4.w, s5.y, s5.w);
            bDst[3] = half4(p1.z & 15u, p1.z >> 4, p1.w & 15u, p1.w >> 4) * half4(s6.x, s6.z, s7.x, s7.z) + half4(s6.y, s6.w, s7.y, s7.w);

            threadgroup_barrier(mem_flags::mem_threadgroup);

            #pragma unroll
            for (uint kk = 0; kk < 32u; kk += 8u) {
                simdgroup_half8x8 a0, a1, b0, b1, b2, b3;
                simdgroup_load(a0, As + (sgM + 0u) * SA_32 + kk, SA_32, ulong2(0), false);
                simdgroup_load(a1, As + (sgM + 8u) * SA_32 + kk, SA_32, ulong2(0), false);
                simdgroup_load(b0, Bs + kk * SB_64 + sgN +  0u, SB_64, ulong2(0), false);
                simdgroup_load(b1, Bs + kk * SB_64 + sgN +  8u, SB_64, ulong2(0), false);
                simdgroup_load(b2, Bs + kk * SB_64 + sgN + 16u, SB_64, ulong2(0), false);
                simdgroup_load(b3, Bs + kk * SB_64 + sgN + 24u, SB_64, ulong2(0), false);
                simdgroup_multiply_accumulate(c00, a0, b0, c00); simdgroup_multiply_accumulate(c01, a0, b1, c01);
                simdgroup_multiply_accumulate(c02, a0, b2, c02); simdgroup_multiply_accumulate(c03, a0, b3, c03);
                simdgroup_multiply_accumulate(c10, a1, b0, c10); simdgroup_multiply_accumulate(c11, a1, b1, c11);
                simdgroup_multiply_accumulate(c12, a1, b2, c12); simdgroup_multiply_accumulate(c13, a1, b3, c13);
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
        }

        threadgroup float *csRow = reinterpret_cast<threadgroup float *>(smem) + sg * 256u;
        gemm_store_row4(c00, c01, c02, c03, csRow, bias, residual, C_raw, p, m0 + sgM + 0u, n0 + sgN, lane, false);
        gemm_store_row4(c10, c11, c12, c13, csRow, bias, residual, C_raw, p, m0 + sgM + 8u, n0 + sgN, lane, true);
    }

    // --- 2-simdgroup 16x32 FP16 GEMM: saturates GPU cores for narrow N=64 Mamba xProj! ---
    kernel void gemm16_n32_fp16(
        device const half *A [[buffer(0)]],
        device const half *WT [[buffer(1)]],
        device float *C [[buffer(2)]],
        constant GemmParams &p [[buffer(3)]],
        uint2 tgPos [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
        const uint n0 = tgPos.x * 32u;
        const uint m0 = tgPos.y * 16u;

        threadgroup half smem[16 * SA_32 + 32 * SB_32]; // 3,840 bytes
        threadgroup half *As = smem;
        threadgroup half *Bs = smem + 16 * SA_32;

        simdgroup_float8x8 c0 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c1 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c2 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 c3 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);

        const uint aRow = tid >> 2;          // 0..15
        const uint aCol = (tid & 3u) << 3;   // 0, 8, 16, 24
        const uint bK = tid >> 1;            // 0..31
        const uint bN = (tid & 1u) << 4;     // 0, 16
        const uint sgM = sg * 8u;            // 0, 8

        const bool aValid = (m0 + aRow) < p.M;
        const uint aRowBase = (m0 + aRow) * p.K + aCol;

        for (uint k0 = 0; k0 < p.K; k0 += 32u) {
            threadgroup half4 *aDst = reinterpret_cast<threadgroup half4 *>(As + aRow * SA_32 + aCol);
            if (aValid) {
                device const half4 *aPtr = reinterpret_cast<device const half4 *>(A + aRowBase + k0);
                aDst[0] = aPtr[0];
                aDst[1] = aPtr[1];
            } else {
                aDst[0] = half4(0.0h);
                aDst[1] = half4(0.0h);
            }

            device const half4 *wPtr = reinterpret_cast<device const half4 *>(WT + (k0 + bK) * p.N + n0 + bN);
            threadgroup half4 *bDst = reinterpret_cast<threadgroup half4 *>(Bs + bK * SB_32 + bN);
            bDst[0] = wPtr[0]; bDst[1] = wPtr[1]; bDst[2] = wPtr[2]; bDst[3] = wPtr[3];

            threadgroup_barrier(mem_flags::mem_threadgroup);

            #pragma unroll
            for (uint kk = 0; kk < 32u; kk += 8u) {
                simdgroup_half8x8 a0, b0, b1, b2, b3;
                simdgroup_load(a0, As + sgM * SA_32 + kk, SA_32, ulong2(0), false);
                simdgroup_load(b0, Bs + kk * SB_32 +  0u, SB_32, ulong2(0), false);
                simdgroup_load(b1, Bs + kk * SB_32 +  8u, SB_32, ulong2(0), false);
                simdgroup_load(b2, Bs + kk * SB_32 + 16u, SB_32, ulong2(0), false);
                simdgroup_load(b3, Bs + kk * SB_32 + 24u, SB_32, ulong2(0), false);
                simdgroup_multiply_accumulate(c0, a0, b0, c0);
                simdgroup_multiply_accumulate(c1, a0, b1, c1);
                simdgroup_multiply_accumulate(c2, a0, b2, c2);
                simdgroup_multiply_accumulate(c3, a0, b3, c3);
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
        }

        threadgroup float *csRow = reinterpret_cast<threadgroup float *>(smem) + sg * 256u;
        simdgroup_store(c0, csRow +  0u, 32);
        simdgroup_store(c1, csRow +  8u, 32);
        simdgroup_store(c2, csRow + 16u, 32);
        simdgroup_store(c3, csRow + 24u, 32);
        simdgroup_barrier(mem_flags::mem_threadgroup);

        const uint rLocal = lane >> 2;
        const uint cLocal = (lane & 3u) << 3;
        const uint m = m0 + sgM + rLocal;
        if (m < p.M) {
            const uint n = n0 + cLocal;
            if (n + 7u < p.N) {
                const uint outIdx = m * p.outStride + n;
                *reinterpret_cast<device float4 *>(C + outIdx) = *reinterpret_cast<threadgroup float4 *>(csRow + rLocal * 32u + cLocal);
                *reinterpret_cast<device float4 *>(C + outIdx + 4u) = *reinterpret_cast<threadgroup float4 *>(csRow + rLocal * 32u + cLocal + 4u);
            }
        }
    }

    // -------------------------------------------------------------------------
    // FlashAttention-2 simdgroup_matrix Time Attention:
    // - 16-frame fine-grained KV pages (minimal physical slack!)
    // - Coalesced Split 4+2 bit Q6 layout (zero 3-byte unaligned loads!)
    // - <16 KB aliased threadgroup memory (2x occupancy!) + bank-conflict-free KV_s[64][72]
    // - FP16 QKV input + FP16 output
    // -------------------------------------------------------------------------

    constant uint KV_PAGE_FRAMES = 16u;
    constant uint KV_PAGE_SHIFT = 4u;
    constant uint KV_PAGE_MASK = 15u;
    constant uint KV_STRIDE = 72u;

    struct KVPagePtrs {
        device uchar *keys;
        device uchar *values;
    };

    struct TimeAttnParams {
        uint T;
        uint frameOffset;
        uint count;
        uint startPos;
        uint windowFrames;
        uint capMask;
        uint bands;
        uint heads;
        uint exclusive;
    };

    inline float2 rope_rotate(float2 v, float2 cs) {
        return float2(v.x * cs.x - v.y * cs.y, v.x * cs.y + v.y * cs.x);
    }

    inline void kv_store_fp16(device uchar *base, uint vecIdx, uint totalHeads, ushort lane, float2 val) {
        (void)totalHeads;
        device half *dst = reinterpret_cast<device half *>(base + (vecIdx << 7));
        dst[lane] = half(val.x);
        dst[lane + 32u] = half(val.y);
    }
    inline half2 kv_load_fp16(device const uchar *base, uint vecIdx, uint totalHeads, ushort lane) {
        (void)totalHeads;
        device const half *src = reinterpret_cast<device const half *>(base + (vecIdx << 7));
        return half2(src[lane], src[lane + 32u]);
    }

    inline void kv_store_q8(device uchar *base, uint vecIdx, uint totalHeads, ushort lane, float2 val) {
        float m = max(fabs(val.x), fabs(val.y));
        m = max(m, simd_shuffle_xor(m, 1));
        m = max(m, simd_shuffle_xor(m, 2));
        m = max(m, simd_shuffle_xor(m, 4));
        m = max(m, simd_shuffle_xor(m, 8));
        const half sc16 = half(max(m / 127.0f, 1.0e-7f));
        const float invSc = 1.0f / float(sc16);
        device char *q = reinterpret_cast<device char *>(base + (vecIdx << 6));
        q[lane] = char(clamp(rint(val.x * invSc), -127.0f, 127.0f));
        q[lane + 32u] = char(clamp(rint(val.y * invSc), -127.0f, 127.0f));
        if ((lane & 15u) == 0u) {
            reinterpret_cast<device half *>(base + (totalHeads << 6))[(vecIdx << 1) + (lane >> 4)] = sc16;
        }
    }
    inline half2 kv_load_q8(device const uchar *base, uint vecIdx, uint totalHeads, ushort lane) {
        device const char *q = reinterpret_cast<device const char *>(base + (vecIdx << 6));
        const half sc = reinterpret_cast<device const half *>(base + (totalHeads << 6))[(vecIdx << 1) + (lane >> 4)];
        return half2(half(q[lane]), half(q[lane + 32u])) * sc;
    }

    // Planar SoA Split 4+2 Q6 layout (32B lo-plane + 16B hi-plane + 4B scale-plane = 52B/head!)
    // 100% power-of-2 aligned per plane, zero integer multiply, 8 consecutive keys share 1 hi cache line!
    inline void kv_store_q6(device uchar *base, uint vecIdx, uint totalHeads, ushort lane, float2 val) {
        float m = max(fabs(val.x), fabs(val.y));
        m = max(m, simd_shuffle_xor(m, 1));
        m = max(m, simd_shuffle_xor(m, 2));
        m = max(m, simd_shuffle_xor(m, 4));
        m = max(m, simd_shuffle_xor(m, 8));
        const half sc16 = half(max(m / 31.0f, 1.0e-7f));
        const float invSc = 1.0f / float(sc16);
        const uint qx = uint(int(clamp(rint(val.x * invSc), -31.0f, 31.0f)) + 32);
        const uint qy = uint(int(clamp(rint(val.y * invSc), -31.0f, 31.0f)) + 32);
        base[(vecIdx << 5) + lane] = uchar((qx & 15u) | ((qy & 15u) << 4));
        const uint hiNib = ((qx >> 4) & 3u) | (((qy >> 4) & 3u) << 2);
        const uint partnerHi = simd_shuffle_xor(hiNib, 1);
        if ((lane & 1u) == 0u) {
            base[(totalHeads << 5) + (vecIdx << 4) + (lane >> 1)] = uchar(hiNib | (partnerHi << 4));
        }
        if ((lane & 15u) == 0u) {
            reinterpret_cast<device half *>(base + totalHeads * 48u)[(vecIdx << 1) + (lane >> 4)] = sc16;
        }
    }
    inline half2 kv_load_q6(device const uchar *base, uint vecIdx, uint totalHeads, ushort lane) {
        const uint lo = uint(base[(vecIdx << 5) + lane]);
        const uint hiByte = uint(base[(totalHeads << 5) + (vecIdx << 4) + (lane >> 1)]);
        const uint hiNib = (lane & 1u) == 0u ? (hiByte & 15u) : (hiByte >> 4);
        const int qx = int((lo & 15u) | ((hiNib & 3u) << 4)) - 32;
        const int qy = int((lo >> 4)  | ((hiNib >> 2) << 4)) - 32;
        const half sc = reinterpret_cast<device const half *>(base + totalHeads * 48u)[(vecIdx << 1) + (lane >> 4)];
        return half2(half(qx), half(qy)) * sc;
    }

    // Planar SoA Split 4+1 Q5 layout (32B lo-plane + 8B simd_ballot hi-1bit + 4B scale-plane = 44B/head!)
    inline void kv_store_q5(device uchar *base, uint vecIdx, uint totalHeads, ushort lane, float2 val) {
        float m = max(fabs(val.x), fabs(val.y));
        m = max(m, simd_shuffle_xor(m, 1));
        m = max(m, simd_shuffle_xor(m, 2));
        m = max(m, simd_shuffle_xor(m, 4));
        m = max(m, simd_shuffle_xor(m, 8));
        const half sc16 = half(max(m / 15.0f, 1.0e-7f));
        const float invSc = 1.0f / float(sc16);
        const uint qx = uint(int(clamp(rint(val.x * invSc), -15.0f, 15.0f)) + 16);
        const uint qy = uint(int(clamp(rint(val.y * invSc), -15.0f, 15.0f)) + 16);
        base[(vecIdx << 5) + lane] = uchar((qx & 15u) | ((qy & 15u) << 4));
        const simd_vote::vote_t voteX = simd_vote::vote_t(simd_ballot((qx & 16u) != 0u));
        const simd_vote::vote_t voteY = simd_vote::vote_t(simd_ballot((qy & 16u) != 0u));
        if (lane == 0u) {
            reinterpret_cast<device uint2 *>(base + (totalHeads << 5))[vecIdx] = uint2(uint(voteX), uint(voteY));
        }
        if ((lane & 15u) == 0u) {
            reinterpret_cast<device half *>(base + totalHeads * 40u)[(vecIdx << 1) + (lane >> 4)] = sc16;
        }
    }
    inline half2 kv_load_q5(device const uchar *base, uint vecIdx, uint totalHeads, ushort lane) {
        const uint lo = uint(base[(vecIdx << 5) + lane]);
        const uint2 hiBits = reinterpret_cast<device const uint2 *>(base + (totalHeads << 5))[vecIdx];
        const int qx = int((lo & 15u) | (((hiBits.x >> lane) & 1u) << 4)) - 16;
        const int qy = int((lo >> 4)  | (((hiBits.y >> lane) & 1u) << 4)) - 16;
        const half sc = reinterpret_cast<device const half *>(base + totalHeads * 40u)[(vecIdx << 1) + (lane >> 4)];
        return half2(half(qx), half(qy)) * sc;
    }

    inline void kv_store_q4(device uchar *base, uint vecIdx, uint totalHeads, ushort lane, float2 val) {
        float mn = min(val.x, val.y);
        float mx = max(val.x, val.y);
        mn = min(mn, simd_shuffle_xor(mn, 1)); mx = max(mx, simd_shuffle_xor(mx, 1));
        mn = min(mn, simd_shuffle_xor(mn, 2)); mx = max(mx, simd_shuffle_xor(mx, 2));
        mn = min(mn, simd_shuffle_xor(mn, 4)); mx = max(mx, simd_shuffle_xor(mx, 4));
        mn = min(mn, simd_shuffle_xor(mn, 8)); mx = max(mx, simd_shuffle_xor(mx, 8));
        const half sc16 = half(max((mx - mn) / 15.0f, 1.0e-7f));
        const half mn16 = half(mn);
        const float invSc = 1.0f / float(sc16);
        const float effMn = float(mn16);
        const uint qx = uint(clamp(rint((val.x - effMn) * invSc), 0.0f, 15.0f));
        const uint qy = uint(clamp(rint((val.y - effMn) * invSc), 0.0f, 15.0f));
        base[(vecIdx << 5) + lane] = uchar(qx | (qy << 4));
        if ((lane & 15u) == 0u) {
            reinterpret_cast<device half2 *>(base + (totalHeads << 5))[(vecIdx << 1) + (lane >> 4)] = half2(sc16, mn16);
        }
    }
    inline half2 kv_load_q4(device const uchar *base, uint vecIdx, uint totalHeads, ushort lane) {
        const uchar b = base[(vecIdx << 5) + lane];
        const half2 sm = reinterpret_cast<device const half2 *>(base + (totalHeads << 5))[(vecIdx << 1) + (lane >> 4)];
        return half2(half(b & 15u), half(b >> 4)) * sm.x + sm.y;
    }

    #define DEFINE_TIME_ATTN_KERNEL(NAME, STORE_FN, LOAD_FN) \
    kernel void NAME( \
        device const half *qkv [[buffer(0)]], \
        constant KVPagePtrs *pages [[buffer(1)]], \
        device const float *ropeCS [[buffer(2)]], \
        device half *output [[buffer(3)]], \
        constant TimeAttnParams &p [[buffer(4)]], \
        uint tgId [[threadgroup_position_in_grid]], \
        uint tid [[thread_index_in_threadgroup]], \
        ushort lane [[thread_index_in_simdgroup]], \
        ushort sg [[simdgroup_index_in_threadgroup]]) { \
        const uint row = tgId; \
        const uint band = row / p.heads; \
        const uint head = row % p.heads; \
        const uint width = p.heads * 64u; \
        const uint col = head * 64u + lane; \
        const uint count = p.count; \
        \
        /* 14,432 bytes total (< 16 KB -> 2x GPU occupancy!) */ \
        threadgroup half KV_s[64 * KV_STRIDE]; \
        threadgroup float O_s[8][64]; \
        threadgroup float tmp8x64[8][64]; /* shared by Q_s, S_s, and Cs */ \
        threadgroup half P_s[8][64]; \
        threadgroup float M_s[8]; \
        threadgroup float L_s[8]; \
        threadgroup float R_s[8]; \
        \
        O_s[0][tid * 2u] = 0.0f; \
        O_s[0][tid * 2u + 1u] = 0.0f; \
        if (tid < 8u) { \
            M_s[tid] = -INFINITY; \
            L_s[tid] = 0.0f; \
            R_s[tid] = 1.0f; \
        } \
        \
        threadgroup half *Q_s = reinterpret_cast<threadgroup half *>(tmp8x64); \
        if (sg < count) { \
            const uint tok = band * p.T + (p.frameOffset + sg); \
            const uint qkvOff = tok * (3u * width) + col; \
            const float2 cs = float2(ropeCS[sg * 64u + lane], ropeCS[sg * 64u + 32u + lane]); \
            const float2 qRot = rope_rotate(float2(float(qkv[qkvOff]), float(qkv[qkvOff + 32u])), cs); \
            const float2 kRot = rope_rotate(float2(float(qkv[qkvOff + width]), float(qkv[qkvOff + width + 32u])), cs); \
            const float2 vCur = float2(float(qkv[qkvOff + 2u * width]), float(qkv[qkvOff + 2u * width + 32u])); \
            Q_s[sg * 64u + lane] = half(qRot.x); \
            Q_s[sg * 64u + lane + 32u] = half(qRot.y); \
            const uint slot = (p.startPos + sg) & p.capMask; \
            const uint pageIdx = slot >> KV_PAGE_SHIFT; \
            const uint vecIdx = row * KV_PAGE_FRAMES + (slot & KV_PAGE_MASK); \
            const uint totalHeads = p.bands * p.heads * KV_PAGE_FRAMES; \
            const KVPagePtrs pg = pages[pageIdx]; \
            STORE_FN(pg.keys, vecIdx, totalHeads, lane, kRot); \
            STORE_FN(pg.values, vecIdx, totalHeads, lane, vCur); \
        } else { \
            Q_s[sg * 64u + lane] = 0.0h; \
            Q_s[sg * 64u + lane + 32u] = 0.0h; \
        } \
        threadgroup_barrier(mem_flags::mem_device | mem_flags::mem_threadgroup); \
        \
        simdgroup_half8x8 q0, q1, q2, q3, q4, q5, q6, q7; \
        simdgroup_load(q0, Q_s +  0u, 64, ulong2(0), false); \
        simdgroup_load(q1, Q_s +  8u, 64, ulong2(0), false); \
        simdgroup_load(q2, Q_s + 16u, 64, ulong2(0), false); \
        simdgroup_load(q3, Q_s + 24u, 64, ulong2(0), false); \
        simdgroup_load(q4, Q_s + 32u, 64, ulong2(0), false); \
        simdgroup_load(q5, Q_s + 40u, 64, ulong2(0), false); \
        simdgroup_load(q6, Q_s + 48u, 64, ulong2(0), false); \
        simdgroup_load(q7, Q_s + 56u, 64, ulong2(0), false); \
        threadgroup_barrier(mem_flags::mem_threadgroup); \
        \
        const uint totalHeads = p.bands * p.heads * KV_PAGE_FRAMES; \
        const uint minLo = (p.startPos + 1u > p.windowFrames) ? (p.startPos + 1u - p.windowFrames) : 0u; \
        const uint tileStart = minLo & ~7u; /* 8-aligned -> all 8 keys per sg guaranteed on ONE 16-frame page! */ \
        const uint endPos = p.startPos + count; \
        const uint qRow = sg; \
        const uint qPos = p.startPos + qRow; \
        const uint qLo = (qPos + 1u > p.windowFrames) ? (qPos + 1u - p.windowFrames) : 0u; \
        const uint kBase = sg * 8u; \
        const uint d0 = sg * 8u; \
        const uint rLocal = lane >> 2; \
        const uint cLocal = (lane & 3u) << 1; \
        \
        for (uint tilePos = tileStart; tilePos < endPos; tilePos += 64u) { \
            const uint tileLen = min(64u, endPos - tilePos); \
            const bool sgHasKeys = (kBase < tileLen); \
            const uint slot0 = (tilePos + kBase) & p.capMask; \
            const KVPagePtrs sgPage = sgHasKeys ? pages[slot0 >> KV_PAGE_SHIFT] : KVPagePtrs{nullptr, nullptr}; \
            const uint vecBase = row * KV_PAGE_FRAMES + (slot0 & KV_PAGE_MASK); \
            for (uint i = 0; i < 8u; ++i) { \
                const uint k = kBase + i; \
                if (k < tileLen) { \
                    const half2 kv = LOAD_FN(sgPage.keys, vecBase + i, totalHeads, lane); \
                    KV_s[k * KV_STRIDE + lane] = kv.x; \
                    KV_s[k * KV_STRIDE + lane + 32u] = kv.y; \
                } else { \
                    KV_s[k * KV_STRIDE + lane] = 0.0h; \
                    KV_s[k * KV_STRIDE + lane + 32u] = 0.0h; \
                } \
            } \
            simdgroup_barrier(mem_flags::mem_threadgroup); \
            \
            simdgroup_float8x8 sAcc = make_filled_simdgroup_matrix<float, 8, 8>(0.0f); \
            simdgroup_half8x8 kFrag; \
            simdgroup_load(kFrag, KV_s + kBase * KV_STRIDE +  0u, KV_STRIDE, ulong2(0), true); simdgroup_multiply_accumulate(sAcc, q0, kFrag, sAcc); \
            simdgroup_load(kFrag, KV_s + kBase * KV_STRIDE +  8u, KV_STRIDE, ulong2(0), true); simdgroup_multiply_accumulate(sAcc, q1, kFrag, sAcc); \
            simdgroup_load(kFrag, KV_s + kBase * KV_STRIDE + 16u, KV_STRIDE, ulong2(0), true); simdgroup_multiply_accumulate(sAcc, q2, kFrag, sAcc); \
            simdgroup_load(kFrag, KV_s + kBase * KV_STRIDE + 24u, KV_STRIDE, ulong2(0), true); simdgroup_multiply_accumulate(sAcc, q3, kFrag, sAcc); \
            simdgroup_load(kFrag, KV_s + kBase * KV_STRIDE + 32u, KV_STRIDE, ulong2(0), true); simdgroup_multiply_accumulate(sAcc, q4, kFrag, sAcc); \
            simdgroup_load(kFrag, KV_s + kBase * KV_STRIDE + 40u, KV_STRIDE, ulong2(0), true); simdgroup_multiply_accumulate(sAcc, q5, kFrag, sAcc); \
            simdgroup_load(kFrag, KV_s + kBase * KV_STRIDE + 48u, KV_STRIDE, ulong2(0), true); simdgroup_multiply_accumulate(sAcc, q6, kFrag, sAcc); \
            simdgroup_load(kFrag, KV_s + kBase * KV_STRIDE + 56u, KV_STRIDE, ulong2(0), true); simdgroup_multiply_accumulate(sAcc, q7, kFrag, sAcc); \
            simdgroup_store(sAcc, &tmp8x64[0][kBase], 64); \
            threadgroup_barrier(mem_flags::mem_threadgroup); \
            \
            const uint pos0 = tilePos + lane; \
            const uint pos1 = tilePos + lane + 32u; \
            const bool v0 = (qRow < count) && (lane < tileLen) && (pos0 >= qLo) && (pos0 <= qPos); \
            const bool v1 = (qRow < count) && ((lane + 32u) < tileLen) && (pos1 >= qLo) && (pos1 <= qPos); \
            const float s0 = v0 ? (tmp8x64[qRow][lane] * 0.125f) : -INFINITY; \
            const float s1 = v1 ? (tmp8x64[qRow][lane + 32u] * 0.125f) : -INFINITY; \
            const float rMax = simd_max(max(s0, s1)); \
            const float oldM = M_s[qRow]; \
            const float newM = max(oldM, rMax); \
            const float p0 = v0 ? fast::exp(s0 - newM) : 0.0f; \
            const float p1 = v1 ? fast::exp(s1 - newM) : 0.0f; \
            P_s[qRow][lane] = half(p0); \
            P_s[qRow][lane + 32u] = half(p1); \
            const float rSum = simd_sum(p0 + p1); \
            if (lane == 0u) { \
                const float resc = (oldM == -INFINITY) ? 0.0f : fast::exp(oldM - newM); \
                M_s[qRow] = newM; \
                L_s[qRow] = L_s[qRow] * resc + rSum; \
                R_s[qRow] = resc; \
            } \
            \
            for (uint i = 0; i < 8u; ++i) { \
                const uint k = kBase + i; \
                if (k < tileLen) { \
                    const half2 vv = LOAD_FN(sgPage.values, vecBase + i, totalHeads, lane); \
                    KV_s[k * KV_STRIDE + lane] = vv.x; \
                    KV_s[k * KV_STRIDE + lane + 32u] = vv.y; \
                } else { \
                    KV_s[k * KV_STRIDE + lane] = 0.0h; \
                    KV_s[k * KV_STRIDE + lane + 32u] = 0.0h; \
                } \
            } \
            threadgroup_barrier(mem_flags::mem_threadgroup); \
            \
            simdgroup_float8x8 pv = make_filled_simdgroup_matrix<float, 8, 8>(0.0f); \
            for (uint kk = 0; kk < 64u; kk += 8u) { \
                simdgroup_half8x8 pf, vf; \
                simdgroup_load(pf, &P_s[0][kk], 64, ulong2(0), false); \
                simdgroup_load(vf, KV_s + kk * KV_STRIDE + d0, KV_STRIDE, ulong2(0), false); \
                simdgroup_multiply_accumulate(pv, pf, vf, pv); \
            } \
            const float rescR = R_s[rLocal]; \
            simdgroup_store(pv, tmp8x64[sg], 8); \
            simdgroup_barrier(mem_flags::mem_threadgroup); \
            O_s[rLocal][d0 + cLocal]      = O_s[rLocal][d0 + cLocal]      * rescR + tmp8x64[sg][rLocal * 8u + cLocal]; \
            O_s[rLocal][d0 + cLocal + 1u] = O_s[rLocal][d0 + cLocal + 1u] * rescR + tmp8x64[sg][rLocal * 8u + cLocal + 1u]; \
            threadgroup_barrier(mem_flags::mem_threadgroup); \
        } \
        \
        if (sg < count) { \
            const float invL = 1.0f / L_s[sg]; \
            float2 o = float2(O_s[sg][lane], O_s[sg][lane + 32u]) * invL; \
            const uint tok = band * p.T + (p.frameOffset + sg); \
            if (p.exclusive) { \
                const uint qkvOff = tok * (3u * width) + col; \
                const float2 v = float2(float(qkv[qkvOff + 2u * width]), float(qkv[qkvOff + 2u * width + 32u])); \
                const float coeff = simd_sum(o.x * v.x + o.y * v.y) / max(1.0e-6f, simd_sum(v.x * v.x + v.y * v.y)); \
                o -= coeff * v; \
            } \
            output[tok * width + col] = half(o.x); \
            output[tok * width + col + 32u] = half(o.y); \
        } \
    }

    DEFINE_TIME_ATTN_KERNEL(time_attn_fp16, kv_store_fp16, kv_load_fp16)
    DEFINE_TIME_ATTN_KERNEL(time_attn_q8,   kv_store_q8,   kv_load_q8)
    DEFINE_TIME_ATTN_KERNEL(time_attn_q6,   kv_store_q6,   kv_load_q6)
    DEFINE_TIME_ATTN_KERNEL(time_attn_q5,   kv_store_q5,   kv_load_q5)
    DEFINE_TIME_ATTN_KERNEL(time_attn_q4,   kv_store_q4,   kv_load_q4)

    // -------------------------------------------------------------------------
    // Hardware simdgroup_matrix Band Attention (6 simdgroups = 192 threads, <16 KB smem!)
    // Full 46-band self-attention per (frame, head) in 1 single matrix pass!
    // -------------------------------------------------------------------------

    struct BandAttnParams {
        uint T;
        uint bands;
        uint heads;
    };

    constant uint BA_STRIDE = 68u; // padded from 64 halfs -> 15,744 B total smem (< 16 KB!)

    kernel void band_attention(
        device const half *qkv [[buffer(0)]],
        device half *output [[buffer(1)]],
        constant BandAttnParams &p [[buffer(2)]],
        uint2 tgPos [[threadgroup_position_in_grid]],
        ushort lane [[thread_index_in_simdgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
        const uint t = tgPos.x;
        const uint head = tgPos.y;
        const uint width = p.heads * 64u;
        const uint col = head * 64u + lane;

        threadgroup half KV_s[48 * BA_STRIDE]; // 6,528 B
        threadgroup float S_s[48][48];         // 9,216 B (aliases Q_s, then P_s + Cs!)
        threadgroup half *Q_s = reinterpret_cast<threadgroup half *>(S_s);

        // 1. Load Q into Q_s and K into KV_s
        for (uint b = sg; b < 48u; b += 6u) {
            if (b < p.bands) {
                const uint base = (b * p.T + t) * (3u * width) + col;
                Q_s[b * BA_STRIDE + lane]        = qkv[base];
                Q_s[b * BA_STRIDE + lane + 32u]  = qkv[base + 32u];
                KV_s[b * BA_STRIDE + lane]       = qkv[base + width];
                KV_s[b * BA_STRIDE + lane + 32u] = qkv[base + width + 32u];
            } else {
                Q_s[b * BA_STRIDE + lane]        = 0.0h;
                Q_s[b * BA_STRIDE + lane + 32u]  = 0.0h;
                KV_s[b * BA_STRIDE + lane]       = 0.0h;
                KV_s[b * BA_STRIDE + lane + 32u] = 0.0h;
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        // 2. Each simdgroup preloads its 8 query bands into registers
        const uint qBase = sg * 8u;
        simdgroup_half8x8 q0, q1, q2, q3, q4, q5, q6, q7;
        simdgroup_load(q0, Q_s + qBase * BA_STRIDE +  0u, BA_STRIDE, ulong2(0), false);
        simdgroup_load(q1, Q_s + qBase * BA_STRIDE +  8u, BA_STRIDE, ulong2(0), false);
        simdgroup_load(q2, Q_s + qBase * BA_STRIDE + 16u, BA_STRIDE, ulong2(0), false);
        simdgroup_load(q3, Q_s + qBase * BA_STRIDE + 24u, BA_STRIDE, ulong2(0), false);
        simdgroup_load(q4, Q_s + qBase * BA_STRIDE + 32u, BA_STRIDE, ulong2(0), false);
        simdgroup_load(q5, Q_s + qBase * BA_STRIDE + 40u, BA_STRIDE, ulong2(0), false);
        simdgroup_load(q6, Q_s + qBase * BA_STRIDE + 48u, BA_STRIDE, ulong2(0), false);
        simdgroup_load(q7, Q_s + qBase * BA_STRIDE + 56u, BA_STRIDE, ulong2(0), false);
        threadgroup_barrier(mem_flags::mem_threadgroup);

        // 3. Compute S[qBase..qBase+7, 0..47] = Q @ K^T via hardware matrix units
        #pragma unroll
        for (uint kb = 0; kb < 48u; kb += 8u) {
            simdgroup_float8x8 sAcc = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
            simdgroup_half8x8 kFrag;
            simdgroup_load(kFrag, KV_s + kb * BA_STRIDE +  0u, BA_STRIDE, ulong2(0), true); simdgroup_multiply_accumulate(sAcc, q0, kFrag, sAcc);
            simdgroup_load(kFrag, KV_s + kb * BA_STRIDE +  8u, BA_STRIDE, ulong2(0), true); simdgroup_multiply_accumulate(sAcc, q1, kFrag, sAcc);
            simdgroup_load(kFrag, KV_s + kb * BA_STRIDE + 16u, BA_STRIDE, ulong2(0), true); simdgroup_multiply_accumulate(sAcc, q2, kFrag, sAcc);
            simdgroup_load(kFrag, KV_s + kb * BA_STRIDE + 24u, BA_STRIDE, ulong2(0), true); simdgroup_multiply_accumulate(sAcc, q3, kFrag, sAcc);
            simdgroup_load(kFrag, KV_s + kb * BA_STRIDE + 32u, BA_STRIDE, ulong2(0), true); simdgroup_multiply_accumulate(sAcc, q4, kFrag, sAcc);
            simdgroup_load(kFrag, KV_s + kb * BA_STRIDE + 40u, BA_STRIDE, ulong2(0), true); simdgroup_multiply_accumulate(sAcc, q5, kFrag, sAcc);
            simdgroup_load(kFrag, KV_s + kb * BA_STRIDE + 48u, BA_STRIDE, ulong2(0), true); simdgroup_multiply_accumulate(sAcc, q6, kFrag, sAcc);
            simdgroup_load(kFrag, KV_s + kb * BA_STRIDE + 56u, BA_STRIDE, ulong2(0), true); simdgroup_multiply_accumulate(sAcc, q7, kFrag, sAcc);
            simdgroup_store(sAcc, &S_s[qBase][kb], 48);
        }
        simdgroup_barrier(mem_flags::mem_threadgroup);

        // 4. In-place softmax within each simdgroup's 8x48 float block -> first half holds P_sg[8][48] halfs
        threadgroup half *P_sg = reinterpret_cast<threadgroup half *>(&S_s[qBase][0]);
        for (uint r = 0; r < 8u; ++r) {
            const uint qb = qBase + r;
            const bool v0 = (lane < p.bands);
            const bool v1 = ((lane + 32u) < p.bands);
            const float s0 = v0 ? (S_s[qb][lane] * 0.125f) : -INFINITY;
            const float s1 = v1 ? (S_s[qb][lane + 32u] * 0.125f) : -INFINITY;
            const float rMax = simd_max(max(s0, s1));
            const float e0 = v0 ? fast::exp(s0 - rMax) : 0.0f;
            const float e1 = v1 ? fast::exp(s1 - rMax) : 0.0f;
            const float invSum = 1.0f / simd_sum(e0 + e1);
            simdgroup_barrier(mem_flags::mem_threadgroup);
            P_sg[r * 48u + lane] = half(e0 * invSum);
            if (lane < 16u) {
                P_sg[r * 48u + lane + 32u] = half(e1 * invSum);
            }
        }

        // 5. Load V into KV_s (reuse K buffer!)
        threadgroup_barrier(mem_flags::mem_threadgroup);
        for (uint b = sg; b < 48u; b += 6u) {
            if (b < p.bands) {
                const uint base = (b * p.T + t) * (3u * width) + col;
                KV_s[b * BA_STRIDE + lane]       = qkv[base + 2u * width];
                KV_s[b * BA_STRIDE + lane + 32u] = qkv[base + 2u * width + 32u];
            } else {
                KV_s[b * BA_STRIDE + lane]       = 0.0h;
                KV_s[b * BA_STRIDE + lane + 32u] = 0.0h;
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        // 6. Compute O[qBase..qBase+7, 0..63] = P_sg @ V and write FP16 output
        // Second half of S_s[qBase..qBase+7] is free (768 B >= 256 B needed for 8x8 tile!)
        threadgroup float *Cs_sg = &S_s[qBase + 4u][0];
        const uint rLocal = lane >> 2;
        const uint cLocal = (lane & 3u) << 1;
        const uint qb = qBase + rLocal;
        const uint outRowBase = (qb * p.T + t) * width + head * 64u;

        simdgroup_half8x8 p0, p1, p2, p3, p4, p5;
        simdgroup_load(p0, P_sg +  0u, 48, ulong2(0), false);
        simdgroup_load(p1, P_sg +  8u, 48, ulong2(0), false);
        simdgroup_load(p2, P_sg + 16u, 48, ulong2(0), false);
        simdgroup_load(p3, P_sg + 24u, 48, ulong2(0), false);
        simdgroup_load(p4, P_sg + 32u, 48, ulong2(0), false);
        simdgroup_load(p5, P_sg + 40u, 48, ulong2(0), false);

        #pragma unroll
        for (uint d0 = 0; d0 < 64u; d0 += 8u) {
            simdgroup_float8x8 oAcc = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
            simdgroup_half8x8 vFrag;
            simdgroup_load(vFrag, KV_s +  0u * BA_STRIDE + d0, BA_STRIDE, ulong2(0), false); simdgroup_multiply_accumulate(oAcc, p0, vFrag, oAcc);
            simdgroup_load(vFrag, KV_s +  8u * BA_STRIDE + d0, BA_STRIDE, ulong2(0), false); simdgroup_multiply_accumulate(oAcc, p1, vFrag, oAcc);
            simdgroup_load(vFrag, KV_s + 16u * BA_STRIDE + d0, BA_STRIDE, ulong2(0), false); simdgroup_multiply_accumulate(oAcc, p2, vFrag, oAcc);
            simdgroup_load(vFrag, KV_s + 24u * BA_STRIDE + d0, BA_STRIDE, ulong2(0), false); simdgroup_multiply_accumulate(oAcc, p3, vFrag, oAcc);
            simdgroup_load(vFrag, KV_s + 32u * BA_STRIDE + d0, BA_STRIDE, ulong2(0), false); simdgroup_multiply_accumulate(oAcc, p4, vFrag, oAcc);
            simdgroup_load(vFrag, KV_s + 40u * BA_STRIDE + d0, BA_STRIDE, ulong2(0), false); simdgroup_multiply_accumulate(oAcc, p5, vFrag, oAcc);
            simdgroup_store(oAcc, Cs_sg, 8);
            simdgroup_barrier(mem_flags::mem_threadgroup);
            if (qb < p.bands) {
                output[outRowBase + d0 + cLocal]      = half(Cs_sg[rLocal * 8u + cLocal]);
                output[outRowBase + d0 + cLocal + 1u] = half(Cs_sg[rLocal * 8u + cLocal + 1u]);
            }
            simdgroup_barrier(mem_flags::mem_threadgroup);
        }
    }

    // -------------------------------------------------------------------------
    // Mamba-1 Fused Coalesced Kernels (v3 transposed weights + FP16 activations + in-place scan!)
    // -------------------------------------------------------------------------

    struct MambaParams {
        uint T;
        uint bands;
        uint inner;
        uint direction;
        uint isTime;
    };

    kernel void mamba_conv_silu(
        device const half *xz [[buffer(0)]],
        device const float *convW [[buffer(1)]],   // [4, inner] coalesced!
        device const float *convB [[buffer(2)]],   // [inner]
        device half *convState [[buffer(3)]],      // [bands, 3, inner] FP16 coalesced!
        device half *uOut [[buffer(4)]],           // [M, inner] FP16
        constant MambaParams &p [[buffer(5)]],
        uint2 gid [[thread_position_in_grid]]) {
        const uint c = gid.x;
        const uint seq = gid.y;
        if (c >= p.inner) return;

        const float w0 = convW[0u * p.inner + c];
        const float w1 = convW[1u * p.inner + c];
        const float w2 = convW[2u * p.inner + c];
        const float w3 = convW[3u * p.inner + c];
        const float bias = convB[c];

        if (p.isTime) {
            if (seq >= p.bands) return;
            const uint stBase = seq * 3u * p.inner + c;
            float h0 = float(convState[stBase + 0u * p.inner]);
            float h1 = float(convState[stBase + 1u * p.inner]);
            float h2 = float(convState[stBase + 2u * p.inner]);
            for (uint t = 0; t < p.T; ++t) {
                const uint tok = seq * p.T + t;
                const float x = float(xz[tok * (2u * p.inner) + c]);
                const float y = w0 * h0 + w1 * h1 + w2 * h2 + w3 * x + bias;
                uOut[tok * p.inner + c] = half(silu_f(y));
                h0 = h1;
                h1 = h2;
                h2 = x;
            }
            convState[stBase + 0u * p.inner] = half(h0);
            convState[stBase + 1u * p.inner] = half(h1);
            convState[stBase + 2u * p.inner] = half(h2);
        } else {
            if (seq >= p.T) return;
            float h0 = 0.0f, h1 = 0.0f, h2 = 0.0f;
            for (uint step = 0; step < p.bands; ++step) {
                const uint b = (p.direction == 0u) ? step : (p.bands - 1u - step);
                const uint tok = b * p.T + seq;
                const float x = float(xz[tok * (2u * p.inner) + c]);
                const float y = w0 * h0 + w1 * h1 + w2 * h2 + w3 * x + bias;
                uOut[tok * p.inner + c] = half(silu_f(y));
                h0 = h1;
                h1 = h2;
                h2 = x;
            }
        }
    }

    kernel void mamba_fused_scan(
        device half *uInOut [[buffer(0)]],         // [M, inner] FP16 IN-PLACE (eliminates wideBufC!)
        device const half *xz [[buffer(1)]],       // [M, 2*inner] FP16
        device const float *xProjOut [[buffer(2)]],// [M, 64] FP32
        device const half *dtW [[buffer(3)]],      // [32, inner] FP16 coalesced!
        device const float *dtB [[buffer(4)]],     // [inner]
        device const float *negExpA [[buffer(5)]], // [16, inner] F32 coalesced!
        device const float *dSkip [[buffer(6)]],   // [inner]
        device half *ssmState [[buffer(7)]],       // [bands, 16, inner] FP16 coalesced (FP32 internal scan!)
        constant MambaParams &p [[buffer(8)]],
        uint2 tgPos [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]]) {
        const uint c = tgPos.x * 64u + tid;
        const uint seq = tgPos.y;
        const uint numSeqs = p.isTime ? p.bands : p.T;
        if (seq >= numSeqs || c >= p.inner) return;

        // Preload coalesced parameters ONCE into registers (zero inner-loop weight reads!)
        float A[16];
        #pragma unroll
        for (uint n = 0; n < 16u; ++n) {
            A[n] = negExpA[n * p.inner + c];
        }
        half dtReg[32];
        #pragma unroll
        for (uint k = 0; k < 32u; ++k) {
            dtReg[k] = dtW[k * p.inner + c];
        }
        const float D = dSkip[c];
        const float dtBias = dtB[c];

        float state[16];
        const uint ssmBase = seq * 16u * p.inner + c;
        if (p.isTime) {
            #pragma unroll
            for (uint n = 0; n < 16u; ++n) {
                state[n] = float(ssmState[ssmBase + n * p.inner]);
            }
        } else {
            #pragma unroll
            for (uint n = 0; n < 16u; ++n) {
                state[n] = 0.0f;
            }
        }

        threadgroup float sharedXP[64];
        const uint steps = p.isTime ? p.T : p.bands;

        for (uint step = 0; step < steps; ++step) {
            const uint tok = p.isTime
                ? (seq * p.T + step)
                : (((p.direction == 0u) ? step : (p.bands - 1u - step)) * p.T + seq);

            sharedXP[tid] = xProjOut[tok * 64u + tid];
            threadgroup_barrier(mem_flags::mem_threadgroup);

            float dtAcc = dtBias;
            #pragma unroll
            for (uint k = 0; k < 32u; ++k) {
                dtAcc = fma(float(dtReg[k]), sharedXP[k], dtAcc);
            }
            const float delta = softplus_f(dtAcc);
            const float u = float(uInOut[tok * p.inner + c]);
            const float z = float(xz[tok * (2u * p.inner) + p.inner + c]);
            const float drive = delta * u;

            float y = 0.0f;
            #pragma unroll
            for (uint n = 0; n < 16u; ++n) {
                const float dA = fast::exp(delta * A[n]);
                state[n] = fma(dA, state[n], drive * sharedXP[32u + n]);
                y = fma(state[n], sharedXP[48u + n], y);
            }
            y = fma(u, D, y);
            uInOut[tok * p.inner + c] = half(y * silu_f(z));
            threadgroup_barrier(mem_flags::mem_threadgroup);
        }

        if (p.isTime) {
            #pragma unroll
            for (uint n = 0; n < 16u; ++n) {
                ssmState[ssmBase + n * p.inner] = half(state[n]);
            }
        }
    }

    // -------------------------------------------------------------------------
    // Decoder (normBuf is FP16!)
    // -------------------------------------------------------------------------

    struct DecoderParams {
        uint T;
        uint bands;
        uint width;
        uint channels;
    };

    kernel void decoder_film_norm(
        device const float *input [[buffer(0)]],
        device const float *filmScale [[buffer(1)]],
        device const float *filmShift [[buffer(2)]],
        device const float *normW [[buffer(3)]],
        device const float *normB [[buffer(4)]],
        device half *output [[buffer(5)]],
        constant DecoderParams &p [[buffer(6)]],
        uint tgId [[threadgroup_position_in_grid]],
        ushort lane [[thread_index_in_simdgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
        const uint row = tgId * 4u + sg;
        const uint total = p.bands * p.T;
        if (row >= total) return;
        const uint b = row / p.T;
        const uint off = lane * 4u;
        const uint base = row * 512u + off;

        const float4 h0 = (*reinterpret_cast<device const float4 *>(input + base +   0u)) * (*reinterpret_cast<device const float4 *>(filmScale + off +   0u)) + (*reinterpret_cast<device const float4 *>(filmShift + off +   0u));
        const float4 h1 = (*reinterpret_cast<device const float4 *>(input + base + 128u)) * (*reinterpret_cast<device const float4 *>(filmScale + off + 128u)) + (*reinterpret_cast<device const float4 *>(filmShift + off + 128u));
        const float4 h2 = (*reinterpret_cast<device const float4 *>(input + base + 256u)) * (*reinterpret_cast<device const float4 *>(filmScale + off + 256u)) + (*reinterpret_cast<device const float4 *>(filmShift + off + 256u));
        const float4 h3 = (*reinterpret_cast<device const float4 *>(input + base + 384u)) * (*reinterpret_cast<device const float4 *>(filmScale + off + 384u)) + (*reinterpret_cast<device const float4 *>(filmShift + off + 384u));
        const float4 hSum = h0 + h1 + h2 + h3;
        const float mean = simd_sum(hSum.x + hSum.y + hSum.z + hSum.w) * (1.0f / 512.0f);
        const float ex2 = simd_sum(dot(h0, h0) + dot(h1, h1) + dot(h2, h2) + dot(h3, h3)) * (1.0f / 512.0f);
        const float invStd = rsqrt(max(ex2 - mean * mean, 0.0f) + 1.0e-5f);

        const uint nbBase = b * 512u + off;
        *reinterpret_cast<device half4 *>(output + base +   0u) = half4((h0 - mean) * invStd * (*reinterpret_cast<device const float4 *>(normW + nbBase +   0u)) + (*reinterpret_cast<device const float4 *>(normB + nbBase +   0u)));
        *reinterpret_cast<device half4 *>(output + base + 128u) = half4((h1 - mean) * invStd * (*reinterpret_cast<device const float4 *>(normW + nbBase + 128u)) + (*reinterpret_cast<device const float4 *>(normB + nbBase + 128u)));
        *reinterpret_cast<device half4 *>(output + base + 256u) = half4((h2 - mean) * invStd * (*reinterpret_cast<device const float4 *>(normW + nbBase + 256u)) + (*reinterpret_cast<device const float4 *>(normB + nbBase + 256u)));
        *reinterpret_cast<device half4 *>(output + base + 384u) = half4((h3 - mean) * invStd * (*reinterpret_cast<device const float4 *>(normW + nbBase + 384u)) + (*reinterpret_cast<device const float4 *>(normB + nbBase + 384u)));
    }

    inline void decoder_hidden_store_tile(
        simdgroup_float8x8 tile,
        threadgroup float *csBuf,
        device const float *biasBand,
        device float *outBand,
        uint T, uint t0, uint nBase, ushort lane) {
        const uint rLocal = lane >> 2;
        const uint cLocal = (lane & 3u) << 1;
        const uint t = t0 + rLocal;
        simdgroup_store(tile, csBuf, 8);
        simdgroup_barrier(mem_flags::mem_threadgroup);
        if (t < T) {
            const uint n = nBase + cLocal;
            outBand[t * 512u + n]      = exact_gelu(csBuf[rLocal * 8u + cLocal]      + biasBand[n]);
            outBand[t * 512u + n + 1u] = exact_gelu(csBuf[rLocal * 8u + cLocal + 1u] + biasBand[n + 1u]);
        }
        simdgroup_barrier(mem_flags::mem_threadgroup);
    }

    kernel void decoder_hidden_fp16(
        device const half *normed [[buffer(0)]],
        device const half *W [[buffer(1)]],
        device const float *bias [[buffer(2)]],
        device float *hidden [[buffer(3)]],
        constant DecoderParams &p [[buffer(4)]],
        uint3 tgPos [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
        const uint n0 = tgPos.x * 64u;
        const uint t0 = tgPos.y * 8u;
        const uint b = tgPos.z;
        device const half *A = normed + b * p.T * 512u;
        device const half *Wb = W + b * (512u * 512u);

        threadgroup half As[8 * SA_32];
        threadgroup half Bs[64 * SA_32];
        threadgroup float Cs[4][64];

        simdgroup_float8x8 acc0 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 acc1 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);

        const uint aRow = tid >> 4;
        const uint aCol = (tid & 15u) << 1;
        const uint bRow = tid >> 1;
        const uint bCol = (tid & 1u) << 4;
        const uint sgN = sg * 16u;

        for (uint k0 = 0; k0 < 512u; k0 += 32u) {
            if (t0 + aRow < p.T) {
                const uint idx = (t0 + aRow) * 512u + k0 + aCol;
                As[aRow * SA_32 + aCol]      = A[idx];
                As[aRow * SA_32 + aCol + 1u] = A[idx + 1u];
            } else {
                As[aRow * SA_32 + aCol] = 0.0h;
                As[aRow * SA_32 + aCol + 1u] = 0.0h;
            }
            device const half4 *wPtr = reinterpret_cast<device const half4 *>(Wb + (n0 + bRow) * 512u + k0 + bCol);
            threadgroup half4 *bDst = reinterpret_cast<threadgroup half4 *>(Bs + bRow * SA_32 + bCol);
            bDst[0] = wPtr[0]; bDst[1] = wPtr[1]; bDst[2] = wPtr[2]; bDst[3] = wPtr[3];
            threadgroup_barrier(mem_flags::mem_threadgroup);

            #pragma unroll
            for (uint kk = 0; kk < 32u; kk += 8u) {
                simdgroup_half8x8 aFrag, b0, b1;
                simdgroup_load(aFrag, As + kk, SA_32, ulong2(0), false);
                simdgroup_load(b0, Bs + (sgN + 0u) * SA_32 + kk, SA_32, ulong2(0), true);
                simdgroup_load(b1, Bs + (sgN + 8u) * SA_32 + kk, SA_32, ulong2(0), true);
                simdgroup_multiply_accumulate(acc0, aFrag, b0, acc0);
                simdgroup_multiply_accumulate(acc1, aFrag, b1, acc1);
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
        }
        decoder_hidden_store_tile(acc0, Cs[sg], bias + b * 512u, hidden + b * p.T * 512u, p.T, t0, n0 + sgN + 0u, lane);
        decoder_hidden_store_tile(acc1, Cs[sg], bias + b * 512u, hidden + b * p.T * 512u, p.T, t0, n0 + sgN + 8u, lane);
    }

    kernel void decoder_hidden_q8(
        device const half *normed [[buffer(0)]],
        device const char *W [[buffer(1)]],
        device const half *scales [[buffer(2)]],
        device const float *bias [[buffer(3)]],
        device float *hidden [[buffer(4)]],
        constant DecoderParams &p [[buffer(5)]],
        uint3 tgPos [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
        const uint n0 = tgPos.x * 64u;
        const uint t0 = tgPos.y * 8u;
        const uint b = tgPos.z;
        device const half *A = normed + b * p.T * 512u;
        device const char *Wb = W + b * (512u * 512u);
        device const half *Sb = scales + b * (512u * 16u);

        threadgroup half As[8 * SA_32];
        threadgroup half Bs[64 * SA_32];
        threadgroup float Cs[4][64];

        simdgroup_float8x8 acc0 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 acc1 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);

        const uint aRow = tid >> 4;
        const uint aCol = (tid & 15u) << 1;
        const uint bRow = tid >> 1;
        const uint bCol = (tid & 1u) << 4;
        const uint sgN = sg * 16u;

        for (uint k0 = 0; k0 < 512u; k0 += 32u) {
            if (t0 + aRow < p.T) {
                const uint idx = (t0 + aRow) * 512u + k0 + aCol;
                As[aRow * SA_32 + aCol]      = A[idx];
                As[aRow * SA_32 + aCol + 1u] = A[idx + 1u];
            } else {
                As[aRow * SA_32 + aCol] = 0.0h;
                As[aRow * SA_32 + aCol + 1u] = 0.0h;
            }
            const half sc = Sb[(n0 + bRow) * 16u + (k0 >> 5)];
            device const char4 *wPtr = reinterpret_cast<device const char4 *>(Wb + (n0 + bRow) * 512u + k0 + bCol);
            threadgroup half4 *bDst = reinterpret_cast<threadgroup half4 *>(Bs + bRow * SA_32 + bCol);
            bDst[0] = half4(wPtr[0]) * sc; bDst[1] = half4(wPtr[1]) * sc;
            bDst[2] = half4(wPtr[2]) * sc; bDst[3] = half4(wPtr[3]) * sc;
            threadgroup_barrier(mem_flags::mem_threadgroup);

            #pragma unroll
            for (uint kk = 0; kk < 32u; kk += 8u) {
                simdgroup_half8x8 aFrag, b0, b1;
                simdgroup_load(aFrag, As + kk, SA_32, ulong2(0), false);
                simdgroup_load(b0, Bs + (sgN + 0u) * SA_32 + kk, SA_32, ulong2(0), true);
                simdgroup_load(b1, Bs + (sgN + 8u) * SA_32 + kk, SA_32, ulong2(0), true);
                simdgroup_multiply_accumulate(acc0, aFrag, b0, acc0);
                simdgroup_multiply_accumulate(acc1, aFrag, b1, acc1);
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
        }
        decoder_hidden_store_tile(acc0, Cs[sg], bias + b * 512u, hidden + b * p.T * 512u, p.T, t0, n0 + sgN + 0u, lane);
        decoder_hidden_store_tile(acc1, Cs[sg], bias + b * 512u, hidden + b * p.T * 512u, p.T, t0, n0 + sgN + 8u, lane);
    }

    kernel void decoder_hidden_q4(
        device const half *normed [[buffer(0)]],
        device const uchar *W [[buffer(1)]],
        device const half2 *scaleMins [[buffer(2)]],
        device const float *bias [[buffer(3)]],
        device float *hidden [[buffer(4)]],
        constant DecoderParams &p [[buffer(5)]],
        uint3 tgPos [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]],
        ushort lane [[thread_index_in_simdgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
        const uint n0 = tgPos.x * 64u;
        const uint t0 = tgPos.y * 8u;
        const uint b = tgPos.z;
        device const half *A = normed + b * p.T * 512u;
        device const uchar *Wb = W + b * (512u * 256u);
        device const half2 *Sb = scaleMins + b * (512u * 16u);

        threadgroup half As[8 * SA_32];
        threadgroup half Bs[64 * SA_32];
        threadgroup float Cs[4][64];

        simdgroup_float8x8 acc0 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        simdgroup_float8x8 acc1 = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);

        const uint aRow = tid >> 4;
        const uint aCol = (tid & 15u) << 1;
        const uint bRow = tid >> 1;
        const uint bCol = (tid & 1u) << 4;
        const uint sgN = sg * 16u;

        for (uint k0 = 0; k0 < 512u; k0 += 32u) {
            if (t0 + aRow < p.T) {
                const uint idx = (t0 + aRow) * 512u + k0 + aCol;
                As[aRow * SA_32 + aCol]      = A[idx];
                As[aRow * SA_32 + aCol + 1u] = A[idx + 1u];
            } else {
                As[aRow * SA_32 + aCol] = 0.0h;
                As[aRow * SA_32 + aCol + 1u] = 0.0h;
            }
            const half2 sm = Sb[(n0 + bRow) * 16u + (k0 >> 5)];
            const half sc = sm.x;
            const half mn = sm.y;
            device const uchar4 *wPtr = reinterpret_cast<device const uchar4 *>(Wb + (n0 + bRow) * 256u + ((k0 + bCol) >> 1));
            const uchar4 p0 = wPtr[0];
            const uchar4 p1 = wPtr[1];
            threadgroup half4 *bDst = reinterpret_cast<threadgroup half4 *>(Bs + bRow * SA_32 + bCol);
            bDst[0] = half4(p0.x & 15u, p0.x >> 4, p0.y & 15u, p0.y >> 4) * sc + mn;
            bDst[1] = half4(p0.z & 15u, p0.z >> 4, p0.w & 15u, p0.w >> 4) * sc + mn;
            bDst[2] = half4(p1.x & 15u, p1.x >> 4, p1.y & 15u, p1.y >> 4) * sc + mn;
            bDst[3] = half4(p1.z & 15u, p1.z >> 4, p1.w & 15u, p1.w >> 4) * sc + mn;
            threadgroup_barrier(mem_flags::mem_threadgroup);

            #pragma unroll
            for (uint kk = 0; kk < 32u; kk += 8u) {
                simdgroup_half8x8 aFrag, b0, b1;
                simdgroup_load(aFrag, As + kk, SA_32, ulong2(0), false);
                simdgroup_load(b0, Bs + (sgN + 0u) * SA_32 + kk, SA_32, ulong2(0), true);
                simdgroup_load(b1, Bs + (sgN + 8u) * SA_32 + kk, SA_32, ulong2(0), true);
                simdgroup_multiply_accumulate(acc0, aFrag, b0, acc0);
                simdgroup_multiply_accumulate(acc1, aFrag, b1, acc1);
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
        }
        decoder_hidden_store_tile(acc0, Cs[sg], bias + b * 512u, hidden + b * p.T * 512u, p.T, t0, n0 + sgN + 0u, lane);
        decoder_hidden_store_tile(acc1, Cs[sg], bias + b * 512u, hidden + b * p.T * 512u, p.T, t0, n0 + sgN + 8u, lane);
    }

    kernel void decoder_out_fp16(
        device const float *hidden [[buffer(0)]],
        device const half *W [[buffer(1)]],
        device const float *bias [[buffer(2)]],
        device const uchar *channelBands [[buffer(3)]],
        device float *rawOut [[buffer(4)]],
        constant DecoderParams &p [[buffer(5)]],
        uint2 tgPos [[threadgroup_position_in_grid]],
        ushort lane [[thread_index_in_simdgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
        const uint ch = tgPos.x * 4u + sg;
        if (ch >= p.channels) return;
        const uint t0 = tgPos.y * 8u;
        const uint count = min(8u, p.T - t0);
        const uint b = uint(channelBands[ch]);
        device const float *hBand = hidden + (b * p.T + t0) * 512u;
        device const half4 *wPtr = reinterpret_cast<device const half4 *>(W + ch * 512u);

        float acc[8] = {0, 0, 0, 0, 0, 0, 0, 0};
        for (uint k4 = lane; k4 < 128u; k4 += 32u) {
            const float4 w = float4(wPtr[k4]);
            for (uint f = 0; f < count; ++f) {
                const float4 h = reinterpret_cast<device const float4 *>(hBand + f * 512u)[k4];
                acc[f] += dot(h, w);
            }
        }
        const float bVal = bias[ch];
        for (uint f = 0; f < count; ++f) {
            const float sum = simd_sum(acc[f]);
            if (lane == 0) {
                rawOut[(t0 + f) * p.channels + ch] = sum + bVal;
            }
        }
    }

    kernel void decoder_out_q8(
        device const float *hidden [[buffer(0)]],
        device const char *W [[buffer(1)]],
        device const half *scales [[buffer(2)]],
        device const float *bias [[buffer(3)]],
        device const uchar *channelBands [[buffer(4)]],
        device float *rawOut [[buffer(5)]],
        constant DecoderParams &p [[buffer(6)]],
        uint2 tgPos [[threadgroup_position_in_grid]],
        ushort lane [[thread_index_in_simdgroup]],
        ushort sg [[simdgroup_index_in_threadgroup]]) {
        const uint ch = tgPos.x * 4u + sg;
        if (ch >= p.channels) return;
        const uint t0 = tgPos.y * 8u;
        const uint count = min(8u, p.T - t0);
        const uint b = uint(channelBands[ch]);
        device const float *hBand = hidden + (b * p.T + t0) * 512u;
        device const char4 *wPtr = reinterpret_cast<device const char4 *>(W + ch * 512u);
        device const half *scPtr = scales + ch * 16u;

        float acc[8] = {0, 0, 0, 0, 0, 0, 0, 0};
        for (uint k4 = lane; k4 < 128u; k4 += 32u) {
            const float sc = float(scPtr[k4 >> 3]);
            const float4 w = float4(wPtr[k4]) * sc;
            for (uint f = 0; f < count; ++f) {
                const float4 h = reinterpret_cast<device const float4 *>(hBand + f * 512u)[k4];
                acc[f] += dot(h, w);
            }
        }
        const float bVal = bias[ch];
        for (uint f = 0; f < count; ++f) {
            const float sum = simd_sum(acc[f]);
            if (lane == 0) {
                rawOut[(t0 + f) * p.channels + ch] = sum + bVal;
            }
        }
    }
    """#
}

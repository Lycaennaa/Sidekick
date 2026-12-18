import Accelerate
import Foundation

/// Ultra-fast Accelerate real-FFT STFT/iSTFT matching PyTorch periodic Hann centered STFT
/// and Inworld Voice Isolator's bounded complex mask + residual synthesis.
public final class SpectralDSP {
    public let fftSize: Int
    public let hop: Int
    public let bins: Int
    public let pad: Int
    public let correctionBound: Float

    private let log2n: vDSP_Length
    private let fftSetup: FFTSetup
    private let window: [Float]
    private let windowSq: [Float]

    // Reusable scratch buffers (non-thread-safe: each stream owns its own SpectralDSP)
    private var windowed: [Float]
    private var splitReal: [Float]
    private var splitImag: [Float]
    private var invTime: [Float]

    public init(fftSize: Int = 2048, hop: Int = 480, correctionBound: Float = 0.5) throws {
        guard fftSize >= 4, fftSize <= 65536, (fftSize & (fftSize - 1)) == 0 else {
            throw VoiceIsolatorError.invalidArgument("fftSize must be a power of 2 in 4...65536")
        }
        guard hop > 0, hop <= fftSize else {
            throw VoiceIsolatorError.invalidArgument("hop must be in 1...\(fftSize)")
        }
        guard correctionBound.isFinite, correctionBound >= 0 else {
            throw VoiceIsolatorError.invalidArgument("correctionBound must be finite and >= 0")
        }
        self.fftSize = fftSize
        self.hop = hop
        self.bins = fftSize / 2 + 1
        self.pad = fftSize / 2
        self.correctionBound = correctionBound

        let log2n = vDSP_Length(Int(round(log2(Double(fftSize)))))
        self.log2n = log2n
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            throw VoiceIsolatorError.executionFailed("vDSP_create_fftsetup failed")
        }
        self.fftSetup = setup

        // Periodic Hann window: 0.5 * (1 - cos(2*pi*i / N))
        var w = [Float](repeating: 0, count: fftSize)
        var w2 = [Float](repeating: 0, count: fftSize)
        let twoPiOverN = 2.0 * Double.pi / Double(fftSize)
        for i in 0..<fftSize {
            let val = Float(0.5 * (1.0 - cos(twoPiOverN * Double(i))))
            w[i] = val
            w2[i] = val * val
        }
        self.window = w
        self.windowSq = w2
        self.windowed = [Float](repeating: 0, count: fftSize)
        self.splitReal = [Float](repeating: 0, count: fftSize / 2)
        self.splitImag = [Float](repeating: 0, count: fftSize / 2)
        self.invTime = [Float](repeating: 0, count: fftSize)
    }

    deinit {
        vDSP_destroy_fftsetup(fftSetup)
    }

    /// Analyze `frames` STFT frames from `padded` (length >= (frames - 1) * hop + fftSize).
    /// Output layout: `[frames, bins, 2]` (interleaved re, im per bin, frame-major).
    /// Note: vDSP_fft_zrip scales forward output by 2x, so we multiply by 0.5 to match PyTorch unnormalized DFT.
    public func analyze(padded: UnsafePointer<Float>, frames: Int, outSpectrum: UnsafeMutablePointer<Float>) {
        guard frames > 0 else { return }
        let halfN = fftSize / 2
        let scale: Float = 0.5
        windowed.withUnsafeMutableBufferPointer { winBuf in
            splitReal.withUnsafeMutableBufferPointer { realBuf in
                splitImag.withUnsafeMutableBufferPointer { imagBuf in
                    var split = DSPSplitComplex(realp: realBuf.baseAddress!, imagp: imagBuf.baseAddress!)
                    for frame in 0..<frames {
                        let framePtr = padded.advanced(by: frame * hop)
                        vDSP_vmul(framePtr, 1, window, 1, winBuf.baseAddress!, 1, vDSP_Length(fftSize))
                        winBuf.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { cpx in
                            vDSP_ctoz(cpx, 2, &split, 1, vDSP_Length(halfN))
                        }
                        vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
                        let dst = outSpectrum.advanced(by: frame * bins * 2)
                        // DC bin (realp[0]) and Nyquist bin (imagp[0])
                        dst[0] = realBuf[0] * scale
                        dst[1] = 0.0
                        for k in 1..<halfN {
                            dst[2 * k] = realBuf[k] * scale
                            dst[2 * k + 1] = imagBuf[k] * scale
                        }
                        dst[2 * halfN] = imagBuf[0] * scale
                        dst[2 * halfN + 1] = 0.0
                    }
                }
            }
        }
    }

    /// Apply complex mask + bounded residual from `raw` (`[bins, 4]` for one frame) onto
    /// `spectrum` (`[bins, 2]` for one frame), run inverse real FFT, and overlap-add into `signal`/`weights` at `start`.
    public func addCorrection(
        spectrum: UnsafePointer<Float>,
        raw: UnsafePointer<Float>,
        at start: Int,
        signal: UnsafeMutablePointer<Float>,
        weights: UnsafeMutablePointer<Float>
    ) {
        let halfN = fftSize / 2
        let invScale = 1.0 / Float(fftSize)
        let bound = correctionBound

        splitReal.withUnsafeMutableBufferPointer { realBuf in
            splitImag.withUnsafeMutableBufferPointer { imagBuf in
                // Bin 0 (DC) -> realBuf[0], Bin halfN (Nyquist) -> imagBuf[0]
                do {
                    let x0 = spectrum[0]
                    let y0 = spectrum[1]
                    let mR = 2.0 * tanhf(raw[0])
                    let mI = 2.0 * tanhf(raw[1])
                    let rR = tanhf(raw[2])
                    let rI = tanhf(raw[3])
                    let s = bound * hypotf(x0, y0) / max(1.0, hypotf(rR, rI))
                    realBuf[0] = x0 * mR - y0 * mI + s * rR
                }
                do {
                    let b = halfN
                    let xN = spectrum[2 * b]
                    let yN = spectrum[2 * b + 1]
                    let rBase = 4 * b
                    let mR = 2.0 * tanhf(raw[rBase])
                    let mI = 2.0 * tanhf(raw[rBase + 1])
                    let rR = tanhf(raw[rBase + 2])
                    let rI = tanhf(raw[rBase + 3])
                    let s = bound * hypotf(xN, yN) / max(1.0, hypotf(rR, rI))
                    imagBuf[0] = xN * mR - yN * mI + s * rR
                }
                for k in 1..<halfN {
                    let x = spectrum[2 * k]
                    let y = spectrum[2 * k + 1]
                    let rBase = 4 * k
                    let mR = 2.0 * tanhf(raw[rBase])
                    let mI = 2.0 * tanhf(raw[rBase + 1])
                    let rR = tanhf(raw[rBase + 2])
                    let rI = tanhf(raw[rBase + 3])
                    let s = bound * hypotf(x, y) / max(1.0, hypotf(rR, rI))
                    realBuf[k] = x * mR - y * mI + s * rR
                    imagBuf[k] = x * mI + y * mR + s * rI
                }

                var split = DSPSplitComplex(realp: realBuf.baseAddress!, imagp: imagBuf.baseAddress!)
                // vDSP_fft_zrip inverse returns N * x(n) (for unscaled forward 2*X -> 2*N; since we passed X, inverse gives N*x(n))
                // Wait: vDSP_fft_zrip forward gives 2*X, and inverse of (2*X) gives 2*N*x -> inverse of X gives N*x!
                vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(kFFTDirection_Inverse))

                invTime.withUnsafeMutableBufferPointer { timeBuf in
                    timeBuf.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { cpx in
                        vDSP_ztoc(&split, 1, cpx, 2, vDSP_Length(halfN))
                    }
                    // signal[start + i] += timeBuf[i] * invScale * window[i]
                    // weights[start + i] += windowSq[i]
                    var s = invScale
                    vDSP_vsmul(timeBuf.baseAddress!, 1, &s, timeBuf.baseAddress!, 1, vDSP_Length(fftSize))
                    vDSP_vma(timeBuf.baseAddress!, 1, window, 1, signal.advanced(by: start), 1, signal.advanced(by: start), 1, vDSP_Length(fftSize))
                    vDSP_vadd(weights.advanced(by: start), 1, windowSq, 1, weights.advanced(by: start), 1, vDSP_Length(fftSize))
                }
            }
        }
    }
}

import Accelerate

/// Real-input FFT that owns its buffers. Not thread-safe; create one per analysis.
final class RealFFT {
    let size: Int
    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private var real: [Float]
    private var imag: [Float]
    private var windowed: [Float]
    private let window: [Float]

    init(size: Int) {
        precondition(size > 1 && size & (size - 1) == 0, "FFT size must be a power of two")
        self.size = size
        log2n = vDSP_Length(size.trailingZeroBitCount)
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        real = .init(repeating: 0, count: size / 2)
        imag = real
        windowed = .init(repeating: 0, count: size)
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized,
                             count: size, isHalfWindow: false)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// Hann-windowed magnitude spectrum of `size` samples from `offset`, into `size / 2` bins.
    func magnitudes(of samples: [Float], at offset: Int, into output: inout [Float]) {
        samples.withUnsafeBufferPointer {
            vDSP_vmul($0.baseAddress! + offset, 1, window, 1, &windowed, 1, vDSP_Length(size))
        }
        transform { split, half in
            split.imagp[0] = 0 // packed Nyquist term
            vDSP_zvabs(&split, 1, &output, 1, half)
        }
    }

    /// Linear autocorrelation for lags `0..<size / 2`. `signal` must fit in half the FFT size.
    func autocorrelation(of signal: [Float]) -> [Float] {
        precondition(signal.count <= size / 2)
        windowed = signal + [Float](repeating: 0, count: size - signal.count)
        var result = [Float](repeating: 0, count: size)
        transform { split, half in
            let dc = split.realp[0], nyquist = split.imagp[0]
            vDSP_zvmags(&split, 1, split.realp, 1, half)
            vDSP_vclr(split.imagp, 1, half)
            split.realp[0] = dc * dc
            split.imagp[0] = nyquist * nyquist
            vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_INVERSE))
            result.withUnsafeMutableBytes {
                vDSP_ztoc(&split, 1, $0.bindMemory(to: DSPComplex.self).baseAddress!, 2, half)
            }
        }
        return Array(result[..<(size / 2)])
    }

    private func transform(_ body: (inout DSPSplitComplex, vDSP_Length) -> Void) {
        let half = vDSP_Length(size / 2)
        real.withUnsafeMutableBufferPointer { r in
            imag.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                windowed.withUnsafeBytes {
                    vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, half)
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                body(&split, half)
            }
        }
    }
}

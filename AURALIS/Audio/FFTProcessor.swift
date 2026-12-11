import Accelerate

/// Windowed real FFT producing a calibrated one-sided power spectrum
/// (milestone 3.1, TD-018).
///
/// Calibration: the bins sum to the mean square of the (unwindowed) input for
/// stationary signals, so a full-scale sine of amplitude 1 sums to 0.5
/// (−3 dBFS) wherever its energy lands. That makes band energies directly
/// comparable to the time-domain RMS.
///
/// Not thread-safe: one instance per analysis thread. `process` does not
/// allocate.
final class FFTProcessor {
    let size: Int
    /// Number of power bins (size / 2). Bin k covers k · sampleRate / size Hz.
    var binCount: Int { size / 2 }

    private let fft: vDSP.FFT<DSPSplitComplex>
    private let window: [Float]
    private let powerScale: Float
    private var windowed: [Float]
    private var real: [Float]
    private var imaginary: [Float]

    enum SetupError: Error { case unsupportedSize(Int) }

    /// - Parameter size: FFT length, a power of two (≥ 64).
    init(size: Int) throws {
        guard size >= 64, size & (size - 1) == 0 else { throw SetupError.unsupportedSize(size) }
        let log2n = vDSP_Length(size.trailingZeroBitCount)
        guard let fft = vDSP.FFT(log2n: log2n, radix: .radix2, ofType: DSPSplitComplex.self) else {
            throw SetupError.unsupportedSize(size)
        }
        self.size = size
        self.fft = fft
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        // vDSP's real forward FFT returns 2× the mathematical DFT, so |X|² is
        // 4× too large. One-sided power with window compensation:
        //   P_k = 2 |DFT_k|² / (N · Σw²) = |X_vDSP,k|² / (2 N Σw²)
        let windowEnergy = vDSP.sumOfSquares(window)
        powerScale = 1 / (2 * Float(size) * windowEnergy)
        windowed = [Float](repeating: 0, count: size)
        real = [Float](repeating: 0, count: size / 2)
        imaginary = [Float](repeating: 0, count: size / 2)
    }

    /// Computes the power spectrum of `samples` (exactly `size` values) into
    /// `power` (exactly `binCount` values). Bin 0 (DC) is set to zero.
    func powerSpectrum(of samples: UnsafeBufferPointer<Float>, into power: UnsafeMutableBufferPointer<Float>) {
        precondition(samples.count == size && power.count == binCount, "FFTProcessor: wrong buffer sizes")
        vDSP.multiply(samples, window, result: &windowed)
        let half = vDSP_Length(size / 2)
        real.withUnsafeMutableBufferPointer { realPointer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                guard let realBase = realPointer.baseAddress, let imaginaryBase = imaginaryPointer.baseAddress,
                      let powerBase = power.baseAddress else { return }
                var split = DSPSplitComplex(realp: realBase, imagp: imaginaryBase)
                windowed.withUnsafeBufferPointer { input in
                    input.withMemoryRebound(to: DSPComplex.self) { complexInput in
                        guard let complexBase = complexInput.baseAddress else { return }
                        // Even samples → real, odd → imaginary (the packed real-FFT layout).
                        vDSP_ctoz(complexBase, 2, &split, 1, half)
                    }
                }
                fft.forward(input: split, output: &split)
                vDSP_zvmags(&split, 1, powerBase, 1, half)
                var scale = powerScale
                vDSP_vsmul(powerBase, 1, &scale, powerBase, 1, half)
            }
        }
        // vDSP packs the Nyquist term into imaginary[0]; DC is irrelevant here.
        power[0] = 0
    }
}

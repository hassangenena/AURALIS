import Testing
@testable import AURALIS

struct FFTProcessorTests {
    private func spectrum(_ signal: [Float], size: Int = 4096) throws -> [Float] {
        let fft = try FFTProcessor(size: size)
        var power = [Float](repeating: 0, count: size / 2)
        signal.prefix(size).withUnsafeBufferPointer { input in
            power.withUnsafeMutableBufferPointer { fft.powerSpectrum(of: input, into: $0) }
        }
        return power
    }

    @Test func rejectsSizesThatAreNotPowersOfTwo() {
        #expect(throws: FFTProcessor.SetupError.self) { try FFTProcessor(size: 1000) }
        #expect(throws: FFTProcessor.SetupError.self) { try FFTProcessor(size: 32) }
    }

    @Test(arguments: [100.0, 1_000.0, 5_000.0])
    func sinePeaksAtItsFrequency(frequency: Double) throws {
        let power = try spectrum(TestSignals.sine(frequency: frequency, seconds: 0.1))
        let peak = power.indices.max { power[$0] < power[$1] } ?? 0
        let binWidth = TestSignals.sampleRate / 4096
        #expect(abs(Double(peak) * binWidth - frequency) <= binWidth)
    }

    @Test(arguments: [Float(1), 0.1, 0.01])
    func powerIsCalibratedToMeanSquare(amplitude: Float) throws {
        // A sine of amplitude A has mean square A²/2, wherever its bin falls.
        let power = try spectrum(TestSignals.sine(frequency: 1_234.5, amplitude: amplitude, seconds: 0.1))
        let total = power.reduce(0, +)
        let expected = amplitude * amplitude / 2
        #expect(abs(total - expected) / expected < 0.02, "total \(total), expected \(expected)")
    }

    @Test func silenceHasNoPower() throws {
        #expect(try spectrum(TestSignals.silence(seconds: 0.1)).allSatisfy { $0 == 0 })
    }
}

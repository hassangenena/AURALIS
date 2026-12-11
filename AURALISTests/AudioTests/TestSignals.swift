import Foundation

/// Deterministic test signals (no audio files, no capture).
enum TestSignals {
    static let sampleRate: Double = 48_000

    static func sine(frequency: Double, amplitude: Float = 1, seconds: Double, sampleRate: Double = sampleRate) -> [Float] {
        let count = Int(seconds * sampleRate)
        return (0..<count).map { amplitude * Float(sin(2 * Double.pi * frequency * Double($0) / sampleRate)) }
    }

    /// Uniform white noise from a fixed-seed generator.
    static func noise(amplitude: Float = 0.5, seconds: Double, seed: UInt64 = 1) -> [Float] {
        var state = seed
        return (0..<Int(seconds * sampleRate)).map { _ in
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return amplitude * (Float(state >> 40) / Float(1 << 24) * 2 - 1)
        }
    }

    static func silence(seconds: Double) -> [Float] { [Float](repeating: 0, count: Int(seconds * sampleRate)) }

    /// Short decaying noise bursts ("clicks") every `interval` seconds.
    static func clicks(interval: Double, seconds: Double, amplitude: Float = 0.8) -> [Float] {
        var signal = silence(seconds: seconds)
        let burst = noise(amplitude: amplitude, seconds: 0.03, seed: 7)
        var start = Int(0.5 * sampleRate)
        while start + burst.count < signal.count {
            for (index, sample) in burst.enumerated() {
                signal[start + index] = sample * Float(exp(-Double(index) / (0.008 * sampleRate)))
            }
            start += Int(interval * sampleRate)
        }
        return signal
    }

    static func add(_ a: [Float], _ b: [Float]) -> [Float] {
        zip(a, b).map { $0 + $1 }
    }
}

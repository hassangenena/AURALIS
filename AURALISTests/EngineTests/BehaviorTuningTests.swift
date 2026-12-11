import Foundation
import Testing
@testable import AURALIS

/// Milestone 4.4: adaptive normalization and soft limits.
struct BehaviorTuningTests {
    static let dt = 1.0 / 30

    static func features(bass: Float, loudness: Float) -> AudioFeatures {
        var f = BehaviorEngineTests.music
        f.bands.subBass = bass
        f.bands.bass = bass
        f.loudnessDB = loudness
        f.isSilent = false
        return f
    }

    @Test func theNormalizerCentresASteadySignalAndFloorsItsSpread() {
        var normalizer = SignalNormalizer(timeConstant: 20, minimumSpread: 0.04)
        #expect(normalizer.relative(0.7) == 0.5)          // nothing learned yet
        for _ in 0..<(60 * 30) { normalizer.update(0.7, dt: Self.dt) }
        #expect(abs(normalizer.relative(0.7) - 0.5) < 1e-4)
        // A steady signal has no spread; the floor keeps a 0.02 wobble small.
        #expect(abs(normalizer.relative(0.72) - 0.6667) < 0.01)
        #expect(normalizer.relative(1.0) == 1)
        #expect(normalizer.relative(0.4) == 0)
    }

    @Test func softLimitsAreSmoothAndNeverPassTheBound() {
        let range: ClosedRange<Float> = -0.2...0.8
        #expect(softClamp(0.3, to: range, knee: 0.7) == 0.3)     // below the knee: untouched
        #expect(softClamp(-0.1, to: range, knee: 0.7) == -0.1)
        var previous = softClamp(-2, to: range, knee: 0.7)
        var x: Float = -2
        while x < 3 {
            x += 0.005
            let y = softClamp(x, to: range, knee: 0.7)
            #expect(y >= previous - 1e-6)                          // monotone
            #expect(y - previous < 0.0051)                         // no jumps
            #expect(range.contains(y))
            previous = y
        }
        #expect(softClamp(5, to: range, knee: 0.7) > 0.79)
    }

    /// Bass-driven deformation over a passage whose bass moves between
    /// 0.85 and 1.0: above every bass curve's top.
    static func deformationSwing(adaptation: Float) -> Float {
        var configuration = MappingConfiguration.standard
        configuration.adaptation = adaptation
        var engine = BehaviorEngine(configuration: configuration)
        var low = Float.infinity, high = -Float.infinity
        for step in 0..<(90 * 30) {
            let t = Double(step) * dt
            let bass: Float = 0.925 + 0.075 * Float(sin(2 * .pi * t / 8))   // phrases of 8 s
            let output = engine.update(features: features(bass: bass, loudness: -12), dt: dt)
            if t > 45 { low = min(low, output[.deformation]); high = max(high, output[.deformation]) }
        }
        return high - low
    }

    @Test func loudMastersKeepTheirDynamics() {
        let absolute = Self.deformationSwing(adaptation: 0)
        let adaptive = Self.deformationSwing(adaptation: 0.5)
        #expect(absolute < 0.01, "absolute-only is pinned: swing \(absolute)")
        #expect(adaptive > 0.06, "adaptive swing \(adaptive)")
    }

    static func steadyExposure(loudness: Float, adaptation: Float) -> Float {
        var configuration = MappingConfiguration.standard
        configuration.adaptation = adaptation
        var engine = BehaviorEngine(configuration: configuration)
        var output = BehaviorOutput.neutral
        for step in 0..<(60 * 30) {
            let wobble: Float = 3 * Float(sin(Double(step) * dt * 2))
            output = engine.update(features: features(bass: 0.5, loudness: loudness + wobble), dt: dt)
        }
        return output[.exposure]
    }

    @Test func quietTracksRespondButLessThanLoudOnes() {
        let quiet = Self.steadyExposure(loudness: -42, adaptation: 0.5)
        let loud = Self.steadyExposure(loudness: -14, adaptation: 0.5)
        let quietAbsolute = Self.steadyExposure(loudness: -42, adaptation: 0)
        #expect(loud > quiet)
        #expect(quiet > quietAbsolute + 0.02, "quiet \(quiet) vs absolute-only \(quietAbsolute)")
    }

    @Test func silenceDoesNotResetWhatWasLearned() {
        var engine = BehaviorEngine()
        for _ in 0..<(30 * 30) { engine.update(features: Self.features(bass: 0.9, loudness: -12), dt: Self.dt) }
        var silent = AudioFeatures()
        silent.isSilent = true
        for _ in 0..<(10 * 30) { engine.update(features: silent, dt: Self.dt) }
        let back = engine.update(features: Self.features(bass: 0.9, loudness: -12), dt: Self.dt)
        // The same music after a pause sits mid-range again, not at an extreme.
        #expect(abs(back.signalLevels[AudioSignal.bass.index] - 0.5) < 0.1)
    }
}

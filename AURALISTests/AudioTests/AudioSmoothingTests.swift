import Foundation
import Testing
@testable import AURALIS

struct AudioSmoothingTests {
    @Test func smootherReaches63PercentAfterOneTimeConstant() {
        var smoother = ExponentialSmoother(timeConstant: 0.5)
        for _ in 0..<50 { smoother.update(1, dt: 0.01) }      // 0.5 s
        #expect(abs(smoother.value - 0.632) < 0.01)
    }

    @Test func smoothingDoesNotDependOnTheUpdateRate() {
        var fine = ExponentialSmoother(timeConstant: 0.3), coarse = ExponentialSmoother(timeConstant: 0.3)
        for _ in 0..<100 { fine.update(1, dt: 0.003) }
        for _ in 0..<10 { coarse.update(1, dt: 0.03) }
        #expect(abs(fine.value - coarse.value) < 1e-4)
    }

    @Test func envelopeRisesFastAndFallsSlowly() {
        var envelope = EnvelopeFollower(attack: 0.02, release: 0.5)
        for _ in 0..<10 { envelope.update(1, dt: 0.01) }      // 0.1 s = 5 attack constants
        #expect(envelope.value > 0.99)
        for _ in 0..<10 { envelope.update(0, dt: 0.01) }      // 0.1 s of release
        #expect(envelope.value > 0.8)
    }

    @Test func responseCurveMapsClampsAndShapes() {
        let curve = ResponseCurve(lower: 0.2, upper: 0.6, gamma: 2)
        #expect(curve(0) == 0 && curve(0.2) == 0 && curve(1) == 1)
        #expect(abs(curve(0.4) - 0.25) < 1e-6)
        #expect(curve(.nan) == 0)
        #expect(ResponseCurve.linear(0.3) == 0.3)
        var previous: Float = 0
        for step in 0...100 {
            let value = curve(Float(step) / 100)
            #expect(value >= previous)
            previous = value
        }
    }

    @Test func transientsFireOncePerOnsetRespectRefractoryAndDecay() {
        var detector = TransientDetector(threshold: 0.5, refractory: 0.25, decay: 0.1)
        let fired1 = detector.update(onsetStrength: 0.9, dt: 0.02); #expect(fired1)
        #expect(abs(detector.pulse - 0.9) < 1e-6)
        // Held high: no retrigger while it stays above threshold.
        let fired2 = detector.update(onsetStrength: 0.9, dt: 0.02); #expect(!fired2)
        // Drops and rises again inside the refractory time: ignored.
        detector.update(onsetStrength: 0, dt: 0.02)
        let fired3 = detector.update(onsetStrength: 1, dt: 0.02); #expect(!fired3)
        // Decays: 0.1 s time constant.
        for _ in 0..<15 { detector.update(onsetStrength: 0, dt: 0.02) }
        #expect(detector.pulse < 0.05)
        // After the refractory time a new onset fires.
        let fired4 = detector.update(onsetStrength: 0.7, dt: 0.02); #expect(fired4)
    }

    @Test func rapidOnsetsCannotPinThePulse() {
        // An onset every frame (e.g. noise): the refractory time spaces the
        // pulses, so the pulse spends most of its time decaying.
        var detector = TransientDetector()
        var sum: Float = 0
        for frame in 0..<1000 {
            detector.update(onsetStrength: frame % 2 == 0 ? 1 : 0, dt: 0.021)
            sum += detector.pulse
        }
        #expect(sum / 1000 < 0.6)
    }

    @Test func smoothedFeaturesAreCalmerThanRaw() throws {
        let analyzer = try AudioAnalyzer(sampleRate: TestSignals.sampleRate)
        let signal = TestSignals.add(TestSignals.clicks(interval: 0.4, seconds: 5),
                                     TestSignals.noise(amplitude: 0.05, seconds: 5))
        var raw: [AudioFeatures] = []
        signal.withUnsafeBufferPointer { analyzer.process(mono: $0) { raw.append($0) } }
        var smoothing = AudioSmoothing()
        let smooth = raw.map { smoothing.update($0, dt: analyzer.frameInterval) }

        func jitter(_ values: [Float]) -> Float {
            zip(values.dropFirst(), values).map { abs($0 - $1) }.reduce(0, +) / Float(values.count)
        }
        #expect(jitter(smooth.map(\.bands.mid)) < jitter(raw.map(\.bands.mid)) / 2)
        #expect(jitter(smooth.map(\.rms)) < jitter(raw.map(\.rms)) / 2)
        // Clicks produce transient pulses, bounded to 0…1.
        #expect(smooth.contains { $0.transient > 0.5 })
        #expect(smooth.allSatisfy { $0.transient >= 0 && $0.transient <= 1 })
    }

    @Test func silenceHoldsBrightness() {
        var smoothing = AudioSmoothing()
        var bright = AudioFeatures(); bright.isSilent = false; bright.brightness = 0.8; bright.spectralCentroid = 5_000
        for _ in 0..<100 { smoothing.update(bright, dt: 0.02) }
        let held = smoothing.update(.silent, dt: 0.02)
        #expect(abs(held.brightness - 0.8) < 0.01 && held.spectralCentroid == 5_000)
    }
}

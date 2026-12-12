import Foundation
import Testing
@testable import AURALIS

/// Milestone 5.1b: kick and snare hits, faster continuous response and the
/// reactivity setting.
struct ReactivityTests {
    static let rate = TestSignals.sampleRate

    /// Kick-like hits: a 55 Hz tone with a fast decay, every `interval` s.
    static func kicks(interval: Double, seconds: Double, amplitude: Float = 0.8) -> [Float] {
        var signal = TestSignals.silence(seconds: seconds)
        let length = Int(0.25 * rate)
        var start = Int(0.5 * rate)
        while start + length < signal.count {
            for index in 0..<length {
                let t = Double(index) / rate
                signal[start + index] += amplitude * Float(sin(2 * .pi * 55 * t) * exp(-t / 0.06))
            }
            start += Int(interval * rate)
        }
        return signal
    }

    /// Feeds `signal` through the analyzer and the default smoothing and
    /// returns the start times of each kick and snare pulse.
    static func hits(in signal: [Float]) throws -> (kicks: [Double], snares: [Double]) {
        let analyzer = try AudioAnalyzer(sampleRate: rate)
        var smoothing = AudioSmoothing()
        var kicks: [Double] = [], snares: [Double] = []
        var lastTime: Double?
        signal.withUnsafeBufferPointer { buffer in
            analyzer.process(mono: buffer) { raw in
                let dt = lastTime.map { raw.time - $0 } ?? 1024 / rate
                lastTime = raw.time
                let firedKick = smoothing.kickPulse.update(level: (raw.bands.subBass + raw.bands.bass) / 2, dt: dt)
                let firedSnare = smoothing.snarePulse.update(level: (raw.bands.mid + raw.bands.highMid) / 2, dt: dt)
                if firedKick { kicks.append(raw.time) }
                if firedSnare { snares.append(raw.time) }
            }
        }
        return (kicks, snares)
    }

    @Test func everyKickIsDetectedOnceAndClose() throws {
        // 120 BPM kicks over a steady mid pad, so the snare band is busy but steady.
        let pad = TestSignals.sine(frequency: 900, amplitude: 0.1, seconds: 8)
        let signal = TestSignals.add(Self.kicks(interval: 0.5, seconds: 8), pad)
        let hits = try Self.hits(in: signal)
        let expected = stride(from: 0.5, to: 7.6, by: 0.5).map { $0 }
        // The pad's own start may count once; ignore it.
        let kicks = hits.kicks.filter { $0 > 0.3 }
        #expect(kicks.count == expected.count, "kicks at \(hits.kicks)")
        // Each detection lands within ~2 hops (frame time is the window end).
        for kick in expected {
            #expect(kicks.contains { $0 >= kick && $0 - kick < 0.12 }, "missed \(kick): \(hits.kicks)")
        }
        #expect(hits.snares.count <= 2, "snare false positives: \(hits.snares)")
    }

    @Test func snaresFireOnNoiseHitsAndNotTheKickOverABassBed() throws {
        let bed = TestSignals.sine(frequency: 50, amplitude: 0.4, seconds: 8)
        let signal = TestSignals.add(TestSignals.clicks(interval: 0.5, seconds: 8, amplitude: 0.6), bed)
        let hits = try Self.hits(in: signal)
        #expect(hits.snares.count >= 13, "snares at \(hits.snares)")
        #expect(hits.kicks.count <= 2, "kick false positives: \(hits.kicks)")
    }

    @Test func steadySoundsProduceNoHits() throws {
        let signal = TestSignals.add(TestSignals.sine(frequency: 60, amplitude: 0.4, seconds: 6),
                                     TestSignals.noise(amplitude: 0.1, seconds: 6))
        let hits = try Self.hits(in: signal)
        // The onset of the sound itself may count once.
        #expect(hits.kicks.filter { $0 > 0.5 }.isEmpty, "\(hits.kicks)")
        #expect(hits.snares.filter { $0 > 0.5 }.isEmpty, "\(hits.snares)")
    }

    static let dt = 1.0 / 30

    /// A listening engine (presence settled) fed one kick pulse; returns
    /// camera punch and exposure per frame afterwards.
    static func kickResponse(reactivity: Float) -> [(punch: Float, exposure: Float)] {
        var engine = BehaviorEngine()
        engine.setReactivity(reactivity)
        let music = BehaviorEngineTests.music
        for _ in 0..<(8 * 30) { engine.update(features: music, dt: dt) }
        var smoothing = BandPulse()
        for _ in 0..<30 { smoothing.update(level: 0.5, dt: dt) }    // settled baseline
        var trace: [(Float, Float)] = []
        for frame in 0..<30 {
            // Normalized level steps up by 0.2 at frame 1 and stays.
            smoothing.update(level: frame == 0 ? 0.5 : 0.7, dt: dt)
            var features = music
            features.kick = smoothing.pulse
            let output = engine.update(features: features, dt: dt)
            trace.append((output[.cameraPunch], output[.exposure]))
        }
        return trace
    }

    @Test func aKickFlashesTheLightWithoutZoomingThenSettles() {
        let trace = Self.kickResponse(reactivity: 1)
        let baselineExposure = trace[0].exposure
        // No zoom at all (removed at the owner's request, TD-024).
        #expect(trace.allSatisfy { $0.punch == 0 })
        // The hit shows on the very frame it arrives.
        #expect(trace[1].exposure > baselineExposure + 0.08, "\(trace.prefix(16).map { $0.exposure })")
        // Gone within half a second.
        #expect(abs(trace[15].exposure - baselineExposure) < 0.03)
    }

    @Test func reactivityScalesHitsAndSpeed() {
        let none = Self.kickResponse(reactivity: 0)
        let strong = Self.kickResponse(reactivity: 2)
        let normal = Self.kickResponse(reactivity: 1)
        func flash(_ trace: [(punch: Float, exposure: Float)]) -> Float { trace[1].exposure - trace[0].exposure }
        #expect(abs(flash(none)) < 0.01)
        #expect(flash(strong) > flash(normal))

        // Continuous routes: 2^(1 − r) time scale.
        #expect(BehaviorEngine.timeScale(reactivity: 1) == 1)
        #expect(BehaviorEngine.timeScale(reactivity: 2) == 0.5)
        #expect(BehaviorEngine.timeScale(reactivity: 0) == 2)
        func rise(_ reactivity: Float) -> Float {
            var engine = BehaviorEngine()
            engine.setReactivity(reactivity)
            for _ in 0..<(3 * 30) { engine.update(features: BehaviorEngineTests.music, dt: Self.dt) }
            var loud = BehaviorEngineTests.music
            loud.bands.subBass = 1; loud.bands.bass = 1
            for _ in 0..<9 { engine.update(features: loud, dt: Self.dt) }   // 0.3 s
            return engine.output[.deformation]
        }
        #expect(rise(2) > rise(1) && rise(1) > rise(0))
    }

    @Test func hitSignalsAreNotAdaptivelyNormalized() {
        // Between hits the kick is 0: its routes must add nothing, even after
        // the normalizer has learned a mean near 0.
        var engine = BehaviorEngine()
        var music = BehaviorEngineTests.music
        music.kick = 0
        music.snare = 0
        for _ in 0..<(20 * 30) { engine.update(features: music, dt: Self.dt) }
        let quiet = engine.output[.exposure]
        // A tiny hit must stay tiny (an adapted near-zero mean would blow it up).
        music.kick = 0.001
        engine.update(features: music, dt: Self.dt)
        #expect(abs(engine.output[.exposure] - quiet) < 0.002)
    }

    @Test func reactivityIsStoredClampedAndDefaultsForOldSettings() throws {
        var settings = VisualSettings.standard
        settings.reactivity = 7
        #expect(settings.clamped().reactivity == 2)
        let old = Data(#"{"deformation":1.2}"#.utf8)
        let decoded = try JSONDecoder().decode(VisualSettings.self, from: old)
        #expect(decoded.reactivity == 1)
    }

    @MainActor @Test func cameraMovementZeroAlsoStopsThePunch() {
        let simulation = WorldSimulation(seed: 3)
        var settings = VisualSettings.standard
        settings.cameraMovement = 0
        simulation.setVisualSettings(settings)
        var hit = BehaviorEngineTests.music
        hit.kick = 1
        simulation.audioFeed = { hit }
        var time = 0.0
        simulation.advance(to: time)
        let start = simulation.state.camera.position
        for _ in 0..<(4 * 30) { time += Self.dt; simulation.advance(to: time) }
        #expect(simulation.state.camera.position == start)
    }
}

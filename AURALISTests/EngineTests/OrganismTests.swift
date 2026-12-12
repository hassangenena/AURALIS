import Foundation
import Metal
import Testing
import simd
@testable import AURALIS

/// Milestone 5.1c: musical content (voice, harmony, hi-hats), predicted
/// kicks, and the organism changes they drive.
struct OrganismTests {
    static let rate = TestSignals.sampleRate

    /// Sum of sines with a gentle 1/n harmonic series (a tonal "note").
    static func tones(_ frequencies: [Double], seconds: Double, amplitude: Float = 0.15) -> [Float] {
        var signal = TestSignals.silence(seconds: seconds)
        for frequency in frequencies {
            for harmonic in 1...3 {
                let a = amplitude / Float(harmonic)
                for index in signal.indices {
                    signal[index] += a * Float(sin(2 * .pi * frequency * Double(harmonic) * Double(index) / rate))
                }
            }
        }
        return signal
    }

    /// Smoothed frames for a signal (analyzer + default smoothing).
    static func frames(_ signal: [Float]) throws -> [AudioFeatures] {
        let analyzer = try AudioAnalyzer(sampleRate: rate)
        var smoothing = AudioSmoothing()
        var out: [AudioFeatures] = []
        var lastTime: Double?
        signal.withUnsafeBufferPointer { buffer in
            analyzer.process(mono: buffer) { raw in
                let dt = lastTime.map { raw.time - $0 } ?? 1024 / rate
                lastTime = raw.time
                out.append(smoothing.update(raw, dt: dt))
            }
        }
        return out
    }

    @Test func chordChangesRegisterAndMoveTheHarmonicCentre() throws {
        // C major and F♯ major (a tritone apart: opposite on the circle of
        // fifths), two seconds each.
        let c = Self.tones([261.6, 329.6, 392.0], seconds: 2)
        let fSharp = Self.tones([370.0, 466.2, 554.4], seconds: 2)
        let frames = try Self.frames(c + fSharp + c)
        func window(_ from: Double, _ to: Double) -> [AudioFeatures] { frames.filter { $0.time >= from && $0.time < to } }
        let changeAtSwitch = window(2.0, 2.4).map(\.harmonicChange).max() ?? 0
        let steady = window(1.2, 1.9).map(\.harmonicChange).max() ?? 1
        #expect(changeAtSwitch > 0.3, "change at switch \(changeAtSwitch)")
        #expect(steady < 0.1, "steady \(steady)")
        let centreC = try #require(window(1.6, 1.9).last?.tonalVector)
        let centreFSharp = try #require(window(3.6, 3.9).last?.tonalVector)
        #expect(simd_length(centreC) > 0.2 && simd_length(centreFSharp) > 0.2)
        let cosine = simd_dot(simd_normalize(centreC), simd_normalize(centreFSharp))
        #expect(cosine < 0, "C and F♯ should point apart: cos \(cosine)")
    }

    @Test func voiceIsTonalVoiceRangeEnergyNotNoise() throws {
        let sung = try Self.frames(Self.tones([440], seconds: 2, amplitude: 0.3))
        let hiss = try Self.frames(TestSignals.noise(amplitude: 0.3, seconds: 2))
        let voiced = sung.last?.voice ?? 0
        let noisy = hiss.last?.voice ?? 1
        #expect(voiced > 0.3, "voice on a tone \(voiced)")
        #expect(noisy < 0.15, "voice on noise \(noisy)")
    }

    @Test func hiHatsPulse() throws {
        let bed = TestSignals.sine(frequency: 80, amplitude: 0.3, seconds: 6)
        let frames = try Self.frames(TestSignals.add(TestSignals.clicks(interval: 0.25, seconds: 6, amplitude: 0.4), bed))
        var hits = 0, previous: Float = 0
        for frame in frames where frame.time > 0.4 {
            if frame.hat > 0.5 && previous <= 0.5 { hits += 1 }
            previous = frame.hat
        }
        // Clicks every 0.25 s from 0.5 s: 22 of them.
        #expect(hits >= 18 && hits <= 23, "hat hits \(hits)")
    }

    @Test func lockedKicksAreShownAheadOfTheSound() throws {
        let kicks = ReactivityTests.kicks(interval: 0.5, seconds: 16)
        let pad = TestSignals.sine(frequency: 900, amplitude: 0.05, seconds: 16)
        let frames = try Self.frames(TestSignals.add(kicks, pad))
        // Rising edges of the kick pulse after the grid has had time to lock.
        var edges: [Double] = []
        var previous: Float = 0
        for frame in frames {
            if frame.kick > 0.5 && previous <= 0.5 { edges.append(frame.time) }
            previous = frame.kick
        }
        // (After the last kick the grid still predicts one more beat.)
        let late = edges.filter { $0 > 10 && $0 < 15.7 }
        let expected = stride(from: 10.5, to: 15.6, by: 0.5).map { $0 }
        #expect(late.count == expected.count, "edges \(late)")
        for kick in expected {
            // Shown 50–150 ms before the kick's audio reaches the analyzer.
            #expect(late.contains { kick - $0 > 0.05 && kick - $0 < 0.15 }, "kick \(kick): \(late)")
        }
    }

    @Test func growthIsContinuousAndBounded() {
        let lobes = FrameRenderer.organismLobes(time: 12.3, spread: 1)
        let tiny = FrameRenderer.grown(lobes, by: 0.001)
        for (a, b) in zip(lobes, tiny) { #expect(simd_distance(a, b) < 0.01) }
        for time in stride(from: 0.0, to: 200, by: 7.3) {
            let original = FrameRenderer.organismLobes(time: time, spread: 1)
            for (lobe, grown) in zip(original, FrameRenderer.grown(original, by: 1)) {
                let reach = simd_length(SIMD3(grown.x, grown.y, grown.z)) + grown.w
                let before = simd_length(SIMD3(lobe.x, lobe.y, lobe.z)) + lobe.w
                #expect(reach <= max(before, FrameRenderer.maximumLobeReach) + 1e-4)
                #expect(reach >= before - 1e-4 || reach >= FrameRenderer.maximumLobeReach - 1e-3)
            }
        }
    }

    @Test func innerColourFollowsTheHarmonicCentre() {
        let accent = SIMD3<Float>(0.4, 0.5, 0.6)
        #expect(BehaviorOutput.innerColor(centre: .zero, accent: accent) == accent)
        let a = BehaviorOutput.innerColor(centre: SIMD2(0.5, 0), accent: accent)
        let b = BehaviorOutput.innerColor(centre: SIMD2(-0.5, 0), accent: accent)
        #expect(simd_distance(a, b) > 0.1)
        #expect(simd_reduce_min(a) >= 0 && simd_reduce_min(b) >= 0)
    }

    @Test func musicalContentDrivesTheOrganism() {
        var engine = BehaviorEngine()
        var music = BehaviorEngineTests.music
        for _ in 0..<(6 * 30) { engine.update(features: music, dt: 1.0 / 30) }
        let calm = engine.output
        music.voice = 0.5
        music.harmonicChange = 0.6
        music.hat = 1
        for _ in 0..<15 { engine.update(features: music, dt: 1.0 / 30) }
        let active = engine.output
        #expect(active[.innerLight] > calm[.innerLight] + 0.2)
        #expect(active[.stretch] > calm[.stretch] + 0.1)
        #expect(active[.ridges] > calm[.ridges] + 0.2)
        #expect(active[.ripple] > calm[.ripple] + 0.3)
    }

    @Test func organismChangesRenderVisiblyAndCleanly() throws {
        let context = try RenderContext()
        let base = SettingsTests.sampleState()
        let neutral = try SettingsRenderTests.render(base, quality: .standard, context: context)
        var state = base
        state.organism = OrganismState(twist: 1, stretch: 1, ripple: 1, ridges: 1, growth: 1, innerLight: 1.5,
                                       innerColor: SIMD3(1.0, 0.35, 0.6))
        let shaped = try SettingsRenderTests.render(state, quality: .standard, context: context)
        let mean = SettingsRenderTests.mean(shaped)
        #expect(mean > 8 && mean < 150, "mean \(mean)")
        let changed = zip(neutral, shaped).filter { abs(Int($0) - Int($1)) > 6 }.count
        #expect(changed > neutral.count / 20, "changed \(changed)")
        try SettingsRenderTests.write(shaped, name: "organism-extreme")
        try SettingsRenderTests.write(neutral, name: "organism-neutral")
        var squat = base
        squat.organism = OrganismState(twist: 0.5, stretch: -0.3, ripple: 0.5, ridges: 0.5, growth: -0.3, innerLight: 0.5)
        let squatPixels = try SettingsRenderTests.render(squat, quality: .standard, context: context)
        try SettingsRenderTests.write(squatPixels, name: "organism-squat")
        var skin = base
        skin.organism = OrganismState(ripple: 1, ridges: 1)
        let skinPixels = try SettingsRenderTests.render(skin, quality: .standard, context: context)
        let skinChanged = zip(neutral, skinPixels).filter { abs(Int($0) - Int($1)) > 6 }.count
        #expect(skinChanged > neutral.count / 100, "skin changed \(skinChanged)")
        try SettingsRenderTests.write(skinPixels, name: "organism-skin")
    }
}

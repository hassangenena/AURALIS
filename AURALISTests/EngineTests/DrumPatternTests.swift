import Foundation
import Testing
@testable import AURALIS

/// Milestone 5.1d: learned kick and snare patterns shown ahead of the sound.
struct DrumPatternTests {
    static let rate = TestSignals.sampleRate

    /// A one-bar drum pattern at `bpm`, repeated: kicks and snares at the
    /// given sixteenth-note slots (0…15).
    static func groove(bpm: Double, kicks: [Int], snares: [Int], seconds: Double) -> (signal: [Float], kickTimes: [Double], snareTimes: [Double]) {
        var signal = TestSignals.add(TestSignals.silence(seconds: seconds),
                                     TestSignals.sine(frequency: 900, amplitude: 0.03, seconds: seconds))
        let sixteenth = 60 / bpm / 4
        var kickTimes: [Double] = [], snareTimes: [Double] = []
        let snareBurst = TestSignals.noise(amplitude: 0.5, seconds: 0.08, seed: 11)
        var bar = 0.5
        while bar + 16 * sixteenth < seconds - 0.3 {
            for slot in kicks {
                let start = bar + Double(slot) * sixteenth
                kickTimes.append(start)
                let first = Int(start * rate)
                for index in 0..<Int(0.2 * rate) where first + index < signal.count {
                    let t = Double(index) / rate
                    signal[first + index] += 0.8 * Float(sin(2 * .pi * 55 * t) * exp(-t / 0.05))
                }
            }
            for slot in snares {
                let start = bar + Double(slot) * sixteenth
                snareTimes.append(start)
                let first = Int(start * rate)
                for (index, sample) in snareBurst.enumerated() where first + index < signal.count {
                    signal[first + index] += sample * Float(exp(-Double(index) / (0.02 * rate)))
                }
            }
            bar += 16 * sixteenth
        }
        return (signal, kickTimes, snareTimes)
    }

    static func edges(_ frames: [AudioFeatures], _ value: KeyPath<AudioFeatures, Float>) -> [Double] {
        var edges: [Double] = []
        var previous: Float = 0
        for frame in frames {
            if frame[keyPath: value] > 0.5 && previous <= 0.5 { edges.append(frame.time) }
            previous = frame[keyPath: value]
        }
        return edges
    }

    /// Share of `hits` after `from` that were shown 40–160 ms before the
    /// sound, and the hits that were not.
    static func early(_ edges: [Double], hits: [Double], from: Double) -> (share: Double, missed: [Double]) {
        let checked = hits.filter { $0 > from && $0 < (hits.last ?? 0) - 0.1 }
        let missed = checked.filter { hit in !edges.contains { hit - $0 > 0.04 && hit - $0 < 0.16 } }
        return (Double(checked.count - missed.count) / Double(max(checked.count, 1)), missed)
    }

    @Test func syncopatedKicksAndBackbeatSnaresAreShownAhead() throws {
        // 90 BPM: kicks on every beat plus the "and" of beat three; snares on
        // beats two and four.
        let groove = Self.groove(bpm: 90, kicks: [0, 4, 8, 10, 12], snares: [4, 12], seconds: 30)
        let frames = try OrganismTests.frames(groove.signal)
        let kicks = Self.early(Self.edges(frames, \.kick), hits: groove.kickTimes, from: 18)
        let snares = Self.early(Self.edges(frames, \.snare), hits: groove.snareTimes, from: 18)
        #expect(kicks.share > 0.9, "kicks shown early \(kicks.share), missed \(kicks.missed)")
        #expect(snares.share > 0.9, "snares shown early \(snares.share), missed \(snares.missed)")
        // No doubled pulses: about one kick edge per kick.
        // (After the groove ends the pattern keeps predicting for a while;
        // only the span with kicks is counted.)
        let end = (groove.kickTimes.last ?? 0) + 0.1
        let kickEdges = Self.edges(frames, \.kick).filter { $0 > 18 && $0 < end }
        let kickCount = groove.kickTimes.filter { $0 > 18.1 && $0 < end + 0.1 }.count
        #expect(abs(kickEdges.count - kickCount) <= 2, "\(kickEdges.count) edges for \(kickCount) kicks: \(kickEdges.map { String(format: "%.2f", $0) }) kicks \(groove.kickTimes.filter { $0 > 18.1 && $0 < 29.1 }.map { String(format: "%.2f", $0) })")
        let late = try #require(frames.last { $0.time < 28 })
        #expect(late.beatLocked)
    }

    @Test func aSlotThatStopsHittingStopsBeingPredicted() {
        var pattern = HitPattern.kicks
        let grid = BeatGrid(time: 1, index: 0, period: 0.5)
        // Slot 0 starts predicted; bars pass with no hits at all.
        var fired = 0
        var time = 0.5
        while time < 6 {
            if pattern.advance(now: time, grid: grid, lead: 0.1) != nil { fired += 1 }
            time += 0.02
        }
        // A few beats fire before the probability falls below the threshold.
        #expect(fired > 0 && fired <= 6, "fired \(fired)")
        #expect(pattern.probability[0] < pattern.threshold)
    }

    @Test func snaresAndTomsDoNotCountAsKicks() throws {
        // Noise-burst snares and a 180 Hz "tom" (both reach the bass band)
        // over a quiet bed (real music never drops to digital silence between
        // hits; out of silence any attack leaks into every band): no kicks.
        // Real kicks in the same signal still count.
        let bed = TestSignals.add(TestSignals.sine(frequency: 45, amplitude: 0.05, seconds: 6),
                                  TestSignals.sine(frequency: 1_000, amplitude: 0.02, seconds: 6))
        var signal = TestSignals.add(TestSignals.clicks(interval: 0.5, seconds: 6, amplitude: 0.6), bed)
        let tom = (0..<Int(0.15 * Self.rate)).map { i -> Float in
            let t = Double(i) / Self.rate
            return 0.5 * Float(sin(2 * .pi * 180 * t) * exp(-t / 0.05)) + 0.3 * Float(sin(2 * .pi * 900 * t) * exp(-t / 0.02))
        }
        var start = Int(0.75 * Self.rate)
        while start + tom.count < signal.count {
            for (index, sample) in tom.enumerated() { signal[start + index] += sample }
            start += Int(1.0 * Self.rate)
        }
        let frames = try OrganismTests.frames(signal)
        let kicks = Self.edges(frames, \.kick).filter { $0 > 0.4 }
        #expect(kicks.count <= 1, "kicks on snares/toms: \(kicks)")
        // Kicks between the other hits (a kick on the same instant as a
        // snare reads as a snare: a known limit).
        let offsetKicks = TestSignals.silence(seconds: 0.125) + ReactivityTests.kicks(interval: 1, seconds: 5.875)
        let withKicks = try OrganismTests.frames(TestSignals.add(signal, offsetKicks))
        let real = Self.edges(withKicks, \.kick).filter { $0 > 0.4 }
        #expect(real.count >= 4, "real kicks \(real)")
    }
}

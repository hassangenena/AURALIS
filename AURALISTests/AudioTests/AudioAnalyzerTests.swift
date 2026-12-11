import Testing
@testable import AURALIS

struct AudioAnalyzerTests {
    private func analyse(_ signal: [Float], chunk: Int = 512) throws -> [AudioFeatures] {
        let analyzer = try AudioAnalyzer(sampleRate: TestSignals.sampleRate)
        var frames: [AudioFeatures] = []
        var start = 0
        while start < signal.count {
            let end = min(start + chunk, signal.count)
            signal[start..<end].withUnsafeBufferPointer { analyzer.process(mono: $0) { frames.append($0) } }
            start = end
        }
        return frames
    }

    @Test func oneFramePerHopWhateverTheChunkSize() throws {
        let signal = TestSignals.noise(seconds: 1)
        for chunk in [1, 100, 480, 1024, 4096, 48_000] {
            let frames = try analyse(signal, chunk: chunk)
            #expect(frames.count == signal.count / 1024, "chunk \(chunk): \(frames.count) frames")
            #expect(frames.last?.time == Double(signal.count / 1024) * 1024 / 48_000)
        }
    }

    @Test func chunkingDoesNotChangeTheResult() throws {
        let signal = TestSignals.add(TestSignals.sine(frequency: 220, amplitude: 0.3, seconds: 1),
                                     TestSignals.clicks(interval: 0.3, seconds: 1))
        #expect(try analyse(signal, chunk: 333) == analyse(signal, chunk: 4096))
    }

    @Test func silenceIsSilent() throws {
        let frames = try analyse(TestSignals.silence(seconds: 1))
        #expect(frames.allSatisfy { $0.isSilent && $0.rms == 0 && $0.bands == FrequencyBands() && $0.onsetStrength == 0 })
    }

    @Test func rmsAndPeakOfASine() throws {
        let frame = try #require(try analyse(TestSignals.sine(frequency: 440, amplitude: 0.5, seconds: 1)).last)
        #expect(abs(frame.rms - 0.5 / 2.0.squareRoot().f) < 0.005)
        #expect(abs(frame.peak - 0.5) < 0.005)
        #expect(abs(frame.loudnessDB - (-9.03)) < 0.1)    // 20·log10(0.354)
        #expect(!frame.isSilent)
    }

    @Test(arguments: [(35.15625, 0), (120.0, 1), (350.0, 2), (1_000.0, 3), (3_000.0, 4), (8_000.0, 5)])
    func eachBandHearsItsOwnRange(frequency: Double, band: Int) throws {
        let frame = try #require(try analyse(TestSignals.sine(frequency: frequency, amplitude: 0.5, seconds: 1)).last)
        let levels = frame.bandLevels.values
        // The sine's own band reads its full level (−9 dBFS); others far below.
        // (35.156 Hz is bin-centred: the 20–60 Hz band is only 3 bins wide.)
        #expect(abs(levels[band] - (-9.03)) < 0.5, "band \(band) at \(levels[band]) dB")
        for other in levels.indices where other != band {
            #expect(levels[other] < levels[band] - 20, "band \(other) leaks: \(levels[other]) dB")
        }
        #expect(frame.bands.values[band] > 0.9)
    }

    @Test func centroidFollowsPitchAndNoiseIsBright() throws {
        let low = try #require(try analyse(TestSignals.sine(frequency: 200, amplitude: 0.5, seconds: 1)).last)
        let high = try #require(try analyse(TestSignals.sine(frequency: 4_000, amplitude: 0.5, seconds: 1)).last)
        let noise = try #require(try analyse(TestSignals.noise(seconds: 1)).last)
        #expect(abs(low.spectralCentroid - 200) < 15)
        #expect(abs(high.spectralCentroid - 4_000) < 60)
        #expect(low.brightness < high.brightness && high.brightness < noise.brightness)
        #expect(noise.spectralCentroid > 6_000)
    }

    @Test func steadyToneHasNoFluxButANewToneDoes() throws {
        let tone = TestSignals.sine(frequency: 440, amplitude: 0.4, seconds: 1)
        let switched = tone + TestSignals.add(tone, TestSignals.sine(frequency: 3_000, amplitude: 0.4, seconds: 1))
        let frames = try analyse(switched)
        let steady = frames[20..<45]                         // inside the first second
        #expect(steady.allSatisfy { $0.spectralFlux < 0.02 && $0.onsetStrength == 0 })
        let change = frames[46..<52]                         // around t = 1 s
        #expect((change.map(\.spectralFlux).max() ?? 0) > 0.15)
        #expect((change.map(\.onsetStrength).max() ?? 0) > 0.8)
    }

    @Test func soundAfterDigitalSilenceIsAnOnset() throws {
        // Clicks in pure silence: every frame between clicks is gated
        // silent. Each click must still read as an onset (found live, 3.2).
        let frames = try analyse(TestSignals.clicks(interval: 0.25, seconds: 5))
        var rising = 0, previous: Float = 0
        for frame in frames {
            if frame.onsetStrength >= 0.5, previous < 0.5 { rising += 1 }
            previous = frame.onsetStrength
        }
        #expect((17...20).contains(rising), "rising onsets: \(rising) for 19 clicks")
    }

    @Test func clicksAreOnsetsAndTheGapsAreNot() throws {
        let frames = try analyse(TestSignals.add(TestSignals.clicks(interval: 0.5, seconds: 6),
                                                 TestSignals.noise(amplitude: 0.002, seconds: 6)))
        // Click times: 0.5, 1.0, … 5.5 s. A frame "sees" a click if one falls
        // inside its newest hop (21 ms) or the hop before.
        func nearClick(_ time: Double) -> Bool {
            let phase = (time - 0.5).truncatingRemainder(dividingBy: 0.5)
            return time >= 0.5 && (phase < 0.05 || phase > 0.48)
        }
        let strong = frames.filter { $0.onsetStrength > 0.5 }
        #expect(strong.count >= 10, "only \(strong.count) onsets for 11 clicks")
        #expect(strong.allSatisfy { nearClick($0.time) }, "onsets away from clicks: \(strong.filter { !nearClick($0.time) }.map(\.time))")
    }

    @Test func energyVariationAndDynamicRangeSeparateSteadyFromPulsing() throws {
        let steady = try #require(try analyse(TestSignals.noise(amplitude: 0.3, seconds: 4)).last)
        // Noise gated on and off every 0.25 s.
        var gated = TestSignals.noise(amplitude: 0.3, seconds: 4)
        for index in gated.indices where (index / 12_000) % 2 == 1 { gated[index] *= 0.03 }
        let pulsing = try #require(try analyse(gated).last)
        #expect(steady.energyVariation < 0.1 && steady.dynamicRange < 2)
        #expect(pulsing.energyVariation > 0.5 && pulsing.dynamicRange > 20)
    }

    @Test func interleavedStereoIsDownMixed() throws {
        let left = TestSignals.sine(frequency: 500, amplitude: 0.5, seconds: 0.5)
        var stereo = [Float](repeating: 0, count: left.count * 2)
        for index in left.indices { stereo[2 * index] = left[index]; stereo[2 * index + 1] = left[index] }
        let analyzer = try AudioAnalyzer(sampleRate: TestSignals.sampleRate)
        var last: AudioFeatures?
        stereo.withUnsafeBufferPointer { analyzer.process(interleaved: $0, channelCount: 2) { last = $0 } }
        let mono = try #require(try analyse(left).last)
        #expect(last == mono)
    }

    @Test func nonFiniteSamplesAreIgnored() throws {
        var signal = TestSignals.sine(frequency: 300, amplitude: 0.3, seconds: 1)
        signal[10_000] = .nan; signal[20_000] = .infinity
        let frames = try analyse(signal)
        #expect(frames.allSatisfy { $0.rms.isFinite && $0.spectralFlux.isFinite && $0.dynamicRange.isFinite })
    }

    @Test func analysisIsCheap() throws {
        // One minute of 48 kHz audio must analyse far faster than real time
        // (60 s); even an unoptimised Debug build manages it in a few seconds.
        let minute = TestSignals.noise(seconds: 60)
        let analyzer = try AudioAnalyzer(sampleRate: TestSignals.sampleRate)
        var count = 0
        // CPU time of this thread, not wall time: other processes (e.g.
        // Spotlight indexing) must not fail the test.
        func threadCPUSeconds() -> Double {
            var time = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
            return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
        }
        let start = threadCPUSeconds()
        minute.withUnsafeBufferPointer { analyzer.process(mono: $0) { _ in count += 1 } }
        let cpu = threadCPUSeconds() - start
        #expect(count == minute.count / 1024)
        // Debug takes ~4–6.5 s here, Release ~0.5 s. Under load the thread
        // can land on an M1 efficiency core, 2–3× slower per CPU second, so
        // the limit only guards "far faster than real time" (4× at worst).
        #expect(cpu < 15, "took \(cpu) s of CPU")
    }
}

private extension Double { var f: Float { Float(self) } }

import Accelerate

/// Turns a stream of PCM samples into `AudioFeatures` frames
/// (milestone 3.1, TD-018).
///
/// Samples arrive in chunks of any size (whatever the capture layer
/// delivers); the analyzer down-mixes them to mono, keeps the last `fftSize`
/// samples and analyses them every `hopSize` samples. At 48 kHz with the
/// defaults (4096 / 1024) that is a frame every 21 ms over an 85 ms window:
/// fine enough in time for onsets, and 11.7 Hz bins, so the 20–60 Hz
/// sub-bass band gets 3–4 bins of its own.
///
/// Source-independent: it knows nothing about ScreenCaptureKit or any app.
/// Not thread-safe: feed it from one thread (the capture queue). Per frame it
/// allocates only two six-element arrays; buffers are preallocated.
///
/// Band edges are only as sharp as the window allows: the Hann main lobe is
/// ±2 bins (±23 Hz), so a tone within ~25 Hz of an edge (e.g. 40 Hz vs the
/// 60 Hz sub-bass/bass edge) shows up in both bands.
final class AudioAnalyzer {
    let sampleRate: Double
    let fftSize: Int
    let hopSize: Int

    private let fft: FFTProcessor
    /// Last `fftSize` mono samples, oldest first after `linearize()`.
    private var ring: [Float]
    private var ringWrite = 0
    private var samplesUntilHop: Int
    private var linear: [Float]
    private var power: [Float]
    private var magnitude: [Float]
    private var previousMagnitude: [Float]
    private var difference: [Float]
    private var hasPrevious = false
    private var hopPeak: Float = 0
    private var framesAnalysed = 0
    private var mixBuffer: [Float] = []

    /// First and last+1 bin of each band.
    private let bandBins: [Range<Int>]
    private let centroidBins: Range<Int>
    private let binFrequencies: [Float]
    /// Pitch analysis (5.1c): bins of 110–2 000 Hz with their pitch class
    /// (0 = C), and the voice range 250–3 500 Hz.
    private let pitchBins: Range<Int>
    private let pitchClasses: [Int]
    private let voiceBins: Range<Int>
    private var voiceScratch: [Float]
    private var chroma = [Float](repeating: 0, count: 12)
    private var recentChroma = [Float](repeating: 0, count: 12)
    private var contextChroma = [Float](repeating: 0, count: 12)
    /// Unit vector of each pitch class on the circle of fifths.
    private static let fifths: [SIMD2<Float>] = (0..<12).map {
        let angle = 2 * Float.pi * Float(($0 * 7) % 12) / 12
        return SIMD2(cos(angle), sin(angle))
    }

    // Rolling histories for the slower statistics.
    private var fluxHistory: RollingWindow
    private var rmsHistory: RollingWindow
    private var loudnessHistory: RollingWindow
    private var sortScratch: [Float]

    /// Seconds of history behind the onset threshold, the energy variation
    /// and the dynamic range.
    static let onsetWindow: Double = 1.0
    static let variationWindow: Double = 2.0
    static let dynamicRangeWindow: Double = 3.0
    /// Frames of flux history (~0.25 s) needed before onsets are reported.
    static let minimumOnsetHistory = 12

    init(sampleRate: Double, fftSize: Int = 4096, hopSize: Int = 1024) throws {
        precondition(sampleRate > 0 && hopSize > 0 && hopSize <= fftSize, "AudioAnalyzer: invalid configuration")
        self.sampleRate = sampleRate
        self.fftSize = fftSize
        self.hopSize = hopSize
        fft = try FFTProcessor(size: fftSize)
        ring = [Float](repeating: 0, count: fftSize)
        linear = [Float](repeating: 0, count: fftSize)
        samplesUntilHop = hopSize
        let bins = fftSize / 2
        power = [Float](repeating: 0, count: bins)
        magnitude = [Float](repeating: 0, count: bins)
        previousMagnitude = [Float](repeating: 0, count: bins)
        difference = [Float](repeating: 0, count: bins)

        let binWidth = sampleRate / Double(fftSize)
        func bin(_ frequency: Double) -> Int { min(max(Int((frequency / binWidth).rounded()), 1), bins) }
        bandBins = FrequencyBands.edges.map { bin($0.low)..<max(bin($0.high), bin($0.low) + 1) }
        centroidBins = bin(20)..<bin(min(16_000, sampleRate / 2))
        binFrequencies = (0..<bins).map { Float(Double($0) * binWidth) }
        pitchBins = bin(110)..<bin(2_000)
        pitchClasses = pitchBins.map {
            let semitones = 12 * log2(Double($0) * binWidth / 440) + 9   // A = 9 above C
            return ((Int(semitones.rounded()) % 12) + 12) % 12
        }
        voiceBins = bin(250)..<bin(3_500)
        voiceScratch = [Float](repeating: 0, count: voiceBins.count)

        let framesPerSecond = sampleRate / Double(hopSize)
        fluxHistory = RollingWindow(capacity: max(4, Int(Self.onsetWindow * framesPerSecond)))
        rmsHistory = RollingWindow(capacity: max(4, Int(Self.variationWindow * framesPerSecond)))
        loudnessHistory = RollingWindow(capacity: max(4, Int(Self.dynamicRangeWindow * framesPerSecond)))
        sortScratch = [Float](repeating: 0, count: max(loudnessHistory.capacity, fluxHistory.capacity))
    }

    /// Seconds between frames.
    var frameInterval: Double { Double(hopSize) / sampleRate }

    /// Feeds interleaved samples (`channelCount` channels). Calls `onFrame`
    /// for every completed hop, in order.
    func process(interleaved samples: UnsafeBufferPointer<Float>, channelCount: Int,
                 onFrame: (AudioFeatures) -> Void) {
        precondition(channelCount >= 1, "AudioAnalyzer: channelCount must be ≥ 1")
        guard channelCount > 1 else { process(mono: samples, onFrame: onFrame); return }
        guard let base = samples.baseAddress else { return }
        let frames = samples.count / channelCount
        reserveMixBuffer(frames)
        mixBuffer.withUnsafeMutableBufferPointer { mix in
            guard let out = mix.baseAddress else { return }
            // mix = Σ channel[c] (strided reads), then scale by 1/channels.
            vDSP_mmov(base, out, vDSP_Length(1), vDSP_Length(frames), vDSP_Length(channelCount), 1)
            for channel in 1..<channelCount {
                vDSP_vadd(base + channel, vDSP_Stride(channelCount), out, 1, out, 1, vDSP_Length(frames))
            }
            var gain = 1 / Float(channelCount)
            vDSP_vsmul(out, 1, &gain, out, 1, vDSP_Length(frames))
        }
        mixBuffer.withUnsafeBufferPointer { process(mono: UnsafeBufferPointer(rebasing: $0[0..<frames]), onFrame: onFrame) }
    }

    /// Feeds planar (non-interleaved) channels of equal length.
    func process(planar channels: [UnsafeBufferPointer<Float>], onFrame: (AudioFeatures) -> Void) {
        guard let first = channels.first else { return }
        guard channels.count > 1 else { process(mono: first, onFrame: onFrame); return }
        let frames = channels.map(\.count).min() ?? 0
        reserveMixBuffer(frames)
        mixBuffer.withUnsafeMutableBufferPointer { mix in
            guard let out = mix.baseAddress, let firstBase = first.baseAddress else { return }
            out.update(from: firstBase, count: frames)
            for channel in channels.dropFirst() {
                guard let channelBase = channel.baseAddress else { continue }
                vDSP_vadd(channelBase, 1, out, 1, out, 1, vDSP_Length(frames))
            }
            var gain = 1 / Float(channels.count)
            vDSP_vsmul(out, 1, &gain, out, 1, vDSP_Length(frames))
        }
        mixBuffer.withUnsafeBufferPointer { process(mono: UnsafeBufferPointer(rebasing: $0[0..<frames]), onFrame: onFrame) }
    }

    /// Feeds mono samples. Copies whole runs up to the next hop boundary
    /// into the ring with vDSP; only a run containing non-finite samples
    /// (a broken source) is cleaned sample by sample.
    func process(mono samples: UnsafeBufferPointer<Float>, onFrame: (AudioFeatures) -> Void) {
        guard let input = samples.baseAddress else { return }
        var offset = 0
        while offset < samples.count {
            let run = min(samplesUntilHop, samples.count - offset, fftSize - ringWrite)
            ring.withUnsafeMutableBufferPointer { ringPointer in
                guard let destination = ringPointer.baseAddress.map({ $0 + ringWrite }) else { return }
                destination.update(from: input + offset, count: run)
                var sum: Float = 0
                vDSP_sve(destination, 1, &sum, vDSP_Length(run))
                if !sum.isFinite {
                    // Non-finite input must not poison the histories.
                    for index in 0..<run where !destination[index].isFinite { destination[index] = 0 }
                }
                var peak: Float = 0
                vDSP_maxmgv(destination, 1, &peak, vDSP_Length(run))
                hopPeak = max(hopPeak, peak)
            }
            offset += run
            ringWrite += run
            if ringWrite == fftSize { ringWrite = 0 }
            samplesUntilHop -= run
            if samplesUntilHop == 0 {
                samplesUntilHop = hopSize
                onFrame(analyseFrame())
            }
        }
    }

    /// Grows the down-mix buffer when a source delivers a larger chunk than
    /// before (rare; capture chunks have a fixed size).
    private func reserveMixBuffer(_ frames: Int) {
        if mixBuffer.count < frames { mixBuffer = [Float](repeating: 0, count: frames) }
    }

    /// Forgets all history (for example after the source changes).
    func reset() {
        for index in ring.indices { ring[index] = 0 }
        ringWrite = 0
        samplesUntilHop = hopSize
        hasPrevious = false
        hopPeak = 0
        framesAnalysed = 0
        fluxHistory.removeAll()
        rmsHistory.removeAll()
        loudnessHistory.removeAll()
        for index in 0..<12 { recentChroma[index] = 0; contextChroma[index] = 0 }
    }

    // MARK: - Analysis

    private func analyseFrame() -> AudioFeatures {
        // Unroll the ring into time order.
        let tail = fftSize - ringWrite
        for index in 0..<tail { linear[index] = ring[ringWrite + index] }
        for index in 0..<ringWrite { linear[tail + index] = ring[index] }

        framesAnalysed += 1
        var features = AudioFeatures()
        features.time = Double(framesAnalysed) * frameInterval
        features.peak = hopPeak
        hopPeak = 0

        // Loudness over the newest hop (what changed since the last frame).
        let hopStart = fftSize - hopSize
        let meanSquare = linear.withUnsafeBufferPointer {
            vDSP.meanSquare(UnsafeBufferPointer(rebasing: $0[hopStart..<fftSize]))
        }
        features.rms = meanSquare.squareRoot()
        features.loudnessDB = AudioFeatures.decibels(power: meanSquare)
        features.isSilent = features.loudnessDB < AudioFeatures.silenceGateDB

        linear.withUnsafeBufferPointer { input in
            power.withUnsafeMutableBufferPointer { output in fft.powerSpectrum(of: input, into: output) }
        }

        rmsHistory.append(features.rms)
        loudnessHistory.append(features.loudnessDB)
        features.energyVariation = Self.coefficientOfVariation(rmsHistory)
        features.dynamicRange = dynamicRange()

        guard !features.isSilent else {
            // Silence is a zero spectrum, not a gap: the next sound is then a
            // full increase (flux 1), so a hit after a pause is an onset.
            // The flux baseline records silence as "no change".
            vDSP.fill(&previousMagnitude, with: 0)
            hasPrevious = true
            fluxHistory.append(0)
            return features
        }

        // Bands.
        var levels = [Float](repeating: AudioFeatures.floorDB, count: FrequencyBands.count)
        power.withUnsafeBufferPointer { spectrum in
            for (band, bins) in bandBins.enumerated() where bins.lowerBound < spectrum.count {
                let clamped = bins.clamped(to: 0..<spectrum.count)
                levels[band] = AudioFeatures.decibels(power: vDSP.sum(UnsafeBufferPointer(rebasing: spectrum[clamped])))
            }
        }
        features.bandLevels = FrequencyBands(levels)
        features.bands = features.bandLevels.map(AudioFeatures.normalize(db:))

        // Spectral centroid (power-weighted mean frequency) and spectral
        // flux (rectified magnitude increase relative to the frame's total
        // magnitude, so it measures change, not loudness). Vectorised: these
        // run over ~1 400 bins 47 times a second.
        let lower = centroidBins.lowerBound, length = vDSP_Length(centroidBins.count)
        var weighted: Float = 0, total: Float = 0, increase: Float = 0, size: Float = 0
        power.withUnsafeMutableBufferPointer { powerPointer in
            magnitude.withUnsafeMutableBufferPointer { magnitudePointer in
                previousMagnitude.withUnsafeMutableBufferPointer { previousPointer in
                    difference.withUnsafeMutableBufferPointer { differencePointer in
                        binFrequencies.withUnsafeBufferPointer { frequencyPointer in
                            guard let p = powerPointer.baseAddress, let m = magnitudePointer.baseAddress,
                                  let q = previousPointer.baseAddress, let d = differencePointer.baseAddress,
                                  let f = frequencyPointer.baseAddress else { return }
                            vDSP_dotpr(f + lower, 1, p + lower, 1, &weighted, length)
                            vDSP_sve(p + lower, 1, &total, length)
                            var count = Int32(powerPointer.count)
                            vvsqrtf(m, p, &count)
                            vDSP_sve(m + lower, 1, &size, length)
                            // d = m − q, then keep the positive part.
                            vDSP_vsub(q + lower, 1, m + lower, 1, d, 1, length)
                            var zero: Float = 0
                            vDSP_vthr(d, 1, &zero, d, 1, length)
                            vDSP_sve(d, 1, &increase, length)
                        }
                    }
                }
            }
        }
        if total > 0 {
            features.spectralCentroid = weighted / total
            let logPosition = log(max(features.spectralCentroid, 50) / 50) / log(Float(12_000) / 50)
            features.brightness = min(max(logPosition, 0), 1)
        }
        if hasPrevious {
            features.spectralFlux = size > 0 ? min(increase / size, 1) : 0
        }
        analysePitch(into: &features)
        swap(&magnitude, &previousMagnitude)
        hasPrevious = true

        // Onset strength: flux above its recent median, in units of its mean
        // absolute deviation from that median (with a floor so steady sounds
        // never trigger on noise). Median-based so that dense hits (4 per
        // second) don't raise their own threshold, as mean + standard
        // deviation did. Needs a short baseline first: with one or two frames
        // of history any fluctuation would read as an onset.
        if fluxHistory.count >= Self.minimumOnsetHistory {
            let (median, deviation) = fluxBaseline()
            let threshold = median + 2 * deviation
            let scale = max(2 * deviation, 0.05)
            features.onsetStrength = min(max((features.spectralFlux - threshold) / scale, 0), 1)
        }
        fluxHistory.append(features.spectralFlux)
        return features
    }

    /// Voice-range tonality, harmonic centre and harmonic change (5.1c).
    private func analysePitch(into features: inout AudioFeatures) {
        // Chroma: power per pitch class.
        for index in chroma.indices { chroma[index] = 0 }
        for (offset, bin) in pitchBins.enumerated() where bin < power.count {
            chroma[pitchClasses[offset]] += power[bin]
        }
        let total = chroma.reduce(0, +)
        guard total > 0 else { return }
        // Short (~0.1 s) and context (~1.5 s) averages of the normalized
        // chroma; change = 1 − cosine similarity between them.
        let dt = Float(frameInterval)
        let short = 1 - exp(-dt / 0.1), long = 1 - exp(-dt / 1.5)
        var vector = SIMD2<Float>(0, 0)
        var dot: Float = 0, recentNorm: Float = 0, contextNorm: Float = 0
        for index in 0..<12 {
            let value = chroma[index] / total
            recentChroma[index] += (value - recentChroma[index]) * short
            contextChroma[index] += (value - contextChroma[index]) * long
            vector += Self.fifths[index] * value
            dot += recentChroma[index] * contextChroma[index]
            recentNorm += recentChroma[index] * recentChroma[index]
            contextNorm += contextChroma[index] * contextChroma[index]
        }
        features.tonalVector = vector
        let similarity = recentNorm > 0 && contextNorm > 0 ? dot / (recentNorm * contextNorm).squareRoot() : 1
        // Chroma vectors are non-negative, so similarity is 0…1; a chord
        // change typically drops it to 0.7–0.9.
        features.harmonicChange = min(max((1 - similarity) * 5, 0), 1)

        // Voice: share of the spectrum in the voice range, times how tonal
        // (not noise-like) it is there: 1 − spectral flatness.
        guard voiceBins.upperBound <= power.count, voiceBins.count > 1 else { return }
        var voicePower: Float = 0
        power.withUnsafeBufferPointer { spectrum in
            let range = UnsafeBufferPointer(rebasing: spectrum[voiceBins])
            voicePower = vDSP.sum(range)
            voiceScratch.withUnsafeMutableBufferPointer { scratch in
                guard let out = scratch.baseAddress, let input = range.baseAddress else { return }
                var floor: Float = 1e-12
                vDSP_vsadd(input, 1, &floor, out, 1, vDSP_Length(range.count))
                var count = Int32(range.count)
                vvlogf(out, out, &count)
            }
        }
        let mean = voicePower / Float(voiceBins.count)
        guard mean > 0 else { return }
        let geometric = exp(vDSP.mean(voiceScratch))
        let flatness = min(max(geometric / mean, 0), 1)
        let allPower = power.withUnsafeBufferPointer { vDSP.sum(UnsafeBufferPointer(rebasing: $0[centroidBins.clamped(to: 0..<$0.count)])) }
        let share = allPower > 0 ? voicePower / allPower : 0
        let level = AudioFeatures.normalize(db: AudioFeatures.decibels(power: voicePower))
        // Noise has a flatness of ~0.56 (exp(−γ) for a Rayleigh spectrum),
        // so tonality counts only below ~0.55.
        let tonal = min(max((0.55 - flatness) / 0.45, 0), 1)
        features.voice = min(max(share * 2.5, 0), 1) * tonal * level
    }

    private func dynamicRange() -> Float {
        let count = loudnessHistory.count
        guard count >= 4 else { return 0 }
        loudnessHistory.copy(into: &sortScratch)
        sortScratch[0..<count].sort()
        let low = sortScratch[Int(Float(count - 1) * 0.10)]
        let high = sortScratch[Int(Float(count - 1) * 0.95)]
        return max(high - low, 0)
    }

    /// Median of the flux history and the mean absolute deviation from it.
    /// Sorts at most ~47 values in a preallocated buffer.
    private func fluxBaseline() -> (Float, Float) {
        let count = fluxHistory.count
        fluxHistory.copy(into: &sortScratch)
        sortScratch[0..<count].sort()
        let median = sortScratch[count / 2]
        var deviation: Float = 0
        for index in 0..<count { deviation += abs(sortScratch[index] - median) }
        return (median, deviation / Float(count))
    }

    private static func meanAndDeviation(_ window: RollingWindow) -> (Float, Float) {
        guard window.count > 0 else { return (0, 0) }
        let mean = window.sum / Float(window.count)
        let variance = max(window.sumOfSquares / Float(window.count) - mean * mean, 0)
        return (mean, variance.squareRoot())
    }

    private static func coefficientOfVariation(_ window: RollingWindow) -> Float {
        let (mean, deviation) = meanAndDeviation(window)
        return mean > 1e-4 ? deviation / mean : 0
    }
}

/// Fixed-capacity FIFO of floats with running sums (no allocation).
struct RollingWindow {
    let capacity: Int
    private var storage: [Float]
    private var start = 0
    private(set) var count = 0
    private(set) var sum: Float = 0
    private(set) var sumOfSquares: Float = 0
    private var appendsSinceResum = 0

    init(capacity: Int) {
        precondition(capacity > 0, "RollingWindow: capacity must be positive")
        self.capacity = capacity
        storage = [Float](repeating: 0, count: capacity)
    }

    mutating func append(_ value: Float) {
        if count == capacity {
            let oldest = storage[start]
            sum -= oldest
            sumOfSquares -= oldest * oldest
            storage[start] = value
            start = (start + 1) % capacity
        } else {
            storage[(start + count) % capacity] = value
            count += 1
        }
        sum += value
        sumOfSquares += value * value
        // Running sums drift in Float; recompute them now and then.
        appendsSinceResum += 1
        if appendsSinceResum >= 4 * capacity { resum() }
    }

    mutating func removeAll() {
        start = 0; count = 0; sum = 0; sumOfSquares = 0; appendsSinceResum = 0
    }

    /// Copies the values, oldest first, into the front of `destination`
    /// (which must hold at least `count` values).
    func copy(into destination: inout [Float]) {
        for index in 0..<count { destination[index] = storage[(start + index) % capacity] }
    }

    private mutating func resum() {
        sum = 0; sumOfSquares = 0
        for index in 0..<count {
            let value = storage[(start + index) % capacity]
            sum += value
            sumOfSquares += value * value
        }
        appendsSinceResum = 0
    }
}

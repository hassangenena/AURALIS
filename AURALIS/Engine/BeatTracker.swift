import Foundation

// Kick, tempo and bar tracking. Written for the expressive layer of 4.3
// (removed); restored in 5.1c so kick hits can be shown at the predicted
// beat, ahead of the capture-to-screen delay. It finds the kicks in the low
// bands, the tempo from their periodicity, keeps a beat grid locked to them,
// and learns which beat of the bar is the downbeat.

/// A kick that landed on the tracked beat grid.
struct BeatHit: Equatable, Sendable {
    var time: Double
    /// Position in the bar, 0 = downbeat.
    var beatInBar: Int
    /// How far the kick stood out from the recent kicks, 0…1.
    var kickStrength: Float
    var isDownbeat: Bool { beatInBar == 0 }
}

struct BeatTracker: Sendable {
    struct Settings: Codable, Equatable, Sendable {
        var minimumBPM = 70.0
        var maximumBPM = 180.0
        /// Tempo prior: autocorrelation scores are weighted by a log-normal
        /// bump around this tempo (one octave wide), so the beat, not the
        /// half or double, wins when both are periodic.
        var preferredBPM = 120.0
        var beatsPerBar = 4
        /// Seconds of kick history used for the tempo.
        var history = 8.0
        /// A kick: low-band rise above mean + `kickDeviations` × deviation.
        var kickDeviations: Float = 1.5
        var minimumKickRiseDB: Float = 3
        var minimumKickInterval = 0.18
        /// A kick within this fraction of a period of the predicted beat
        /// is that beat.
        var beatWindow = 0.2
        /// How much of the timing error one matched kick corrects.
        var phaseCorrection = 0.35
        /// Grid confidence needed to report beats.
        var lockConfidence: Float = 0.5
    }

    var settings: Settings
    /// Beat period in seconds, once known.
    private(set) var period: Double?
    /// 0…1: how consistently kicks land on the grid.
    private(set) var confidence: Float = 0
    var isLocked: Bool { period != nil && confidence >= settings.lockConfidence }
    var bpm: Double? { period.map { 60 / $0 } }

    private var lastTime: Double?
    private var previousLowDB: [Float] = []
    private var riseMean = ExponentialSmoother(timeConstant: 3, initial: 0)
    private var riseSquare = ExponentialSmoother(timeConstant: 3, initial: 0)
    private var kickMean = ExponentialSmoother(timeConstant: 6, initial: 0)
    private var lastKick = -Double.infinity
    /// Onset-detection function (low-band rise) for the tempo.
    private var odf: [Float] = []
    private var frameInterval = ExponentialSmoother(timeConstant: 2, initial: 1024.0 / 48_000)
    private var nextTempoUpdate = 0.0

    private var nextBeat: Double?
    private var beatCount = 0
    /// Leaky accent per position in the bar; the strongest is the downbeat.
    private var accents: [Float]
    private(set) var downbeatSlot = 0

    init(settings: Settings = Settings()) {
        self.settings = settings
        accents = Array(repeating: 0, count: max(settings.beatsPerBar, 1))
    }

    /// Feeds one raw analyzer frame; returns a hit when a kick lands on the
    /// beat grid (only while locked).
    mutating func process(_ frame: AudioFeatures) -> BeatHit? {
        let dt = lastTime.map { max(frame.time - $0, 0) } ?? 0
        lastTime = frame.time
        if dt > 0, dt < 0.1 { frameInterval.update(Float(dt), dt: dt) }

        // Low-band level (sub-bass + bass, power sum) and its rise over the
        // last two frames: a kick's attack.
        let low = 10 * log10(pow(10, frame.bandLevels.subBass / 10) + pow(10, frame.bandLevels.bass / 10))
        let rise = max(low - (previousLowDB.min() ?? low), 0)
        previousLowDB.append(low)
        if previousLowDB.count > 2 { previousLowDB.removeFirst() }
        let mean = riseMean.value
        let deviation = max(sqrt(max(riseSquare.value - mean * mean, 0)), 0.5)
        riseMean.update(rise, dt: dt)
        riseSquare.update(rise * rise, dt: dt)

        odf.append(frame.isSilent ? 0 : rise)
        let capacity = Int(settings.history / Double(frameInterval.value))
        if odf.count > capacity { odf.removeFirst(odf.count - capacity) }
        if frame.time >= nextTempoUpdate {
            nextTempoUpdate = frame.time + 0.5
            updateTempo()
        }

        // Missed beats: the grid keeps running without kicks, losing confidence.
        if let period, var beat = nextBeat {
            var missed = 0
            while frame.time > beat + settings.beatWindow * period {
                beat += period
                beatCount += 1
                missed += 1
                confidence *= 0.8
            }
            nextBeat = beat
            // Lost (several beats without a kick): reseed on the next kick.
            if missed > 0, confidence < 0.15 { nextBeat = nil }
        }

        let isKick = !frame.isSilent
            && rise >= settings.minimumKickRiseDB
            && rise > mean + settings.kickDeviations * deviation
            && frame.time - lastKick >= settings.minimumKickInterval
        guard isKick else { return nil }
        lastKick = frame.time
        let strengthRaw = rise / max(kickMean.value, 1)
        kickMean.update(rise, dt: 1)   // per kick, not per second
        let kickStrength = min(max((strengthRaw - 0.6) / 0.8, 0), 1)
        guard let period else { return nil }

        guard let beat = nextBeat else {
            // Seed the grid on this kick.
            nextBeat = frame.time + period
            beatCount += 1
            return nil
        }
        let error = frame.time - beat
        guard abs(error) <= settings.beatWindow * period else { return nil }   // off-grid kick
        let beatTime = beat + settings.phaseCorrection * error
        nextBeat = beatTime + period
        let slot = beatCount % accents.count
        beatCount += 1
        confidence += (1 - confidence) * 0.25

        // Accent: kick size plus how much the whole spectrum changes here
        // (crashes, bass notes and chord changes mark bar starts).
        let accent = kickStrength + frame.onsetStrength + 0.02 * max(frame.loudnessDB + 40, 0)
        accents[slot] += (accent - accents[slot]) * 0.2
        if let best = accents.indices.max(by: { accents[$0] < accents[$1] }),
           best != downbeatSlot, accents[best] > accents[downbeatSlot] * 1.1 + 0.02 {
            downbeatSlot = best
        }
        guard isLocked else { return nil }
        let beatInBar = (slot - downbeatSlot + accents.count) % accents.count
        return BeatHit(time: frame.time, beatInBar: beatInBar, kickStrength: kickStrength)
    }

    /// Stream time of the next expected beat, while locked (5.1c). Can lie
    /// a little in the past until that beat is matched or counted missed.
    var nextBeatTime: Double? { isLocked ? nextBeat : nil }

    /// The locked grid for pattern prediction (5.1d): the next beat's time,
    /// its running index and the period.
    var grid: BeatGrid? {
        guard isLocked, let period, let nextBeat else { return nil }
        return BeatGrid(time: nextBeat, index: beatCount, period: period)
    }

    /// Stream time of the next expected downbeat, while locked. Can lie a
    /// little in the past (up to the beat window) until that beat is
    /// matched or counted missed.
    var nextDownbeat: Double? {
        guard isLocked, let period, let nextBeat else { return nil }
        let count = accents.count
        let ahead = (downbeatSlot - beatCount % count + count) % count
        return nextBeat + Double(ahead) * period
    }

    /// Tempo from the autocorrelation of the onset function over the history.
    private mutating func updateTempo() {
        let interval = Double(frameInterval.value)
        guard odf.count >= Int(4 / interval) else { return }
        let mean = odf.reduce(0, +) / Float(odf.count)
        let signal = odf.map { max($0 - mean, 0) }
        let energy = signal.reduce(0) { $0 + $1 * $1 }
        guard energy > 1e-3 else { return }
        let shortest = max(Int((60 / settings.maximumBPM / interval).rounded(.down)), 1)
        let longest = min(Int((60 / settings.minimumBPM / interval).rounded(.up)), signal.count / 2)
        guard longest > shortest + 2 else { return }
        var scores = [Float](repeating: 0, count: longest + 2)
        for lag in shortest...(longest + 1) where lag < signal.count {
            var sum: Float = 0
            for i in lag..<signal.count { sum += signal[i] * signal[i - lag] }
            scores[lag] = sum / Float(signal.count - lag)
        }
        var bestLag = 0
        var bestScore: Float = 0
        for lag in shortest...longest {
            let bpm = 60 / (Double(lag) * interval)
            let octaves = log2(bpm / settings.preferredBPM)
            let weight = Float(exp(-0.5 * octaves * octaves))
            let score = scores[lag] * weight
            if score > bestScore { bestScore = score; bestLag = lag }
        }
        guard bestLag > 0, scores[bestLag] > 0.15 * energy / Float(signal.count) else { return }
        // Parabolic refinement between neighbouring lags.
        let a = scores[bestLag - 1], b = scores[bestLag], c = scores[bestLag + 1]
        let denominator = a - 2 * b + c
        let offset = abs(denominator) > 1e-9 ? Double(0.5 * (a - c) / denominator) : 0
        let estimate = (Double(bestLag) + min(max(offset, -0.5), 0.5)) * interval
        if let current = period, abs(estimate / current - 1) < 0.04 {
            period = current + (estimate - current) * 0.3
        } else {
            period = estimate
            confidence *= 0.5
        }
    }
}

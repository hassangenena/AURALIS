import Foundation

/// Energy in six frequency bands (milestone 3.1, TD-018).
///
/// Band edges (Hz): sub-bass 20–60, bass 60–250, low-mid 250–500,
/// mid 500–2 000, high-mid 2 000–4 000, high 4 000–16 000.
struct FrequencyBands: Equatable, Sendable {
    var subBass: Float = 0
    var bass: Float = 0
    var lowMid: Float = 0
    var mid: Float = 0
    var highMid: Float = 0
    var high: Float = 0

    static let count = 6
    /// Lower and upper edges of each band, in Hz.
    static let edges: [(low: Double, high: Double)] = [
        (20, 60), (60, 250), (250, 500), (500, 2_000), (2_000, 4_000), (4_000, 16_000),
    ]
    static let names = ["sub-bass", "bass", "low-mid", "mid", "high-mid", "high"]

    init() {}

    init(_ values: [Float]) {
        precondition(values.count == Self.count, "FrequencyBands needs \(Self.count) values")
        (subBass, bass, lowMid, mid, highMid, high) = (values[0], values[1], values[2], values[3], values[4], values[5])
    }

    var values: [Float] { [subBass, bass, lowMid, mid, highMid, high] }

    /// Applies `transform` to every band.
    func map(_ transform: (Float) -> Float) -> FrequencyBands { FrequencyBands(values.map(transform)) }
}

/// One analysis frame of audio features (milestone 3.1, TD-018).
///
/// Produced by `AudioAnalyzer` every hop (~21 ms at 48 kHz). Levels are in
/// dBFS where a full-scale sine reads −3 dB; "normalized" values are mapped
/// to 0…1 for consumers (the BehaviorEngine, Phase 4) that need a fixed range.
struct AudioFeatures: Equatable, Sendable {
    /// Analysis time of this frame (seconds of audio processed so far).
    var time: Double = 0

    /// Band levels in dBFS (≥ `AudioFeatures.floorDB`).
    var bandLevels = FrequencyBands().map { _ in AudioFeatures.floorDB }
    /// Band levels mapped to 0…1 (`floorDB` → 0, `ceilingDB` → 1).
    var bands = FrequencyBands()

    /// Root-mean-square amplitude of the frame (linear, full-scale sine ≈ 0.707).
    var rms: Float = 0
    /// RMS in dBFS (≥ floorDB).
    var loudnessDB: Float = AudioFeatures.floorDB
    /// Largest absolute sample in the hop (linear, 0…1 for normal audio).
    var peak: Float = 0

    /// Power-weighted mean frequency of the spectrum, in Hz (0 when silent).
    var spectralCentroid: Float = 0
    /// Centroid on a log scale: 50 Hz → 0, 12 kHz → 1.
    var brightness: Float = 0
    /// How much the spectrum gained since the previous frame, relative to its
    /// size: 0 for a steady sound, toward 1 for an abrupt new sound.
    var spectralFlux: Float = 0
    /// Flux above its own recent average, 0…1: the likelihood of an onset.
    var onsetStrength: Float = 0
    /// Coefficient of variation (std / mean) of the RMS over the last ~2 s.
    var energyVariation: Float = 0
    /// Spread of short-term loudness over the last ~3 s (95th − 10th
    /// percentile), in dB.
    var dynamicRange: Float = 0

    /// Below the silence gate: band and spectral features are zero.
    var isSilent = true
    /// Short controlled pulse after a detected transient (0…1). Zero in raw
    /// frames; set by `AudioSmoothing`.
    var transient: Float = 0
    /// Short pulse on a low-frequency hit (kick drum), 0…1, and on a
    /// mid-frequency hit (snare, clap): set by `AudioSmoothing` (5.1b).
    /// Zero in raw frames.
    var kick: Float = 0
    var snare: Float = 0
    /// Short pulse on a high-frequency hit (hi-hat, shaker, ride), 0…1
    /// (5.1c, set by `AudioSmoothing`).
    var hat: Float = 0
    /// Beat tracking (diagnostics, set by `AudioSmoothing`): tempo (0 =
    /// unknown), grid confidence, whether kicks are being predicted, and
    /// running counts of kicks shown by prediction and by detection.
    var beatBPM: Float = 0
    var beatConfidence: Float = 0
    var beatLocked = false
    var predictedKicks = 0
    var detectedKicks = 0
    var predictedSnares = 0
    var detectedSnares = 0

    /// Musical content (5.1c). These are spectral estimates, not source
    /// separation: "voice" is tonal energy in the voice range, so a lead
    /// synth or guitar counts too.
    /// Tonal energy in 250–3 500 Hz, 0…1.
    var voice: Float = 0
    /// Pitch content folded onto the circle of fifths: the direction is the
    /// harmonic centre (related keys and chords point close together), the
    /// length (0…1) how clearly one centre dominates.
    var tonalVector = SIMD2<Float>(0, 0)
    /// How much the pitch content just moved away from the last ~1.5 s
    /// (chord and note changes), 0…1.
    var harmonicChange: Float = 0

    /// Lowest level reported (dBFS); anything quieter reads as this.
    static let floorDB: Float = -90
    /// Level range mapped to 0…1 for the normalized values.
    static let normalizedFloorDB: Float = -72
    static let ceilingDB: Float = -12
    /// Frames quieter than this (dBFS) are silent.
    static let silenceGateDB: Float = -60

    static let silent = AudioFeatures()

    /// Maps a level in dBFS to 0…1.
    static func normalize(db: Float) -> Float {
        min(max((db - normalizedFloorDB) / (ceilingDB - normalizedFloorDB), 0), 1)
    }

    /// Converts a power (mean square) to dBFS, clamped at `floorDB`.
    static func decibels(power: Float) -> Float {
        guard power > 0 else { return floorDB }
        return max(10 * log10(power), floorDB)
    }
}

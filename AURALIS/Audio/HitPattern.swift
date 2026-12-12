import Foundation

/// The beat grid as the pattern predictor needs it: the next beat's stream
/// time, its running index, and the beat period (seconds).
struct BeatGrid: Equatable, Sendable {
    var time: Double
    var index: Int
    var period: Double
}

/// Learns where in the bar a drum (kick or snare) usually hits and predicts
/// those hits ahead of time (5.1d).
///
/// Live, the beat grid alone predicted only the kicks on the beat; on the
/// owner's music about half the kicks were syncopated, and snares were not
/// predicted at all, so those hits still arrived ~0.1 s late. Drum patterns
/// repeat every bar, so each of the 16 sixteenth-note slots of a four-beat
/// cycle keeps a leaky probability of holding a hit (and the hit's usual
/// strength). Slots that reliably hit are fired `lead` seconds early; hits
/// in other slots stay detected.
///
/// The cycle is four of the tracker's beats from an arbitrary start: the
/// pattern only has to repeat, not to know where the bar begins. Swung or
/// triplet hits fall between slots and stay detected.
struct HitPattern: Sendable {
    static let slotsPerBeat = 4
    static let slotCount = 16
    /// How much one bar's evidence moves a slot's probability.
    var learningRate: Float = 0.3
    /// Probability above which a slot is predicted.
    var threshold: Float = 0.55
    /// Typical delay from a hit's onset to its detection (seconds).
    var detectionDelay = 0.02
    private(set) var probability: [Float]
    private var strength: [Float]
    /// Detected hits in slot instances not yet closed: instance id → strength.
    private var hits: [Int: Float] = [:]
    private var nextToClose: Int?
    private var lastFired = Int.min
    /// Times of recently fired slot instances, so their detected hits can be
    /// recognised as already shown.
    private var firedTimes: [Double] = []

    /// `initial`: starting probability per slot (e.g. kicks on the beat).
    init(initial: [Float] = Array(repeating: 0, count: HitPattern.slotCount)) {
        precondition(initial.count == Self.slotCount, "HitPattern needs \(Self.slotCount) slots")
        probability = initial
        strength = Array(repeating: 0.85, count: Self.slotCount)
    }

    /// Kicks start predicted on every beat (what 5.1c did), so four-on-the-
    /// floor music is predicted from the moment the grid locks.
    static var kicks: HitPattern {
        HitPattern(initial: (0..<slotCount).map { $0 % slotsPerBeat == 0 ? 0.6 : 0 })
    }

    static func position(_ id: Int) -> Int { ((id % slotCount) + slotCount) % slotCount }

    /// The slot instance nearest `time`: its id and exact time.
    static func slot(at time: Double, grid: BeatGrid) -> (id: Int, time: Double) {
        let step = grid.period / Double(slotsPerBeat)
        let offset = ((time - grid.time) / step).rounded()
        return (grid.index * slotsPerBeat + Int(offset), grid.time + offset * step)
    }

    /// Half-width of a slot's capture window (seconds).
    static func window(_ grid: BeatGrid) -> Double { grid.period / Double(slotsPerBeat) * 0.45 }

    /// Whether a hit detected at `time` belongs to a slot already fired.
    func covers(_ time: Double, grid: BeatGrid?) -> Bool {
        guard let grid else { return false }
        let onset = time - detectionDelay
        let window = Self.window(grid)
        return firedTimes.contains { abs($0 - onset) <= window }
    }

    /// Records a detected hit (shown or not) for learning.
    mutating func record(hitAt time: Double, strength value: Float, grid: BeatGrid) {
        let onset = time - detectionDelay
        let slot = Self.slot(at: onset, grid: grid)
        guard abs(onset - slot.time) <= Self.window(grid) else { return }
        hits[slot.id] = max(hits[slot.id] ?? 0, value)
    }

    /// Closes slots that have passed (learning) and returns the strength of
    /// a hit to show now, if a reliable slot is `lead` seconds away.
    mutating func advance(now: Double, grid: BeatGrid, lead: Double) -> Float? {
        let step = grid.period / Double(Self.slotsPerBeat)
        // Learning: a slot closes once its capture window (plus the
        // detection delay) is over.
        let closing = Self.slot(at: now - detectionDelay - step * 0.5, grid: grid).id - 1
        if nextToClose == nil || closing - (nextToClose ?? closing) > 64 { nextToClose = closing }
        while var id = nextToClose, id <= closing {
            let position = Self.position(id)
            let hit = hits.removeValue(forKey: id)
            probability[position] += ((hit != nil ? 1 : 0) - probability[position]) * learningRate
            if let hit { strength[position] += (hit - strength[position]) * 0.3 }
            id += 1
            nextToClose = id
        }
        hits = hits.filter { $0.key > closing }
        firedTimes.removeAll { $0 < now - 1 }

        // Prediction: fire each reliable slot once, `lead` before it.
        let upcoming = Self.slot(at: now + lead, grid: grid)
        var fired: Float?
        var id = max(lastFired + 1, upcoming.id - 2)
        while id <= upcoming.id {
            let time = grid.time + Double(id - grid.index * Self.slotsPerBeat) * step
            if time - lead <= now, time - lead > now - 0.06,
               probability[Self.position(id)] >= threshold {
                fired = max(fired ?? 0, min(max(strength[Self.position(id)], 0.5), 1))
                firedTimes.append(time)
                lastFired = id
            }
            id += 1
        }
        return fired
    }
}

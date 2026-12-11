/// One analysis frame as both raw and smoothed features (milestone 3.3).
struct AudioFramePair: Equatable, Sendable {
    var raw: AudioFeatures
    var smoothed: AudioFeatures
}

/// Fixed-capacity ring of recent frames with running sequence numbers, so
/// a reader (the debug view) can fetch only frames it has not seen.
struct AudioFeatureHistory: Sendable {
    let capacity: Int
    private var storage: [AudioFramePair]
    private var next = 0
    /// Sequence number of the newest frame; 0 before any frame.
    private(set) var latestSequence = 0

    init(capacity: Int) {
        precondition(capacity > 0, "AudioFeatureHistory: capacity must be > 0")
        self.capacity = capacity
        storage = []
        storage.reserveCapacity(capacity)
    }

    var count: Int { storage.count }

    mutating func append(_ pair: AudioFramePair) {
        if storage.count < capacity {
            storage.append(pair)
        } else {
            storage[next] = pair
        }
        next = (next + 1) % capacity
        latestSequence += 1
    }

    mutating func removeAll() {
        storage.removeAll(keepingCapacity: true)
        next = 0
        latestSequence = 0
    }

    /// Frames newer than `sequence`, oldest first. If the reader fell
    /// further behind than the capacity, it gets what is still stored.
    func frames(after sequence: Int) -> [AudioFramePair] {
        let wanted = min(max(latestSequence - sequence, 0), storage.count)
        guard wanted > 0 else { return [] }
        var result: [AudioFramePair] = []
        result.reserveCapacity(wanted)
        let newest = (next - 1 + storage.count) % storage.count
        for offset in stride(from: wanted - 1, through: 0, by: -1) {
            result.append(storage[(newest - offset + storage.count) % storage.count])
        }
        return result
    }
}

import Foundation

/// Trace frames plus a version number. SwiftUI compares view inputs on every
/// redraw; comparing ~470 frames field by field was the main cost of the
/// window, so equality is by version only.
struct TraceFrames: Equatable {
    var version = 0
    var frames: [AudioFramePair] = []
    static func == (lhs: TraceFrames, rhs: TraceFrames) -> Bool { lhs.version == rhs.version }
}

/// Local copy of recent audio frames for the debug window (milestone 3.3).
///
/// Pulls only new frames from `AudioCaptureController` on each redraw, so
/// traces contain every analysis frame (~47 per second), not just whichever
/// one was latest when the window happened to redraw.
///
/// Deliberately not observable: it is updated on every 30 Hz tick, and
/// observed writes would make SwiftUI re-render the window each time (the
/// first version did so from inside `body`: a render loop that took a full
/// core).
@MainActor
final class AudioDebugModel {
    /// Seconds of history the traces show.
    nonisolated static let traceSeconds: Double = 10

    var isFrozen = false
    private(set) var snapshot = AudioCaptureController.Snapshot()
    private(set) var trace = TraceFrames()
    var frames: [AudioFramePair] { trace.frames }
    private var lastSequence = 0
    private let fetch: (Int) -> (frames: [AudioFramePair], latest: Int)
    private let readSnapshot: () -> AudioCaptureController.Snapshot

    init(fetch: @escaping (Int) -> (frames: [AudioFramePair], latest: Int),
         snapshot: @escaping () -> AudioCaptureController.Snapshot) {
        self.fetch = fetch
        self.readSnapshot = snapshot
    }

    convenience init(capture: AudioCaptureController) {
        self.init(fetch: { capture.frames(after: $0) }, snapshot: { capture.snapshot() })
    }

    /// Pulls new frames. While frozen, frames are still consumed (so
    /// unfreezing resumes at "now") but the displayed traces don't change.
    /// Returns whether anything displayed changed.
    @discardableResult
    func update() -> Bool {
        var (newFrames, latest) = fetch(lastSequence)
        if latest < lastSequence {
            // Capture restarted: sequence numbers began again, so start over.
            trace.frames.removeAll()
            trace.version += 1
            (newFrames, latest) = fetch(0)
        }
        lastSequence = latest
        let current = readSnapshot()
        guard !isFrozen else { return false }
        snapshot = current
        guard !newFrames.isEmpty else { return false }
        trace.frames.append(contentsOf: newFrames)
        trace.version += 1
        trim()
        return true
    }

    /// Drops frames older than the trace window.
    private func trim() {
        guard let newest = trace.frames.last?.raw.time else { return }
        let cutoff = newest - Self.traceSeconds
        if let firstKept = trace.frames.firstIndex(where: { $0.raw.time >= cutoff }), firstKept > 0 {
            trace.frames.removeFirst(firstKept)
        }
    }
}

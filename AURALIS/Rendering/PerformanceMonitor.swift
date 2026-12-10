import Foundation
import os

/// Rolling performance figures for the menu bar and the development log.
struct PerformanceSnapshot: Equatable, Sendable {
    var framesPerSecond: Double = 0
    /// Average CPU-side interval between frames, in milliseconds.
    var frameIntervalMilliseconds: Double = 0
    /// Average GPU execution time per frame, in milliseconds.
    var gpuMilliseconds: Double = 0
    /// Drawable size in pixels (after render scale).
    var renderWidth: Int = 0
    var renderHeight: Int = 0
}

/// Collects frame timings. GPU times arrive on Metal's completion-handler
/// thread, so state lives behind an unfair lock.
final class PerformanceMonitor: Sendable {
    private struct Accumulator {
        var frameTimestamps: [Double] = []
        var gpuDurations: [Double] = []
        var renderWidth = 0
        var renderHeight = 0
    }

    /// Number of recent frames averaged.
    private let window = 60
    private let accumulator = OSAllocatedUnfairLock(initialState: Accumulator())

    func recordFrame(at timestamp: Double, renderWidth: Int, renderHeight: Int) {
        let window = self.window
        accumulator.withLock { acc in
            acc.frameTimestamps.append(timestamp)
            if acc.frameTimestamps.count > window + 1 { acc.frameTimestamps.removeFirst() }
            acc.renderWidth = renderWidth
            acc.renderHeight = renderHeight
        }
    }

    /// Called from the command buffer's completion handler (any thread).
    func recordGPUDuration(seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        let window = self.window
        accumulator.withLock { acc in
            acc.gpuDurations.append(seconds)
            if acc.gpuDurations.count > window { acc.gpuDurations.removeFirst() }
        }
    }

    func snapshot() -> PerformanceSnapshot {
        accumulator.withLock { acc in
            var snapshot = PerformanceSnapshot(renderWidth: acc.renderWidth, renderHeight: acc.renderHeight)
            if let first = acc.frameTimestamps.first, let last = acc.frameTimestamps.last, acc.frameTimestamps.count > 1 {
                let interval = (last - first) / Double(acc.frameTimestamps.count - 1)
                if interval > 0 {
                    snapshot.framesPerSecond = 1 / interval
                    snapshot.frameIntervalMilliseconds = interval * 1000
                }
            }
            if !acc.gpuDurations.isEmpty {
                snapshot.gpuMilliseconds = acc.gpuDurations.reduce(0, +) / Double(acc.gpuDurations.count) * 1000
            }
            return snapshot
        }
    }

    func reset() {
        accumulator.withLock { $0 = Accumulator() }
    }
}

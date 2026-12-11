import AppKit
import SwiftUI
import Testing
@testable import AURALIS

private func pair(_ time: Double) -> AudioFramePair {
    var raw = AudioFeatures.silent
    raw.time = time
    return AudioFramePair(raw: raw, smoothed: raw)
}

struct AudioFeatureHistoryTests {
    @Test func readersGetOnlyNewFramesInOrder() {
        var history = AudioFeatureHistory(capacity: 8)
        for i in 1...3 { history.append(pair(Double(i))) }
        #expect(history.frames(after: 0).map(\.raw.time) == [1, 2, 3])
        #expect(history.frames(after: 2).map(\.raw.time) == [3])
        #expect(history.frames(after: 3).isEmpty)
        #expect(history.latestSequence == 3)
    }

    @Test func wrapsAndKeepsTheNewest() {
        var history = AudioFeatureHistory(capacity: 4)
        for i in 1...10 { history.append(pair(Double(i))) }
        #expect(history.count == 4)
        // A reader far behind gets what is still stored, oldest first.
        #expect(history.frames(after: 0).map(\.raw.time) == [7, 8, 9, 10])
        #expect(history.frames(after: 8).map(\.raw.time) == [9, 10])
    }

    @Test func removeAllRestartsSequences() {
        var history = AudioFeatureHistory(capacity: 4)
        for i in 1...5 { history.append(pair(Double(i))) }
        history.removeAll()
        #expect(history.latestSequence == 0 && history.count == 0)
        history.append(pair(1))
        #expect(history.frames(after: 0).map(\.raw.time) == [1])
    }
}

@MainActor
struct AudioDebugModelTests {
    /// A fake feed: `source` holds frames with sequence numbers 1…n.
    final class Feed {
        var history = AudioFeatureHistory(capacity: 1000)
        func fetch(_ after: Int) -> (frames: [AudioFramePair], latest: Int) {
            (history.frames(after: after), history.latestSequence)
        }
    }

    @Test func accumulatesAndTrimsToTheTraceWindow() throws {
        let feed = Feed()
        let model = AudioDebugModel(fetch: feed.fetch, snapshot: { .init() })
        for i in 0..<300 { feed.history.append(pair(Double(i) * 0.05)) }   // 15 s
        model.update()
        let times = model.frames.map(\.raw.time)
        let newest = try #require(times.last)
        #expect(abs(newest - 14.95) < 1e-9)
        #expect((times.first ?? 0) >= newest - AudioDebugModel.traceSeconds - 1e-9)
        #expect(times == times.sorted())
    }

    @Test func frozenTracesDoNotChangeAndResumeAtNow() {
        let feed = Feed()
        let model = AudioDebugModel(fetch: feed.fetch, snapshot: { .init() })
        for i in 0..<10 { feed.history.append(pair(Double(i) * 0.1)) }
        model.update()
        model.isFrozen = true
        for i in 10..<20 { feed.history.append(pair(Double(i) * 0.1)) }
        model.update()
        #expect(model.frames.last?.raw.time == 0.9)
        model.isFrozen = false
        feed.history.append(pair(2))
        model.update()
        // Frames that arrived while frozen were skipped; no jump back.
        #expect(model.frames.suffix(2).map(\.raw.time) == [0.9, 2])
    }

    @Test func captureRestartClearsTraces() {
        let feed = Feed()
        let model = AudioDebugModel(fetch: feed.fetch, snapshot: { .init() })
        for i in 0..<10 { feed.history.append(pair(Double(i))) }
        model.update()
        feed.history.removeAll()
        feed.history.append(pair(0.5))
        model.update()
        model.update()
        #expect(model.frames.map(\.raw.time) == [0.5])
    }
}

@MainActor
struct AudioDebugViewTests {
    /// Real analyzer output for 10 s of tones, clicks and noise.
    private func analysedFrames() throws -> [AudioFramePair] {
        let parts = [TestSignals.sine(frequency: 110, amplitude: 0.3, seconds: 3),
                     TestSignals.add(TestSignals.sine(frequency: 1_000, amplitude: 0.2, seconds: 3),
                                     TestSignals.clicks(interval: 0.25, seconds: 3)),
                     TestSignals.noise(amplitude: 0.2, seconds: 4)]
        let signal = parts.flatMap { $0 }
        let analyzer = try AudioAnalyzer(sampleRate: TestSignals.sampleRate)
        var smoothing = AudioSmoothing()
        var pairs: [AudioFramePair] = []
        signal.withUnsafeBufferPointer { buffer in
            analyzer.process(mono: buffer) { features in
                pairs.append(AudioFramePair(raw: features, smoothed: smoothing.update(features, dt: analyzer.frameInterval)))
            }
        }
        return pairs
    }

    @Test func rendersWithLiveLookingData() throws {
        let frames = try analysedFrames()
        let last = try #require(frames.last)
        var snapshot = AudioCaptureController.Snapshot()
        snapshot.state = .running
        snapshot.raw = last.raw
        snapshot.smoothed = last.smoothed
        snapshot.sampleRate = 48_000
        snapshot.channelCount = 2
        snapshot.framesAnalysed = frames.count
        snapshot.secondsSinceSignal = 0
        snapshot.onsetCount = 11
        var engine = BehaviorEngine()
        var behavior = BehaviorOutput.neutral
        for frame in frames { behavior = engine.update(features: frame.smoothed, dt: 1024.0 / 48_000) }
        let content = AudioDebugContent(snapshot: snapshot, trace: TraceFrames(version: 1, frames: frames), isAudioEnabled: true,
                                        isFrozen: .constant(false), behavior: behavior)
            .frame(width: 1000, height: 860)
            .background(Color(nsColor: .windowBackgroundColor))
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        #expect(image.size.width == 1000 && image.size.height == 860)
        // Optional PNG for visual inspection during development.
        if let directory = ProcessInfo.processInfo.environment["AURALIS_RENDER_DIR"],
           let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
           let png = bitmap.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("audio-debug.png"))
        }
    }

    @Test func liveShapeLayersMatchTheLayout() throws {
        // The live view (Core Animation shape layers) rendered to a bitmap:
        // meter bars must sit at the bottom of their meters (not flipped).
        let frames = try analysedFrames()
        var snapshot = AudioCaptureController.Snapshot()
        let last = try #require(frames.last)
        snapshot.raw = last.raw
        snapshot.smoothed = last.smoothed
        var history = AudioFeatureHistory(capacity: 1000)
        for pair in frames { history.append(pair) }
        let feed = history
        let model = AudioDebugModel(fetch: { (feed.frames(after: $0), feed.latestSequence) }, snapshot: { snapshot })
        #expect(model.update())

        let width: CGFloat = 688
        let view = AudioShapesNSView(frame: CGRect(x: 0, y: 0, width: width, height: AudioDebugLayout.height))
        view.model = model
        view.layout()
        let layer = try #require(view.layer)
        let pixelsWide = Int(width), pixelsHigh = Int(AudioDebugLayout.height)
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixelsWide, pixelsHigh: pixelsHigh,
                                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        // Bitmap contexts are bottom-up; flip so layer coordinates map top-down.
        context.cgContext.translateBy(x: 0, y: CGFloat(pixelsHigh))
        context.cgContext.scaleBy(x: 1, y: -1)
        layer.render(in: context.cgContext)

        // The high band is loud (noise at the end): just above the meter's
        // bottom edge must be bar colour, just below its top must not be.
        let meter = AudioDebugLayout.meterRect(5, width: width)
        func alpha(_ y: CGFloat) -> CGFloat { bitmap.colorAt(x: Int(meter.midX), y: Int(y))?.alphaComponent ?? 0 }
        let nearBottom = alpha(meter.maxY - 3), nearTop = alpha(meter.minY + 3)
        #expect(nearBottom > nearTop + 0.2, "bottom \(nearBottom), top \(nearTop)")
        if let directory = ProcessInfo.processInfo.environment["AURALIS_RENDER_DIR"],
           let png = bitmap.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("audio-debug-layers.png"))
        }
    }

    @Test func offStateRendersAPrompt() throws {
        let content = AudioDebugContent(snapshot: .init(), trace: TraceFrames(), isAudioEnabled: false, isFrozen: .constant(false))
            .frame(width: 720, height: 400)
        #expect(ImageRenderer(content: content).nsImage != nil)
    }
}

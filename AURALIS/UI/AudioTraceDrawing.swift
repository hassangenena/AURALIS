import AppKit
import SwiftUI

/// Layout shared by the 30 Hz shape layer and the 4 Hz label layer of the
/// audio debug window (milestone 3.3). Top-left origin.
enum AudioDebugLayout {
    static let sectionTitle: CGFloat = 18
    static let meterHeight: CGFloat = 76
    static let meterLabels: CGFloat = 34
    static let meterGap: CGFloat = 10
    static let sectionGap: CGFloat = 12
    static let traceHeight: CGFloat = 64
    static let traceGap: CGFloat = 6
    /// Strip at the top of each trace reserved for its label.
    static let labelStrip: CGFloat = 20
    static let traceCount = 5

    static let metersTop = sectionTitle
    static let tracesTitleTop = metersTop + meterHeight + meterLabels + sectionGap
    static let tracesTop = tracesTitleTop + sectionTitle
    static let height = tracesTop + CGFloat(traceCount) * traceHeight + CGFloat(traceCount - 1) * traceGap

    static func meterRect(_ band: Int, width: CGFloat) -> CGRect {
        let count = CGFloat(FrequencyBands.count)
        let meterWidth = (width - meterGap * (count - 1)) / count
        return CGRect(x: CGFloat(band) * (meterWidth + meterGap), y: metersTop, width: meterWidth, height: meterHeight)
    }

    /// Traces, top to bottom: loudness, brightness, flux/onsets, energy
    /// variation, dynamic range.
    static func traceRect(_ index: Int, width: CGFloat) -> CGRect {
        CGRect(x: 0, y: tracesTop + CGFloat(index) * (traceHeight + traceGap), width: width, height: traceHeight)
    }
}

/// The meters' and traces' shapes for one moment (milestone 3.3): built
/// once per tick and either handed to Core Animation shape layers (live) or
/// drawn with Core Graphics (offline render in tests).
struct AudioTraceGeometry {
    /// Meter and trace backgrounds (static for a given width).
    var backgrounds: CGPath
    var meterBars: CGPath
    var meterRawLevels: CGPath
    /// Raw and smoothed lines of the loudness, brightness, energy-variation
    /// and dynamic-range traces, all strokes of one style merged per style.
    var rawLines: CGPath
    var smoothedLines: CGPath
    var onsetBars: CGPath
    var transient: CGPath

    private struct Line {
        let trace: Int
        let range: ClosedRange<Float>
        let raw: (AudioFramePair) -> Float
        let smoothed: (AudioFramePair) -> Float
    }

    static func backgrounds(width: CGFloat) -> CGPath {
        let path = CGMutablePath()
        for band in 0..<FrequencyBands.count {
            path.addRoundedRect(in: AudioDebugLayout.meterRect(band, width: width), cornerWidth: 4, cornerHeight: 4)
        }
        for index in 0..<AudioDebugLayout.traceCount {
            path.addRoundedRect(in: AudioDebugLayout.traceRect(index, width: width), cornerWidth: 6, cornerHeight: 6)
        }
        return path
    }

    init(width: CGFloat, snapshot: AudioCaptureController.Snapshot, frames: [AudioFramePair]) {
        backgrounds = Self.backgrounds(width: width)

        let bars = CGMutablePath(), rawLevels = CGMutablePath()
        let smoothedBands = snapshot.smoothed.bands.values, rawBands = snapshot.raw.bands.values
        for band in 0..<FrequencyBands.count {
            let frame = AudioDebugLayout.meterRect(band, width: width)
            let level = CGFloat(min(max(smoothedBands[band], 0), 1))
            if level > 0 {
                let bar = CGRect(x: frame.minX, y: frame.maxY - frame.height * level, width: frame.width, height: frame.height * level)
                let radius = min(4, bar.height / 2)
                bars.addRoundedRect(in: bar, cornerWidth: radius, cornerHeight: radius)
            }
            let y = frame.maxY - frame.height * CGFloat(min(max(rawBands[band], 0), 1))
            rawLevels.move(to: CGPoint(x: frame.minX, y: y))
            rawLevels.addLine(to: CGPoint(x: frame.maxX, y: y))
        }
        meterBars = bars
        meterRawLevels = rawLevels

        // Lines are thinned to about one point per 2 px; x is shared.
        let newest = frames.last?.raw.time ?? 0
        func x(_ time: Double) -> CGFloat { width - CGFloat((newest - time) / AudioDebugModel.traceSeconds) * width }
        let step = max(1, Int((CGFloat(frames.count) / max(width / 2, 1)).rounded(.up)))
        let line = stride(from: 0, to: frames.count, by: step).map { frames[$0] }
        let xs = line.map { x($0.raw.time) }
        func y(_ value: CGFloat, _ rect: CGRect) -> CGFloat {
            rect.maxY - 4 - min(max(value, 0), 1) * (rect.height - 4 - AudioDebugLayout.labelStrip)
        }
        func add(_ path: CGMutablePath, _ rect: CGRect, _ value: (AudioFramePair) -> CGFloat) {
            guard !line.isEmpty else { return }
            path.move(to: CGPoint(x: xs[0], y: y(value(line[0]), rect)))
            for index in 1..<line.count { path.addLine(to: CGPoint(x: xs[index], y: y(value(line[index]), rect))) }
        }

        let raw = CGMutablePath(), smoothed = CGMutablePath()
        for spec in [
            Line(trace: 0, range: AudioFeatures.normalizedFloorDB...0, raw: { $0.raw.loudnessDB }, smoothed: { $0.smoothed.loudnessDB }),
            Line(trace: 1, range: 0...1, raw: { $0.raw.brightness }, smoothed: { $0.smoothed.brightness }),
            Line(trace: 3, range: 0...1, raw: { $0.raw.energyVariation }, smoothed: { $0.smoothed.energyVariation }),
            Line(trace: 4, range: 0...40, raw: { $0.raw.dynamicRange }, smoothed: { $0.smoothed.dynamicRange }),
        ] {
            let rect = AudioDebugLayout.traceRect(spec.trace, width: width)
            let lower = spec.range.lowerBound, span = spec.range.upperBound - spec.range.lowerBound
            add(raw, rect) { CGFloat((spec.raw($0) - lower) / span) }
            add(smoothed, rect) { CGFloat((spec.smoothed($0) - lower) / span) }
        }

        // Onsets: bars from every frame (none thinned away), raw flux in the
        // raw style, and the smoothed transient pulse.
        let onsetRect = AudioDebugLayout.traceRect(2, width: width)
        let onsets = CGMutablePath(), pulse = CGMutablePath()
        let barWidth = max(width / CGFloat(AudioDebugModel.traceSeconds * 47), 1)
        for frame in frames where frame.raw.onsetStrength > 0 {
            let top = y(CGFloat(frame.raw.onsetStrength), onsetRect)
            onsets.addRect(CGRect(x: x(frame.raw.time) - barWidth / 2, y: top, width: barWidth, height: y(0, onsetRect) - top))
        }
        add(raw, onsetRect) { CGFloat($0.raw.spectralFlux) }
        add(pulse, onsetRect) { CGFloat($0.smoothed.transient) }
        rawLines = raw
        smoothedLines = smoothed
        onsetBars = onsets
        transient = pulse
    }

    /// Colours and line widths shared by both renderers.
    enum Style {
        static var background: NSColor { .secondaryLabelColor.withAlphaComponent(0.12) }
        static var meterBar: NSColor { .controlAccentColor.withAlphaComponent(0.75) }
        static var meterRaw: NSColor { .labelColor.withAlphaComponent(0.8) }
        static var raw: NSColor { .secondaryLabelColor.withAlphaComponent(0.55) }
        static var smoothed: NSColor { .controlAccentColor }
        static var onset: NSColor { .systemOrange.withAlphaComponent(0.85) }
        static var transient: NSColor { .systemOrange }
        static let meterRawWidth: CGFloat = 1.5
        static let rawWidth: CGFloat = 1
        static let smoothedWidth: CGFloat = 1.8
        static let transientWidth: CGFloat = 1.5
    }

    /// Core Graphics rendering (offline). Expects a top-left origin and the
    /// drawing appearance set.
    func draw(in cg: CGContext) {
        func fill(_ path: CGPath, _ color: NSColor) {
            cg.addPath(path); cg.setFillColor(color.cgColor); cg.fillPath()
        }
        func stroke(_ path: CGPath, _ color: NSColor, _ width: CGFloat) {
            cg.addPath(path); cg.setStrokeColor(color.cgColor); cg.setLineWidth(width); cg.setLineJoin(.round); cg.strokePath()
        }
        fill(backgrounds, Style.background)
        fill(meterBars, Style.meterBar)
        stroke(meterRawLevels, Style.meterRaw, Style.meterRawWidth)
        fill(onsetBars, Style.onset)
        stroke(rawLines, Style.raw, Style.rawWidth)
        stroke(smoothedLines, Style.smoothed, Style.smoothedWidth)
        stroke(transient, Style.transient, Style.transientWidth)
    }
}

/// The live shape layer: Core Animation shape layers whose paths are
/// replaced by a 30 Hz timer, so neither SwiftUI nor Core Graphics redraws
/// anything per frame in the app (Core Animation rasterizes the paths).
/// The timer runs only while the view is in a window.
final class AudioShapesNSView: NSView {
    var model: AudioDebugModel?
    private var timer: Timer?
    private let backgrounds = CAShapeLayer()
    private let meterBars = CAShapeLayer()
    private let meterRaw = CAShapeLayer()
    private let onsetBars = CAShapeLayer()
    private let rawLines = CAShapeLayer()
    private let smoothedLines = CAShapeLayer()
    private let transient = CAShapeLayer()

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setUpLayers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUpLayers()
    }

    private func setUpLayers() {
        wantsLayer = true
        guard let root = layer else { return }
        for shape in [backgrounds, meterBars, meterRaw, onsetBars, rawLines, smoothedLines, transient] {
            shape.fillColor = nil
            shape.lineJoin = .round
            // Shapes use the view's flipped coordinates directly.
            shape.isGeometryFlipped = false
            root.addSublayer(shape)
        }
        applyColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        typealias S = AudioTraceGeometry.Style
        effectiveAppearance.performAsCurrentDrawingAppearance {
            backgrounds.fillColor = S.background.cgColor
            meterBars.fillColor = S.meterBar.cgColor
            meterRaw.strokeColor = S.meterRaw.cgColor
            meterRaw.lineWidth = S.meterRawWidth
            onsetBars.fillColor = S.onset.cgColor
            rawLines.strokeColor = S.raw.cgColor
            rawLines.lineWidth = S.rawWidth
            smoothedLines.strokeColor = S.smoothed.cgColor
            smoothedLines.lineWidth = S.smoothedWidth
            transient.strokeColor = S.transient.cgColor
            transient.lineWidth = S.transientWidth
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in [backgrounds, meterBars, meterRaw, onsetBars, rawLines, smoothedLines, transient] {
            shape.frame = bounds
        }
        backgrounds.path = AudioTraceGeometry.backgrounds(width: bounds.width)
        CATransaction.commit()
        refresh()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let model = self.model else { return }
                if model.update() { self.refresh() }
            }
        }
        timer.tolerance = 0.005
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func refresh() {
        guard let model, bounds.width > 0 else { return }
        let geometry = AudioTraceGeometry(width: bounds.width, snapshot: model.snapshot, frames: model.frames)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        meterBars.path = geometry.meterBars
        meterRaw.path = geometry.meterRawLevels
        onsetBars.path = geometry.onsetBars
        rawLines.path = geometry.rawLines
        smoothedLines.path = geometry.smoothedLines
        transient.path = geometry.transient
        CATransaction.commit()
    }
}

struct AudioShapesView: NSViewRepresentable {
    let model: AudioDebugModel

    func makeNSView(context: Context) -> AudioShapesNSView {
        let view = AudioShapesNSView()
        view.model = model
        return view
    }

    func updateNSView(_ view: AudioShapesNSView, context: Context) {
        view.model = model
    }
}

/// The same shapes through SwiftUI, for offline rendering (`ImageRenderer`
/// cannot capture an AppKit view).
struct AudioShapesSnapshot: View {
    let snapshot: AudioCaptureController.Snapshot
    let frames: [AudioFramePair]

    var body: some View {
        Canvas { context, size in
            context.withCGContext { cg in
                NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
                    AudioTraceGeometry(width: size.width, snapshot: snapshot, frames: frames).draw(in: cg)
                }
            }
        }
    }
}

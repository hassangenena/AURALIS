import SwiftUI

/// Live audio measurements (milestone 3.3): capture status, band meters,
/// 10-second traces of every feature and a raw/smoothed table.
///
/// Opened from the menu bar; nothing runs while the window is closed, and it
/// never touches the renderer. Cost matters even in a debug tool, so the
/// 30 Hz part (meters and traces) is Core Graphics in an AppKit view with
/// its own timer, and everything with text refreshes at 4 Hz through
/// SwiftUI. (Driving the whole window from a 30 Hz SwiftUI `TimelineView`
/// cost ~23% of a core in Release, mostly SwiftUI's own per-frame work.)
struct AudioDebugView: View {
    static let windowID = "audio-debug"
    let appState: AppState
    @State private var model: AudioDebugModel
    @State private var isFrozen = false

    init(appState: AppState) {
        self.appState = appState
        _model = State(initialValue: AudioDebugModel(capture: appState.audioCapture))
    }

    var body: some View {
        Group {
            if appState.isAudioEnabled {
                // One 4 Hz timeline for all text; the shapes view runs its own
                // 30 Hz timer and is unaffected by these updates.
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    VStack(alignment: .leading, spacing: 12) {
                        AudioDebugHeader(snapshot: model.snapshot, isFrozen: $isFrozen)
                        ZStack {
                            AudioShapesView(model: model)
                            AudioDebugLabels(snapshot: model.snapshot)
                        }
                        .frame(height: AudioDebugLayout.height)
                        HStack(alignment: .top, spacing: 28) {
                            AudioDebugValues(snapshot: model.snapshot)
                            BehaviorDebugView(output: appState.behaviorOutput)
                        }
                    }
                }
                .onChange(of: isFrozen, initial: true) { model.isFrozen = isFrozen }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                AudioDebugOffView { appState.setAudioEnabled(true) }
            }
        }
        .frame(minWidth: 1000, minHeight: 820)
    }
}

/// The window's content as a pure function of its data, so it can be
/// rendered offline (tests) with synthetic frames.
struct AudioDebugContent: View {
    let snapshot: AudioCaptureController.Snapshot
    let trace: TraceFrames
    let isAudioEnabled: Bool
    @Binding var isFrozen: Bool
    var behavior: BehaviorOutput?

    var body: some View {
        if isAudioEnabled {
            VStack(alignment: .leading, spacing: 12) {
                AudioDebugHeader(snapshot: snapshot, isFrozen: $isFrozen)
                ZStack {
                    AudioShapesSnapshot(snapshot: snapshot, frames: trace.frames)
                    AudioDebugLabels(snapshot: snapshot)
                }
                .frame(height: AudioDebugLayout.height)
                HStack(alignment: .top, spacing: 28) {
                    AudioDebugValues(snapshot: snapshot)
                    BehaviorDebugView(output: behavior)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            AudioDebugOffView {}
        }
    }
}

struct AudioDebugOffView: View {
    var enableAudio: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Audio analysis is off", systemImage: "waveform.slash")
        } description: {
            Text("Turn it on to see live measurements. macOS asks for System Audio Recording the first time.")
        } actions: {
            Button("Turn On Audio Analysis", action: enableAudio)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct AudioDebugHeader: View {
    let snapshot: AudioCaptureController.Snapshot
    @Binding var isFrozen: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Label(stateText, systemImage: stateSymbol)
                .foregroundStyle(stateColor)
                .font(.headline)
            if snapshot.sampleRate > 0 {
                Text(String(format: "%.0f Hz · %d ch", snapshot.sampleRate, snapshot.channelCount))
            }
            if snapshot.delivery.chunkFrames > 0 {
                Text(String(format: "latency %.0f ms (max %.0f) · %d gaps",
                            snapshot.delivery.latencyMs, snapshot.delivery.maxLatencyMs, snapshot.delivery.gapCount))
            }
            if let since = snapshot.secondsSinceSignal {
                Text(since < 0.5 ? "signal now" : String(format: "last signal %.0f s ago", since))
            } else {
                Text("no signal yet")
            }
            Spacer()
            Toggle("Freeze", isOn: $isFrozen).toggleStyle(.button)
        }
        .font(.callout.monospacedDigit())
        .foregroundStyle(.secondary)
    }

    private var stateText: String {
        switch snapshot.state {
        case .stopped: "Starting…"
        case .running: snapshot.smoothed.isSilent ? "Listening (silence)" : "Listening"
        case .likelyDenied: "Silent: permission may be denied"
        case .failed(let message): "Error: \(message)"
        }
    }

    private var stateSymbol: String {
        switch snapshot.state {
        case .running: "waveform"
        case .likelyDenied: "exclamationmark.triangle"
        case .failed: "xmark.octagon"
        case .stopped: "hourglass"
        }
    }

    private var stateColor: Color {
        switch snapshot.state {
        case .running: .primary
        case .likelyDenied: .orange
        case .failed: .red
        case .stopped: .secondary
        }
    }
}

struct AudioDebugValues: View {
    let snapshot: AudioCaptureController.Snapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Values").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            FeatureTable(raw: snapshot.raw, smoothed: snapshot.smoothed)
        }
    }
}

// MARK: - Labels

/// Titles, meter names and trace labels for `AudioDebugLayout`, drawn as
/// text over the shapes. Redrawn at 4 Hz: resolving text every frame was the
/// largest cost of the first version.
struct AudioDebugLabels: View {
    let snapshot: AudioCaptureController.Snapshot

    var body: some View {
        Canvas { context, size in
            func title(_ text: String, _ y: CGFloat) {
                context.draw(Text(text).font(.caption.weight(.semibold)).foregroundStyle(.secondary),
                             at: CGPoint(x: 0, y: y), anchor: .topLeading)
            }
            title("Bands  ·  bar = smoothed, line = raw", 0)
            title("Last \(Int(AudioDebugModel.traceSeconds)) s", AudioDebugLayout.tracesTitleTop)

            let levels = snapshot.raw.bandLevels.values
            for band in 0..<FrequencyBands.count {
                let frame = AudioDebugLayout.meterRect(band, width: size.width)
                context.draw(Text(FrequencyBands.names[band]).font(.caption2),
                             at: CGPoint(x: frame.midX, y: frame.maxY + 4), anchor: .top)
                let db = snapshot.raw.isSilent ? "–" : String(format: "%.0f dB", levels[band])
                context.draw(Text(db).font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                             at: CGPoint(x: frame.midX, y: frame.maxY + 19), anchor: .top)
            }

            let s = snapshot.smoothed
            let labels = [
                ("Loudness", String(format: "%.1f dBFS", s.loudnessDB)),
                ("Brightness", String(format: "centroid %.0f Hz", s.spectralCentroid)),
                ("Flux / onsets", "\(snapshot.onsetCount) onsets"),
                ("Energy variation", String(format: "%.2f", s.energyVariation)),
                ("Dynamic range", String(format: "%.1f dB", s.dynamicRange)),
            ]
            for (index, label) in labels.enumerated() {
                let rect = AudioDebugLayout.traceRect(index, width: size.width)
                let text = Text("\(Text(label.0).fontWeight(.medium))  \(Text(label.1).foregroundStyle(.secondary))")
                    .font(.caption.monospacedDigit())
                context.draw(text, at: CGPoint(x: rect.minX + 6, y: rect.minY + 3), anchor: .topLeading)
            }
        }
    }
}

/// Every feature, raw and smoothed.
struct FeatureTable: View {
    let raw: AudioFeatures
    let smoothed: AudioFeatures

    private var rows: [(String, String, String)] {
        func f(_ value: Float, _ format: String) -> String { String(format: format, value) }
        return [
            ("RMS / loudness", f(raw.loudnessDB, "%.1f dB"), f(smoothed.loudnessDB, "%.1f dB")),
            ("Peak", f(raw.peak, "%.3f"), f(smoothed.peak, "%.3f")),
            ("Spectral centroid", f(raw.spectralCentroid, "%.0f Hz"), f(smoothed.spectralCentroid, "%.0f Hz")),
            ("Brightness", f(raw.brightness, "%.2f"), f(smoothed.brightness, "%.2f")),
            ("Spectral flux", f(raw.spectralFlux, "%.3f"), f(smoothed.spectralFlux, "%.3f")),
            ("Onset strength", f(raw.onsetStrength, "%.2f"), f(smoothed.onsetStrength, "%.2f")),
            ("Transient pulse", "–", f(smoothed.transient, "%.2f")),
            ("Energy variation", f(raw.energyVariation, "%.2f"), f(smoothed.energyVariation, "%.2f")),
            ("Dynamic range", f(raw.dynamicRange, "%.1f dB"), f(smoothed.dynamicRange, "%.1f dB")),
        ]
    }

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 3) {
            GridRow {
                Text("Feature"); Text("Raw"); Text("Smoothed")
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(rows, id: \.0) { row in
                GridRow {
                    Text(row.0)
                    Text(row.1).monospacedDigit().gridColumnAlignment(.trailing)
                    Text(row.2).monospacedDigit().gridColumnAlignment(.trailing)
                }
                .font(.caption)
            }
        }
    }
}

// MARK: - Behaviour

/// What the BehaviorEngine does with the audio (4.4): presence, where each
/// signal sits in its recent range, and every target's offset against its
/// limits. Refreshed with the rest of the text at 4 Hz.
struct BehaviorDebugView: View {
    let output: BehaviorOutput?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Behaviour").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            if let output {
                HStack(alignment: .top, spacing: 24) {
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 3) {
                        GridRow {
                            Text("Signal"); Text("In recent range")
                        }
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        GridRow {
                            Text("presence")
                            LevelBar(value: output.presence, range: 0...1)
                        }
                        .font(.caption)
                        ForEach(Array(AudioSignal.allCases.enumerated()), id: \.offset) { index, signal in
                            GridRow {
                                Text(signal.rawValue)
                                LevelBar(value: output.signalLevels[index], range: 0...1)
                            }
                            .font(.caption)
                        }
                    }
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 3) {
                        GridRow {
                            Text("Target"); Text("Offset"); Text("")
                        }
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(VisualTarget.allCases, id: \.self) { target in
                            GridRow {
                                Text(target.rawValue)
                                Text(String(format: "%+.2f", output[target])).monospacedDigit()
                                    .gridColumnAlignment(.trailing)
                                LevelBar(value: output[target], range: target.range)
                            }
                            .font(.caption)
                        }
                    }
                }
            } else {
                Text("Environment not running").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// A small horizontal bar: filled from zero (or the range's start, if zero
/// is outside it) to `value`, over `range`.
struct LevelBar: View {
    let value: Float
    let range: ClosedRange<Float>

    var body: some View {
        GeometryReader { geometry in
            let origin = position(min(max(0, range.lowerBound), range.upperBound), width: geometry.size.width)
            let end = position(value, width: geometry.size.width)
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Rectangle().fill(Color.accentColor)
                    .frame(width: max(abs(end - origin), 1))
                    .offset(x: min(origin, end))
            }
            .clipShape(Capsule())
        }
        .frame(width: 90, height: 6)
    }

    private func position(_ v: Float, width: CGFloat) -> CGFloat {
        let span = max(range.upperBound - range.lowerBound, 1e-6)
        return CGFloat((min(max(v, range.lowerBound), range.upperBound) - range.lowerBound) / span) * width
    }
}


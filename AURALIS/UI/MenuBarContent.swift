import SwiftUI

/// Menu bar menu: status, environment and animation, quality and intensity
/// (5.1), audio, settings, quit. Display selection and performance mode
/// arrive in 5.2 and 5.3.
struct MenuBarContent: View {
    let appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text("AURALIS — \(appState.status.label)")

        if appState.status == .running {
            Text(performanceLine)
        }

        Divider()

        Button(appState.isEnvironmentEnabled ? "Disable Environment" : "Enable Environment") {
            appState.setEnvironmentEnabled(!appState.isEnvironmentEnabled)
        }
        .keyboardShortcut("e")

        Button(appState.isPaused ? "Resume Animation" : "Pause Animation") {
            appState.setPaused(!appState.isPaused)
        }
        .keyboardShortcut("p")
        .disabled(!appState.isEnvironmentEnabled)

        Divider()

        Picker("Quality", selection: Binding(get: { appState.settings.quality },
                                             set: { q in appState.updateSettings { $0.quality = q } })) {
            ForEach(QualityPreset.allCases) { Text($0.title).tag($0) }
        }
        Picker("Visual Intensity", selection: level(\.overallIntensity)) {
            ForEach(Self.levels, id: \.self) { Text(Self.levelTitle($0)).tag($0) }
        }
        Picker("Motion Intensity", selection: level(\.movementSpeed)) {
            ForEach(Self.levels, id: \.self) { Text(Self.levelTitle($0)).tag($0) }
        }
        Picker("Performance Mode", selection: Binding(get: { appState.settings.performanceMode },
                                                      set: { appState.setPerformanceMode($0) })) {
            ForEach(PerformanceMode.allCases) { Text($0.title).tag($0) }
        }
        if appState.isPowerSaving {
            Text("Saving power (\(appState.power.savingReason ?? "always on")): Low quality")
        }
        // Display selection (5.2): one checkable item per connected display.
        Menu("Displays") {
            ForEach(appState.displays) { display in
                Toggle(Self.displayTitle(display), isOn: Binding(get: { appState.isDisplayEnabled(display.id) },
                                                                set: { appState.setDisplay(display.id, enabled: $0) }))
            }
        }

        Divider()

        Toggle("Audio Analysis", isOn: Binding(get: { appState.isAudioEnabled },
                                               set: { appState.setAudioEnabled($0) }))
        Button("Audio Debug…") {
            openWindow(id: AudioDebugView.windowID)
            // A menu bar agent isn't frontmost; bring the window forward.
            NSApplication.shared.activate()
        }
        .keyboardShortcut("d")
        if appState.isAudioEnabled {
            Text(audioLine)
            if appState.audio.state == .likelyDenied {
                Button("Open Privacy Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }

        Divider()

        Button("Settings…") {
            openWindow(id: SettingsView.windowID)
            NSApplication.shared.activate()
        }
        .keyboardShortcut(",")

        Button("Quit AURALIS") {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    /// Steps offered in the menu; Settings has continuous sliders. A value
    /// set there that is not a step shows as "Custom".
    static let levels: [Double] = [0.5, 0.75, 1, 1.25, 1.5]

    static func levelTitle(_ value: Double) -> String {
        value == 1 ? "Normal (100%)" : String(format: "%.0f%%", value * 100)
    }

    private func level(_ path: WritableKeyPath<VisualSettings, Double>) -> Binding<Double> {
        Binding(get: {
            let value = appState.settings.visual[keyPath: path]
            return Self.levels.min { abs($0 - value) < abs($1 - value) } ?? 1
        }, set: { value in
            appState.updateSettings { $0.visual[keyPath: path] = value }
        })
    }

    private var audioLine: String {
        let a = appState.audio
        switch a.state {
        case .stopped: return "Audio: starting…"
        case .failed(let message): return "Audio error: \(message)"
        case .likelyDenied: return "Audio: silent — permission may be denied"
        case .running:
            if a.smoothed.isSilent { return "Audio: listening (silence)" }
            return String(format: "Audio: %.0f dB · bass %.0f%% · bright %.0f%%",
                          a.smoothed.loudnessDB, a.smoothed.bands.bass * 100, a.smoothed.brightness * 100)
        }
    }

    private var performanceLine: String {
        let p = appState.performance
        return String(format: "%.0f FPS · GPU %.1f ms · %d×%d px",
                      p.framesPerSecond, p.gpuMilliseconds, p.renderWidth, p.renderHeight)
    }

    static func displayTitle(_ display: DisplayInfo) -> String {
        display.isMain ? "\(display.name) (main)" : display.name
    }
}

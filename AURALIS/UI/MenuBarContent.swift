import SwiftUI

/// Phase 1 menu: enable/disable, pause/resume, live status and performance, quit.
/// Settings, quality presets, audio and display selection arrive in later phases.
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

        Button("Quit AURALIS") {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q")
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
}

import SwiftUI

/// Phase 1 menu: enable/disable, pause/resume, live status and performance, quit.
/// Settings, quality presets, audio and display selection arrive in later phases.
struct MenuBarContent: View {
    let appState: AppState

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

        Button("Quit AURALIS") {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    private var performanceLine: String {
        let p = appState.performance
        return String(format: "%.0f FPS · GPU %.1f ms · %d×%d px",
                      p.framesPerSecond, p.gpuMilliseconds, p.renderWidth, p.renderHeight)
    }
}

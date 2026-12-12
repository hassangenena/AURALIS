import SwiftUI

/// The settings window (spec §7, milestone 5.1): quality preset, visual
/// controls, visual systems and audio. Every change applies live and is
/// saved at once.
struct SettingsView: View {
    static let windowID = "settings"
    let appState: AppState

    var body: some View {
        Form {
            Section("Rendering quality") {
                Picker("Quality", selection: binding(\.quality)) {
                    ForEach(QualityPreset.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(appState.settings.quality.summary)
                    .font(.callout).foregroundStyle(.secondary)
                Picker("Performance mode", selection: Binding(get: { appState.settings.performanceMode },
                                                              set: { appState.setPerformanceMode($0) })) {
                    ForEach(PerformanceMode.allCases) { Text($0.title).tag($0) }
                }
                Text(appState.isPowerSaving
                     ? "Saving power (\(appState.power.savingReason ?? "always on")): rendering at Low quality."
                     : "Automatic saves power on battery, in Low Power Mode and when the Mac is hot.")
                    .font(.callout).foregroundStyle(.secondary)
                if appState.status == .running {
                    let p = appState.performance
                    Text(String(format: "Now: %.0f FPS · GPU %.1f ms per frame · %d × %d px",
                                p.framesPerSecond, p.gpuMilliseconds, p.renderWidth, p.renderHeight))
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
            }

            Section("Visuals") {
                slider("Overall intensity", \.overallIntensity)
                slider("Deformation", \.deformation)
                slider("Particle density", \.particleDensity)
                slider("Movement speed", \.movementSpeed)
                slider("Lighting", \.lighting)
                slider("Colour variation", \.colorVariation)
                slider("Camera movement", \.cameraMovement)
            }

            Section("Displays") {
                ForEach(appState.displays) { display in
                    Toggle(MenuBarContent.displayTitle(display),
                           isOn: Binding(get: { appState.isDisplayEnabled(display.id) },
                                         set: { appState.setDisplay(display.id, enabled: $0) }))
                }
                if appState.displays.count > 1 {
                    Text("Every display shows the same world, framed for its own screen. Each display adds its own rendering cost.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }

            Section("Visual systems") {
                Toggle("Particles", isOn: visual(\.particlesEnabled))
                Toggle("Glow", isOn: visual(\.glowEnabled))
                Toggle("Atmosphere (fog and light shafts)", isOn: visual(\.atmosphereEnabled))
            }

            Section("Audio") {
                Toggle("Respond to system audio", isOn: Binding(get: { appState.isAudioEnabled },
                                                                set: { appState.setAudioEnabled($0) }))
                slider("Audio sensitivity", \.audioSensitivity)
                    .disabled(!appState.isAudioEnabled)
                slider("Reactivity", \.reactivity)
                    .disabled(!appState.isAudioEnabled)
                    .help("How quickly the world follows the music, and how strongly kicks and snares hit.")
                Text("AURALIS analyses what your Mac plays to shape the environment. Nothing is recorded, stored or sent.")
                    .font(.callout).foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Spacer()
                    Button("Restore Defaults") { appState.resetSettings() }
                        .disabled(appState.settings == .standard)
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 460, idealWidth: 500, minHeight: 640)
    }

    private func binding<Value>(_ path: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding(get: { appState.settings[keyPath: path] },
                set: { value in appState.updateSettings { $0[keyPath: path] = value } })
    }

    private func visual<Value>(_ path: WritableKeyPath<VisualSettings, Value>) -> Binding<Value> {
        Binding(get: { appState.settings.visual[keyPath: path] },
                set: { value in appState.updateSettings { $0.visual[keyPath: path] = value } })
    }

    private func slider(_ title: String, _ path: WritableKeyPath<VisualSettings, Double>) -> some View {
        let range = VisualSettings.range(of: path)
        return LabeledContent {
            HStack {
                Slider(value: visual(path), in: range)
                Text(String(format: "%.0f%%", appState.settings.visual[keyPath: path] * 100))
                    .monospacedDigit().frame(width: 48, alignment: .trailing)
            }
            .frame(width: 260)
        } label: {
            Text(title)
        }
    }
}

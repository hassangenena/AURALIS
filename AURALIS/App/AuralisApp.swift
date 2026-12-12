import SwiftUI

/// AURALIS runs as a menu bar agent (LSUIElement): no Dock icon, no main window.
/// The environment itself is drawn by AppKit/Metal in the DesktopManager.
@main
struct AuralisApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra("AURALIS", systemImage: "circle.hexagongrid") {
            MenuBarContent(appState: appDelegate.appState)
        }
        .menuBarExtraStyle(.menu)

        Window("AURALIS Settings", id: SettingsView.windowID) {
            SettingsView(appState: appDelegate.appState)
        }
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(UserDefaults.standard.bool(forKey: "openSettings") ? .presented : .suppressed)

        Window("AURALIS Audio Debug", id: AudioDebugView.windowID) {
            AudioDebugView(appState: appDelegate.appState)
        }
        .defaultSize(width: 720, height: 800)
        .windowResizability(.contentMinSize)
        // A menu bar agent shouldn't open windows by itself at launch. For
        // development, `--args -openAudioDebug YES` opens this one.
        .defaultLaunchBehavior(UserDefaults.standard.bool(forKey: "openAudioDebug") ? .presented : .suppressed)
    }
}

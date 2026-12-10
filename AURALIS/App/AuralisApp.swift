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
    }
}

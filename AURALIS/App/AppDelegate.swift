import AppKit

/// AppKit lifecycle hooks the SwiftUI `App` protocol does not expose.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appState = AppState()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // When the app is only hosting unit tests, do not cover the desktop.
        guard !Self.isRunningUnitTests else { return }
        appState.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Hide the desktop window explicitly so the wallpaper is restored at once.
        appState.shutDown()
    }

    static var isRunningUnitTests: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil
            || environment["XCTestSessionIdentifier"] != nil
    }
}

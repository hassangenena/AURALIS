import AppKit
import OSLog

/// Owns the desktop-level window(s) and decides when rendering should run.
///
/// Rendering is active only when ALL of these hold:
///   - the environment is shown (user enabled it),
///   - the user has not paused it,
///   - the displays are awake,
///   - the desktop window is at least partly visible (not covered by a
///     full-screen app or by windows filling the whole screen).
///
/// Phase 1 scope: the primary display (the one with the menu bar) only.
/// Multi-display support is Phase 5 and is NOT claimed here.
@MainActor
final class DesktopManager {
    private let renderer: MetalRenderer
    private var window: DesktopWindow?
    private var metalView: AuralisMetalView?
    private var observers: [NSObjectProtocol] = []
    private var occlusionObserver: NSObjectProtocol?
    private let logger = Logger(subsystem: "local.auralis.AURALIS", category: "Desktop")

    private(set) var isShown = false
    private(set) var isUserPaused = false
    private var areScreensAsleep = false
    private var isWindowVisible = true

    /// Called whenever the effective rendering state flips.
    var onRenderingActiveChanged: ((Bool) -> Void)?
    private(set) var isRenderingActive = false

    init(renderer: MetalRenderer) {
        self.renderer = renderer
        installObservers()
    }

    // `deinit` cannot touch main-actor state in Swift 6; callers use `tearDown()`.
    func tearDown() {
        hide()
        let center = NotificationCenter.default
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for observer in observers {
            center.removeObserver(observer)
            workspaceCenter.removeObserver(observer)
        }
        observers.removeAll()
    }

    // MARK: Public controls

    func show() {
        guard !isShown else { return }
        guard let screen = NSScreen.screens.first else {
            logger.error("No screen available; cannot show desktop environment")
            return
        }
        let window = DesktopWindow(screen: screen)
        let view = renderer.makeView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.autoresizingMask = [.width, .height]
        window.contentView = view
        // An LSUIElement agent is never the active app, and plain orderFront /
        // orderBack are ignored for inactive apps' windows. orderFrontRegardless
        // shows it anyway; "front" is only within the desktop level, so it
        // stays behind icons and every app window. It cannot take focus
        // (canBecomeKey == false).
        window.orderFrontRegardless()

        observeOcclusion(of: window)
        renderer.simulation.setComposition(DesktopLayoutReader.layout(for: screen))
        self.window = window
        self.metalView = view
        isShown = true
        isWindowVisible = true
        logger.info("Desktop window shown on \(screen.localizedName, privacy: .public) \(Int(screen.frame.width))×\(Int(screen.frame.height)) pt")
        updateRenderingActivity()
    }

    func hide() {
        guard isShown else { return }
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        metalView?.isPaused = true
        metalView?.delegate = nil
        window?.orderOut(nil)
        window?.close()
        window = nil
        metalView = nil
        isShown = false
        logger.info("Desktop window hidden; system wallpaper restored")
        updateRenderingActivity()
    }

    func setUserPaused(_ paused: Bool) {
        isUserPaused = paused
        updateRenderingActivity()
    }

    // MARK: Rendering activity

    private func updateRenderingActivity() {
        let active = isShown && !isUserPaused && !areScreensAsleep && isWindowVisible
        if active && !isRenderingActive {
            // Do not count paused/asleep time as world time.
            renderer.simulation.resetClock()
            renderer.performance.reset()
        }
        metalView?.isPaused = !active
        if active != isRenderingActive {
            isRenderingActive = active
            logger.info("Rendering \(active ? "active" : "idle", privacy: .public) (shown=\(self.isShown), paused=\(self.isUserPaused), asleep=\(self.areScreensAsleep), visible=\(self.isWindowVisible))")
            onRenderingActiveChanged?(active)
        }
    }

    // MARK: System events

    private func installObservers() {
        let center = NotificationCenter.default
        let workspaceCenter = NSWorkspace.shared.notificationCenter

        // Display added/removed/resolution changed: re-fit the window.
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenParametersChanged() }
        })
        observers.append(workspaceCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification,
                                                     object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.areScreensAsleep = true
                self?.updateRenderingActivity()
            }
        })
        observers.append(workspaceCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification,
                                                     object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.areScreensAsleep = false
                self?.updateRenderingActivity()
            }
        })
    }

    private func observeOcclusion(of window: NSWindow) {
        occlusionObserver = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                                object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // The observer is registered for this window only, so read it from self.
                guard let self, let window = self.window else { return }
                self.isWindowVisible = window.occlusionState.contains(.visible)
                self.updateRenderingActivity()
            }
        }
    }

    private func screenParametersChanged() {
        guard isShown, let window else { return }
        guard let screen = NSScreen.screens.first else {
            logger.warning("Screen parameters changed but no screen is available")
            return
        }
        if window.frame != screen.frame {
            logger.info("Screen changed; resizing desktop window to \(Int(screen.frame.width))×\(Int(screen.frame.height)) pt")
            window.setFrame(screen.frame, display: true)
        }
        // The Dock or menu bar may have moved or resized even when the frame
        // did not; the camera eases to the new framing.
        renderer.simulation.setComposition(DesktopLayoutReader.layout(for: screen))
    }
}

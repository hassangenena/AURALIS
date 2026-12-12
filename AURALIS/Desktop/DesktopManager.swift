import AppKit
import OSLog

/// Owns the desktop-level windows, one per enabled display (5.2), and
/// decides when each renders.
///
/// Rendering is active only when ALL of these hold:
///   - the environment is shown (user enabled it),
///   - the user has not paused it,
///   - the displays are awake,
///   - at least one desktop window is at least partly visible (not covered
///     by a full-screen app or by windows filling the whole screen).
/// Each display's view also pauses on its own while its window is covered,
/// so a full-screen app on one display does not cost GPU time there.
///
/// Every window shows the same world (one `WorldSimulation`, one
/// `MetalRenderer`); each composes for its own screen (menu bar, Dock,
/// aspect).
@MainActor
final class DesktopManager {
    private let renderer: MetalRenderer
    private var observers: [NSObjectProtocol] = []
    private let logger = Logger(subsystem: "local.auralis.AURALIS", category: "Desktop")

    /// One shown display.
    private final class Entry {
        let displayID: String
        let window: DesktopWindow
        let view: AuralisMetalView
        var isVisible = true
        var occlusionObserver: NSObjectProtocol?

        init(displayID: String, window: DesktopWindow, view: AuralisMetalView) {
            self.displayID = displayID
            self.window = window
            self.view = view
        }
    }

    private var entries: [String: Entry] = [:]
    /// Displays the user turned the environment off on.
    private(set) var disabledDisplays: Set<String>

    private(set) var isShown = false
    private(set) var isUserPaused = false
    private var areScreensAsleep = false
    private var isSystemAsleep = false

    /// Called whenever the effective rendering state flips.
    var onRenderingActiveChanged: ((Bool) -> Void)?
    private(set) var isRenderingActive = false

    /// Displays currently showing the environment.
    var shownDisplayIDs: Set<String> { Set(entries.keys) }

    init(renderer: MetalRenderer, disabledDisplays: Set<String> = []) {
        self.renderer = renderer
        self.disabledDisplays = disabledDisplays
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
        isShown = true
        reconcileWindows()
        if entries.isEmpty {
            logger.warning("Environment enabled, but no display is enabled for it")
        }
        updateRenderingActivity()
    }

    func hide() {
        guard isShown else { return }
        for entry in entries.values { close(entry) }
        entries.removeAll()
        isShown = false
        logger.info("Desktop windows hidden; system wallpaper restored")
        updateRenderingActivity()
    }

    func setUserPaused(_ paused: Bool) {
        isUserPaused = paused
        updateRenderingActivity()
    }

    /// Turns the environment off on these displays (and on on all others).
    func setDisabledDisplays(_ disabled: Set<String>) {
        guard disabled != disabledDisplays else { return }
        disabledDisplays = disabled
        if isShown { reconcileWindows() }
        updateRenderingActivity()
    }

    // MARK: Windows

    /// Makes the set of windows match the connected, enabled displays:
    /// opens missing ones, closes ones whose display is gone or disabled,
    /// and re-fits the rest (resolution, arrangement, Dock and menu bar).
    private func reconcileWindows() {
        let screens = NSScreen.screens
        var wanted: [String: NSScreen] = [:]
        if isShown {
            for screen in screens {
                let id = Displays.id(of: screen)
                if !disabledDisplays.contains(id) { wanted[id] = screen }
            }
        }
        for (id, entry) in entries where wanted[id] == nil {
            close(entry)
            entries[id] = nil
            logger.info("Desktop window closed for display \(id, privacy: .public)")
        }
        for (id, screen) in wanted {
            if let entry = entries[id] {
                if entry.window.frame != screen.frame {
                    logger.info("Display \(screen.localizedName, privacy: .public) changed; window → \(Int(screen.frame.width))×\(Int(screen.frame.height)) pt")
                    entry.window.setFrame(screen.frame, display: true)
                }
                // The Dock or menu bar may have moved even when the frame did not.
                renderer.setComposition(DesktopLayoutReader.layout(for: screen), for: entry.view)
            } else {
                entries[id] = open(on: screen, id: id)
            }
        }
    }

    private func open(on screen: NSScreen, id: String) -> Entry {
        let window = DesktopWindow(screen: screen)
        let view = renderer.makeView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.autoresizingMask = [.width, .height]
        window.contentView = view
        renderer.setComposition(DesktopLayoutReader.layout(for: screen), for: view)
        // An LSUIElement agent is never the active app, and plain orderFront /
        // orderBack are ignored for inactive apps' windows. orderFrontRegardless
        // shows it anyway; "front" is only within the desktop level, so it
        // stays behind icons and every app window. It cannot take focus
        // (canBecomeKey == false).
        window.orderFrontRegardless()
        let entry = Entry(displayID: id, window: window, view: view)
        entry.occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let entry = self.entries[id] else { return }
                entry.isVisible = entry.window.occlusionState.contains(.visible)
                self.updateRenderingActivity()
            }
        }
        logger.info("Desktop window shown on \(screen.localizedName, privacy: .public) \(Int(screen.frame.width))×\(Int(screen.frame.height)) pt (\(id, privacy: .public))")
        return entry
    }

    private func close(_ entry: Entry) {
        if let observer = entry.occlusionObserver { NotificationCenter.default.removeObserver(observer) }
        entry.occlusionObserver = nil
        entry.view.isPaused = true
        entry.view.delegate = nil
        renderer.removeView(entry.view)
        entry.window.orderOut(nil)
        entry.window.close()
    }

    // MARK: Rendering activity

    private func updateRenderingActivity() {
        let running = isShown && !isUserPaused && !areScreensAsleep && !isSystemAsleep
        let active = running && entries.values.contains { $0.isVisible }
        if active && !isRenderingActive {
            // Do not count paused/asleep time as world time.
            renderer.simulation.resetClock()
            renderer.performance.reset()
        }
        for entry in entries.values { entry.view.isPaused = !(running && entry.isVisible) }
        if active != isRenderingActive {
            isRenderingActive = active
            let visible = entries.values.filter(\.isVisible).count
            logger.info("Rendering \(active ? "active" : "idle", privacy: .public) (shown=\(self.isShown), paused=\(self.isUserPaused), asleep=\(self.areScreensAsleep || self.isSystemAsleep), visible windows=\(visible) of \(self.entries.count))")
            onRenderingActiveChanged?(active)
        }
    }

    // MARK: System events

    private func installObservers() {
        let center = NotificationCenter.default
        let workspaceCenter = NSWorkspace.shared.notificationCenter

        // Display added/removed/rearranged/resolution changed.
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
        // System sleep (5.3): stop drawing before sleep; after wake the
        // display arrangement may have changed (lid closed, display
        // unplugged while asleep), so the windows are reconciled.
        observers.append(workspaceCenter.addObserver(forName: NSWorkspace.willSleepNotification,
                                                     object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isSystemAsleep = true
                self?.updateRenderingActivity()
            }
        })
        observers.append(workspaceCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                     object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isSystemAsleep = false
                self.logger.info("System woke: \(NSScreen.screens.count) display(s)")
                if self.isShown { self.reconcileWindows() }
                self.refreshVisibility()
            }
        })
        // Spaces (5.3): the windows join every Space; re-read their
        // occlusion after a switch in case a full-screen Space covers them.
        observers.append(workspaceCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                     object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshVisibility()
                let visible = self.entries.values.filter(\.isVisible).count
                self.logger.info("Space changed: \(visible) of \(self.entries.count) window(s) visible")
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

    /// Re-reads every window's occlusion state.
    private func refreshVisibility() {
        for entry in entries.values { entry.isVisible = entry.window.occlusionState.contains(.visible) }
        updateRenderingActivity()
    }

    /// Notified for any display change; also lets the app refresh its list.
    var onDisplaysChanged: (() -> Void)?

    private func screenParametersChanged() {
        logger.info("Screen parameters changed: \(NSScreen.screens.count) display(s)")
        if isShown {
            reconcileWindows()
            updateRenderingActivity()
        }
        onDisplaysChanged?()
    }
}

import Foundation
import Observation
import OSLog

/// User-facing application state and the single entry point for controls.
///
/// The menu bar UI reads and mutates this; it forwards work to the
/// DesktopManager. No rendering code lives here, so SwiftUI never touches Metal.
@MainActor
@Observable
final class AppState {
    enum Status: Equatable {
        case notStarted
        case running
        case paused
        case idle          // enabled but not drawing (screens asleep / window covered)
        case disabled
        case failed(String)

        var label: String {
            switch self {
            case .notStarted: "Starting…"
            case .running: "Running"
            case .paused: "Paused"
            case .idle: "Idle (not visible)"
            case .disabled: "Disabled"
            case .failed(let message): "Error: \(message)"
            }
        }
    }

    private(set) var status: Status = .notStarted
    private(set) var isEnvironmentEnabled = false
    private(set) var isPaused = false
    private(set) var performance = PerformanceSnapshot()

    @ObservationIgnored private var desktopManager: DesktopManager?
    @ObservationIgnored private var performanceMonitor: PerformanceMonitor?
    @ObservationIgnored private var statsTimer: Timer?
    @ObservationIgnored private let logger = Logger(subsystem: "local.auralis.AURALIS", category: "App")
    @ObservationIgnored private let performanceLogger = Logger(subsystem: "local.auralis.AURALIS", category: "Performance")
    @ObservationIgnored private var statsTicks = 0

    /// Builds the GPU stack and shows the environment on the desktop.
    func start() {
        guard desktopManager == nil else { return }
        do {
            let context = try RenderContext()
            let monitor = PerformanceMonitor()
            let renderer = try MetalRenderer(context: context, simulation: WorldSimulation(), performance: monitor)
            let manager = DesktopManager(renderer: renderer)
            manager.onRenderingActiveChanged = { [weak self] _ in self?.refreshStatus() }
            desktopManager = manager
            performanceMonitor = monitor
            setEnvironmentEnabled(true)
            startStatsTimer()
        } catch {
            logger.error("Startup failed: \(String(describing: error), privacy: .public)")
            status = .failed(String(describing: error))
        }
    }

    func shutDown() {
        statsTimer?.invalidate()
        statsTimer = nil
        desktopManager?.tearDown()
        desktopManager = nil
    }

    func setEnvironmentEnabled(_ enabled: Bool) {
        guard let desktopManager else { return }
        isEnvironmentEnabled = enabled
        if enabled { desktopManager.show() } else { desktopManager.hide() }
        refreshStatus()
    }

    func setPaused(_ paused: Bool) {
        guard let desktopManager else { return }
        isPaused = paused
        desktopManager.setUserPaused(paused)
        refreshStatus()
    }

    // MARK: Private

    private func refreshStatus() {
        guard let desktopManager else { return }
        if case .failed = status { return }
        if !isEnvironmentEnabled {
            status = .disabled
        } else if isPaused {
            status = .paused
        } else {
            status = desktopManager.isRenderingActive ? .running : .idle
        }
    }

    /// Refreshes the performance readout once per second. Cheap, and the menu
    /// only re-renders when values actually change.
    private func startStatsTimer() {
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let monitor = self.performanceMonitor else { return }
                let snapshot = self.status == .running ? monitor.snapshot() : PerformanceSnapshot()
                if snapshot != self.performance { self.performance = snapshot }
                // Every 10 s, record performance to the unified log so it can be
                // measured without opening the menu:
                //   log show --predicate 'subsystem == "local.auralis.AURALIS" AND category == "Performance"'
                self.statsTicks += 1
                if self.statsTicks % 10 == 0, self.status == .running {
                    self.performanceLogger.info("\(String(format: "%.1f FPS, frame %.1f ms, GPU %.2f ms, %d×%d px", snapshot.framesPerSecond, snapshot.frameIntervalMilliseconds, snapshot.gpuMilliseconds, snapshot.renderWidth, snapshot.renderHeight), privacy: .public)")
                }
            }
        }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        statsTimer = timer
    }
}

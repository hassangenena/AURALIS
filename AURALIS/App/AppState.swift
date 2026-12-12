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
    /// Whether the user turned audio analysis on (persisted; off by default,
    /// so the permission prompt appears only when asked for).
    private(set) var isAudioEnabled = UserDefaults.standard.bool(forKey: AppState.audioEnabledKey)
    private(set) var audio = AudioCaptureController.Snapshot()
    /// User settings (5.1): quality preset and visual controls. Persisted.
    private(set) var settings = AppSettings.load(logger: Logger(subsystem: "local.auralis.AURALIS", category: "App"))
    /// Connected displays (5.2), the main one first; refreshed when the
    /// display arrangement changes.
    private(set) var displays: [DisplayInfo] = []

    @ObservationIgnored private var desktopManager: DesktopManager?
    @ObservationIgnored private var simulation: WorldSimulation?
    @ObservationIgnored private var renderer: MetalRenderer?
    @ObservationIgnored private var performanceMonitor: PerformanceMonitor?
    @ObservationIgnored private var statsTimer: Timer?
    @ObservationIgnored private let logger = Logger(subsystem: "local.auralis.AURALIS", category: "App")
    @ObservationIgnored private let performanceLogger = Logger(subsystem: "local.auralis.AURALIS", category: "Performance")
    @ObservationIgnored private var statsTicks = 0
    @ObservationIgnored let audioCapture = AudioCaptureController()
    @ObservationIgnored private var audioTimer: Timer?
    @ObservationIgnored private var audioTicks = 0
    @ObservationIgnored private let audioLogger = Logger(subsystem: "local.auralis.AURALIS", category: "Audio")
    nonisolated static let audioEnabledKey = "audioAnalysisEnabled"

    /// The BehaviorEngine's latest output, for the debug window (4.4); nil
    /// before the environment starts.
    var behaviorOutput: BehaviorOutput? { simulation?.behaviorOutput }

    /// Builds the GPU stack and shows the environment on the desktop.
    func start() {
        guard desktopManager == nil else { return }
        do {
            let context = try RenderContext()
            let monitor = PerformanceMonitor()
            let simulation = WorldSimulation()
            // The world listens to audio only while capture is running; in
            // every other state it eases back to its own behaviour.
            let capture = audioCapture
            simulation.audioFeed = {
                let snapshot = capture.snapshot()
                guard case .running = snapshot.state else { return nil }
                return snapshot.smoothed
            }
            simulation.setVisualSettings(settings.visual)
            let renderer = try MetalRenderer(context: context, simulation: simulation, performance: monitor,
                                             quality: settings.quality.quality)
            self.simulation = simulation
            self.renderer = renderer
            let manager = DesktopManager(renderer: renderer, disabledDisplays: settings.disabledDisplays)
            manager.onRenderingActiveChanged = { [weak self] _ in self?.refreshStatus() }
            manager.onDisplaysChanged = { [weak self] in self?.displays = Displays.current() }
            displays = Displays.current()
            desktopManager = manager
            performanceMonitor = monitor
            setEnvironmentEnabled(true)
            startStatsTimer()
            if isAudioEnabled { startAudio() }
        } catch {
            logger.error("Startup failed: \(String(describing: error), privacy: .public)")
            status = .failed(String(describing: error))
        }
    }

    func shutDown() {
        statsTimer?.invalidate()
        statsTimer = nil
        audioTimer?.invalidate()
        audioTimer = nil
        audioCapture.stopAndWait()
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

    /// Changes settings, applies them live and saves them.
    func updateSettings(_ change: (inout AppSettings) -> Void) {
        var next = settings
        change(&next)
        next.visual = next.visual.clamped()
        guard next != settings else { return }
        if next.quality != settings.quality, let renderer {
            do {
                try renderer.setQuality(next.quality.quality)
            } catch {
                logger.error("Quality change failed, keeping \(self.settings.quality.rawValue, privacy: .public): \(String(describing: error), privacy: .public)")
                next.quality = settings.quality
            }
        }
        if next.visual != settings.visual { simulation?.setVisualSettings(next.visual) }
        if next.disabledDisplays != settings.disabledDisplays {
            desktopManager?.setDisabledDisplays(next.disabledDisplays)
        }
        settings = next
        settings.save(logger: logger)
    }

    func resetSettings() { updateSettings { $0 = .standard } }

    /// Whether the environment shows on a display (5.2).
    func isDisplayEnabled(_ id: String) -> Bool { !settings.disabledDisplays.contains(id) }

    func setDisplay(_ id: String, enabled: Bool) {
        updateSettings { settings in
            if enabled { settings.disabledDisplays.remove(id) } else { settings.disabledDisplays.insert(id) }
        }
    }

    /// Turns system-audio analysis on or off. The first time it is turned
    /// on, macOS asks for the System Audio Recording permission.
    func setAudioEnabled(_ enabled: Bool) {
        isAudioEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.audioEnabledKey)
        if enabled { startAudio() } else { stopAudio() }
    }

    // MARK: Private

    private func startAudio() {
        audioCapture.start()
        audioTimer?.invalidate()
        // The menu shows audio status; 4 Hz is enough for a status line.
        // (The debug view, 3.3, reads snapshots at display rate itself.)
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAudio() }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        audioTimer = timer
    }

    private func stopAudio() {
        audioTimer?.invalidate()
        audioTimer = nil
        audioCapture.stop()
        audio = AudioCaptureController.Snapshot()
    }

    private func refreshAudio() {
        let previous = audio.state
        audio = audioCapture.snapshot()
        if audio.state != previous {
            audioLogger.info("Audio state: \(String(describing: self.audio.state), privacy: .public)")
        }
        // Every 2 s, record the smoothed features (numbers only) so capture
        // can be checked without the UI:
        //   log show --predicate 'subsystem == "local.auralis.AURALIS" AND category == "Audio"'
        audioTicks += 1
        if audioTicks % 8 == 0, audio.state == .running {
            let f = audio.smoothed
            let bands = f.bands.values.map { String(format: "%.2f", $0) }.joined(separator: " ")
            audioLogger.info("\(String(format: "%.1f dB peak %.2f centroid %.0f Hz flux %.2f onset %.2f var %.2f DR %.1f dB", f.loudnessDB, f.peak, f.spectralCentroid, f.spectralFlux, f.onsetStrength, f.energyVariation, f.dynamicRange), privacy: .public) bands [\(bands, privacy: .public)] frames \(self.audio.framesAnalysed) onsets \(self.audio.onsetCount) | \(String(format: "latency %.1f ms max %.1f, proc %.0f µs, chunk %d, gaps %d lost %.0f idle skips %d", self.audio.delivery.latencyMs, self.audio.delivery.maxLatencyMs, self.audio.delivery.processingMicroseconds, self.audio.delivery.chunkFrames, self.audio.delivery.gapCount, self.audio.delivery.lostSamples, self.audio.delivery.idleSkips), privacy: .public) | \(String(format: "beat %.0f BPM conf %.2f %@ kicks predicted %d detected %d, snares predicted %d detected %d", f.beatBPM, f.beatConfidence, f.beatLocked ? "locked" : "unlocked", f.predictedKicks, f.detectedKicks, f.predictedSnares, f.detectedSnares), privacy: .public)")
            if let behavior = simulation?.behaviorOutput {
                audioLogger.info("Behavior: \(String(format: "presence %.2f speed %+.2f deform %+.2f flow %+.2f particles %+.2f exposure %+.2f bloom %+.2f warp %+.2f expand %+.3f surface %+.2f temp %+.2f camera %+.2f float %.2f", behavior.presence, behavior[.evolutionSpeed], behavior[.deformation], behavior[.particleFlow], behavior[.particleBrightness], behavior[.exposure], behavior[.bloom], behavior[.structureWarp], behavior[.expansion], behavior[.surfaceMotion], behavior[.colorTemperature], behavior[.cameraMotion], behavior[.cameraFloat]), privacy: .public)")
            }
        }
    }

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
                    self.performanceLogger.info("\(String(format: "%.1f FPS, frame %.1f ms, GPU %.2f ms, %d×%d px", snapshot.framesPerSecond, snapshot.frameIntervalMilliseconds, snapshot.gpuMilliseconds, snapshot.renderWidth, snapshot.renderHeight), privacy: .public) (GPU per display frame; \(self.renderer?.viewCount ?? 0) display view(s))")
                }
            }
        }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        statsTimer = timer
    }
}

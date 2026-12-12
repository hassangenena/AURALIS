import Foundation
import IOKit.ps
import OSLog

/// What the Mac's power situation is (5.3).
struct PowerState: Equatable, Sendable {
    var onBattery = false
    var lowPowerMode = false
    var thermalState: ProcessInfo.ThermalState = .nominal

    /// A short reason for the menu, or nil when nothing calls for saving.
    var savingReason: String? {
        if thermalState == .critical || thermalState == .serious { return "Mac is hot" }
        if lowPowerMode { return "Low Power Mode" }
        if onBattery { return "on battery" }
        return nil
    }
}

/// When the environment should save power (spec §7 "performance mode").
enum PerformanceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Save power on battery, in Low Power Mode and when the Mac is hot.
    case automatic
    /// Always save power.
    case always
    /// Never save power (except when the Mac is critically hot).
    case off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .always: "Always On"
        case .off: "Off"
        }
    }

    /// Whether to save power now. A critically hot Mac always saves.
    func isSaving(_ power: PowerState) -> Bool {
        if power.thermalState == .critical { return true }
        switch self {
        case .automatic: return power.savingReason != nil
        case .always: return true
        case .off: return false
        }
    }
}

/// Watches battery, Low Power Mode and thermal state. Low Power Mode and
/// thermal changes arrive as notifications; the power source is polled
/// every few seconds (one cheap IOKit call), which avoids an IOKit C
/// callback for a change a few seconds of delay does not matter for.
@MainActor
final class PowerMonitor {
    private(set) var state = PowerState()
    var onChange: ((PowerState) -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    private let logger = Logger(subsystem: "local.auralis.AURALIS", category: "App")

    static let pollInterval: TimeInterval = 5

    init() {
        state = Self.read()
        let center = NotificationCenter.default
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }

    func refresh() {
        let next = Self.read()
        guard next != state else { return }
        state = next
        logger.info("Power: battery=\(next.onBattery), lowPower=\(next.lowPowerMode), thermal=\(next.thermalState.rawValue)")
        onChange?(next)
    }

    static func read() -> PowerState {
        PowerState(onBattery: isOnBattery(),
                   lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                   thermalState: ProcessInfo.processInfo.thermalState)
    }

    /// Whether the Mac is running on battery (false on desktops and when
    /// the power source cannot be read).
    static func isOnBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (type as String) == kIOPSBatteryPowerValue
    }
}

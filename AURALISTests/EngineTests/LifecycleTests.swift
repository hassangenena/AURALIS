import Foundation
import Testing
@testable import AURALIS

/// Milestone 5.3: performance mode decisions and settings. Sleep, wake and
/// Spaces need the real system (checked live).
struct LifecycleTests {
    @Test func automaticSavesOnBatteryLowPowerAndHeat() {
        let mode = PerformanceMode.automatic
        #expect(!mode.isSaving(PowerState()))
        #expect(mode.isSaving(PowerState(onBattery: true)))
        #expect(mode.isSaving(PowerState(lowPowerMode: true)))
        #expect(mode.isSaving(PowerState(thermalState: .serious)))
        #expect(!mode.isSaving(PowerState(thermalState: .fair)))
    }

    @Test func alwaysAndOffAreFixedExceptCriticalHeat() {
        #expect(PerformanceMode.always.isSaving(PowerState()))
        #expect(!PerformanceMode.off.isSaving(PowerState(onBattery: true, lowPowerMode: true)))
        #expect(PerformanceMode.off.isSaving(PowerState(thermalState: .critical)))
    }

    @Test func reasonsArePrioritised() {
        #expect(PowerState().savingReason == nil)
        #expect(PowerState(onBattery: true).savingReason == "on battery")
        #expect(PowerState(onBattery: true, lowPowerMode: true).savingReason == "Low Power Mode")
        #expect(PowerState(onBattery: true, thermalState: .critical).savingReason == "Mac is hot")
    }

    @Test func performanceModePersistsAndDefaultsToAutomatic() throws {
        var settings = AppSettings()
        #expect(settings.performanceMode == .automatic)
        settings.performanceMode = .off
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(AppSettings.self, from: data).performanceMode == .off)
        let old = Data(#"{"quality":"medium"}"#.utf8)
        #expect(try JSONDecoder().decode(AppSettings.self, from: old).performanceMode == .automatic)
    }

    @MainActor
    @Test func thePowerSourceCanBeRead() {
        // Whatever the machine is on, reading it works and agrees with itself.
        let state = PowerMonitor.read()
        #expect(state.onBattery == PowerMonitor.isOnBattery())
        #expect(state.lowPowerMode == ProcessInfo.processInfo.isLowPowerModeEnabled)
    }
}

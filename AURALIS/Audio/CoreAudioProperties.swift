import AppKit
import CoreAudio
import Foundation

/// Small typed wrappers over `AudioObjectGetPropertyData` (milestone 3.2).
enum CoreAudioProperties {
    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    /// Reads a fixed-size (POD) property.
    static func value<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, initial: T,
                         qualifier: UInt32? = nil) throws -> T {
        var address = address(selector)
        var size = UInt32(MemoryLayout<T>.size)
        var value = initial
        // Callers pass plain-data types (IDs, flags, AudioStreamBasicDescription).
        let status = withUnsafeMutableBytes(of: &value) { bytes -> OSStatus in
            guard let base = bytes.baseAddress else { return OSStatus(kAudioHardwareBadPropertySizeError) }
            if var qualifier {
                return AudioObjectGetPropertyData(object, &address, UInt32(MemoryLayout<UInt32>.size), &qualifier, &size, base)
            }
            return AudioObjectGetPropertyData(object, &address, 0, nil, &size, base)
        }
        guard status == noErr else { throw AudioSourceError.coreAudio(step: "read '\(fourCC(selector))'", status: status) }
        return value
    }

    /// Reads a CFString property (the caller owns the returned reference).
    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> String {
        var address = address(selector)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
        guard status == noErr else { throw AudioSourceError.coreAudio(step: "read '\(fourCC(selector))'", status: status) }
        guard let value else { return "" }
        return value.takeRetainedValue() as String
    }

    /// Reads an array of object IDs.
    static func objectList(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> [AudioObjectID] {
        var address = address(selector)
        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size)
        guard status == noErr else { throw AudioSourceError.coreAudio(step: "size of '\(fourCC(selector))'", status: status) }
        var list = [AudioObjectID](repeating: kAudioObjectUnknown, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &list)
        guard status == noErr else { throw AudioSourceError.coreAudio(step: "read '\(fourCC(selector))'", status: status) }
        return Array(list.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static func fourCC(_ selector: AudioObjectPropertySelector) -> String {
        AudioSourceError.fourCharacterCode(OSStatus(bitPattern: selector))
    }

    // MARK: System queries

    static func defaultOutputDevice() throws -> AudioObjectID {
        let device = try value(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice,
                               initial: AudioObjectID(kAudioObjectUnknown))
        guard device != kAudioObjectUnknown else { throw AudioSourceError.noOutputDevice }
        return device
    }

    /// Core Audio process objects whose bundle ID is in `bundleIDs`.
    static func processObjects(bundleIDs: Set<String>) -> [AudioObjectID] {
        guard !bundleIDs.isEmpty,
              let processes = try? objectList(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
        else { return [] }
        return processes.filter { process in
            guard let bundleID = try? string(process, kAudioProcessPropertyBundleID) else { return false }
            return bundleIDs.contains(bundleID)
        }
    }

    /// Whether a user-facing app (or one of its helper processes, e.g.
    /// `com.google.Chrome.helper`) other than AURALIS is playing audio.
    ///
    /// System daemons are ignored: some (e.g. `com.apple.CoreSpeech`) keep an
    /// output running permanently while producing silence, which made every
    /// quiet moment look like a denied permission.
    static func isOtherProcessPlayingAudio() -> Bool {
        guard let processes = try? objectList(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
        else { return false }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let appBundleIDs = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != ownPID }
            .compactMap(\.bundleIdentifier)
        guard !appBundleIDs.isEmpty else { return false }
        return processes.contains { process in
            let pid = (try? value(process, kAudioProcessPropertyPID, initial: pid_t(0))) ?? 0
            guard pid != ownPID,
                  ((try? value(process, kAudioProcessPropertyIsRunningOutput, initial: UInt32(0))) ?? 0) != 0,
                  let bundleID = try? string(process, kAudioProcessPropertyBundleID)
            else { return false }
            return isUserFacing(bundleID: bundleID, appBundleIDs: appBundleIDs)
        }
    }

    /// True for a regular app's bundle ID or one nested under it.
    static func isUserFacing(bundleID: String, appBundleIDs: [String]) -> Bool {
        appBundleIDs.contains { bundleID == $0 || bundleID.hasPrefix($0 + ".") }
    }
}

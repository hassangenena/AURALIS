import CoreAudio
import Foundation
import OSLog

/// Captures the system's audio output with a Core Audio process tap
/// (macOS 14.2+; milestone 3.2, TD-019).
///
/// A private, unmuted, stereo "global" tap (every process except the
/// excluded ones and AURALIS itself) is wrapped in a private aggregate
/// device whose clock follows the current output device; an IO block reads
/// the tapped audio. Playback is not affected.
///
/// Permission: the first start triggers macOS's "System Audio Recording"
/// prompt (Info.plist `NSAudioCaptureUsageDescription`). There is no public
/// API to query the decision; while denied, the tap delivers silence.
///
/// Use: audio is handed to `deliver` for real-time analysis and nothing
/// else. This class never records, stores or forwards it.
final class SystemAudioTap: AudioSource {
    /// Applications (bundle IDs) whose audio is never captured.
    let excludedBundleIDs: Set<String>

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let logger = Logger(subsystem: "local.auralis.AURALIS", category: "Audio")

    init(excludedBundleIDs: Set<String> = []) {
        self.excludedBundleIDs = excludedBundleIDs
    }

    deinit { stop() }

    func start(on queue: DispatchQueue,
               deliver: @escaping (UnsafePointer<AudioBufferList>, AudioStreamBasicDescription, AudioChunkTiming) -> Void) throws {
        stop()
        do {
            try createTap()
            let format = try CoreAudioProperties.value(tapID, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription())
            try Self.validate(format)
            try createAggregateDevice()

            var procID: AudioDeviceIOProcID?
            try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { _, input, inputTime, _, _ in
                // The input timestamp's host time and sample time are valid
                // for taps; fall back to "now" if the host time is missing.
                let time = inputTime.pointee
                let hostTime = time.mFlags.contains(.hostTimeValid) ? time.mHostTime : mach_absolute_time()
                deliver(input, format, AudioChunkTiming(hostTime: hostTime, sampleTime: time.mSampleTime))
            }, "create IO block")
            ioProcID = procID
            try check(AudioDeviceStart(aggregateID, procID), "start aggregate device")
            logger.info("System audio tap running: \(format.mSampleRate, format: .fixed(precision: 0)) Hz, \(format.mChannelsPerFrame) ch, excluded apps: \(self.excludedBundleIDs.count)")
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let ioProcID {
                logIfFailed(AudioDeviceStop(aggregateID, ioProcID), "stop aggregate device")
                logIfFailed(AudioDeviceDestroyIOProcID(aggregateID, ioProcID), "destroy IO block")
            }
            logIfFailed(AudioHardwareDestroyAggregateDevice(aggregateID), "destroy aggregate device")
        }
        ioProcID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown {
            logIfFailed(AudioHardwareDestroyProcessTap(tapID), "destroy tap")
        }
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    // MARK: - Setup

    private func createTap() throws {
        var excluded = CoreAudioProperties.processObjects(bundleIDs: excludedBundleIDs)
        // AURALIS itself makes no sound, but exclude it anyway if Core Audio
        // knows it as a process.
        if let own = try? CoreAudioProperties.value(AudioObjectID(kAudioObjectSystemObject),
                                                    kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                    initial: AudioObjectID(kAudioObjectUnknown),
                                                    qualifier: UInt32(bitPattern: ProcessInfo.processInfo.processIdentifier)),
           own != kAudioObjectUnknown {
            excluded.append(own)
        }
        let description = CATapDescription(__stereoGlobalTapButExcludeProcesses: excluded.map { NSNumber(value: $0) })
        description.name = "AURALIS analysis tap"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var tap = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(description, &tap), "create process tap")
        tapID = tap
    }

    private func createAggregateDevice() throws {
        let tapUID = try CoreAudioProperties.string(tapID, kAudioTapPropertyUID)
        let outputUID = try CoreAudioProperties.string(try CoreAudioProperties.defaultOutputDevice(), kAudioDevicePropertyDeviceUID)
        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AURALIS analysis",
            kAudioAggregateDeviceUIDKey: "local.auralis.tap.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID, kAudioSubTapDriftCompensationKey: true]],
        ]
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregate), "create aggregate device")
        aggregateID = aggregate
    }

    /// The analyzer reads 32-bit float PCM, interleaved or not.
    static func validate(_ format: AudioStreamBasicDescription) throws {
        guard format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mBitsPerChannel == 32,
              format.mChannelsPerFrame >= 1,
              format.mSampleRate > 0 else {
            throw AudioSourceError.unsupportedFormat(
                "id \(AudioSourceError.fourCharacterCode(OSStatus(bitPattern: format.mFormatID))), flags \(format.mFormatFlags), \(format.mBitsPerChannel) bit, \(format.mChannelsPerFrame) ch, \(format.mSampleRate) Hz")
        }
    }

    private func check(_ status: OSStatus, _ step: String) throws {
        guard status == noErr else { throw AudioSourceError.coreAudio(step: step, status: status) }
    }

    private func logIfFailed(_ status: OSStatus, _ step: String) {
        if status != noErr {
            logger.error("\(step, privacy: .public) failed: \(AudioSourceError.fourCharacterCode(status), privacy: .public)")
        }
    }
}

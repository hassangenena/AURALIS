import CoreAudio
import Dispatch

/// Anything that can deliver PCM audio for analysis (milestone 3.2, TD-019).
///
/// The boundary between capture and analysis: `AudioCaptureController`
/// knows nothing about how audio is obtained, so another permitted source
/// (an audio file the user owns, a test tone generator) can replace the
/// system tap.
protocol AudioSource: AnyObject {
    /// Starts delivering audio. `deliver` runs on `queue` with a buffer list
    /// that is valid only for the duration of the call, its format, and the
    /// timing of its first sample.
    func start(on queue: DispatchQueue,
               deliver: @escaping (UnsafePointer<AudioBufferList>, AudioStreamBasicDescription, AudioChunkTiming) -> Void) throws
    /// Stops delivery and releases system resources. Safe to call when stopped.
    func stop()
}

/// When a delivered chunk's first sample was captured (milestone 3.4).
struct AudioChunkTiming: Sendable, Equatable {
    /// Host clock (`mach_absolute_time` units) of the first sample.
    var hostTime: UInt64
    /// Position of the first sample in the source's sample timeline. A jump
    /// larger than the previous chunk's length means samples were lost.
    var sampleTime: Double
}

/// Errors from audio sources, with the failing step and Core Audio status.
enum AudioSourceError: Error, Equatable, CustomStringConvertible {
    case coreAudio(step: String, status: OSStatus)
    case unsupportedFormat(String)
    case noOutputDevice

    var description: String {
        switch self {
        case .coreAudio(let step, let status): "\(step) failed (OSStatus \(status) '\(Self.fourCharacterCode(status))')"
        case .unsupportedFormat(let detail): "unsupported audio format: \(detail)"
        case .noOutputDevice: "no audio output device"
        }
    }

    /// Core Audio statuses are often four printable characters.
    static func fourCharacterCode(_ status: OSStatus) -> String {
        let value = UInt32(bitPattern: status)
        let bytes = [24, 16, 8, 0].map { UInt8((value >> $0) & 0xFF) }
        guard bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) else { return "\(status)" }
        return String(decoding: bytes, as: UTF8.self)
    }
}

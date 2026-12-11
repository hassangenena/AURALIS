import Accelerate
import CoreAudio

/// Feeds a Core Audio buffer list into an `AudioAnalyzer` (milestone 3.2).
enum AudioBufferReader {
    /// Returns false when every sample in the buffer list is exactly zero
    /// (digital silence: nothing playing, or capture permission denied).
    @discardableResult
    static func feed(_ bufferList: UnsafePointer<AudioBufferList>, format: AudioStreamBasicDescription,
                     into analyzer: AudioAnalyzer, onFrame: (AudioFeatures) -> Void) -> Bool {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferList))
        let interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        // Common case (the tap): one interleaved buffer. No per-call arrays.
        if interleaved || buffers.count == 1, let buffer = buffers.first, let samples = floats(buffer) {
            let channels = interleaved ? max(Int(buffer.mNumberChannels), 1) : 1
            analyzer.process(interleaved: samples, channelCount: channels, onFrame: onFrame)
            return hasNonZero(samples)
        }
        var planar: [UnsafeBufferPointer<Float>] = []
        planar.reserveCapacity(buffers.count)
        var hasSignal = false
        for buffer in buffers {
            guard let samples = floats(buffer) else { continue }
            if !hasSignal { hasSignal = hasNonZero(samples) }
            planar.append(samples)
        }
        if !planar.isEmpty { analyzer.process(planar: planar, onFrame: onFrame) }
        return hasSignal
    }

    private static func floats(_ buffer: AudioBuffer) -> UnsafeBufferPointer<Float>? {
        guard let data = buffer.mData else { return nil }
        return UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self),
                                   count: Int(buffer.mDataByteSize) / MemoryLayout<Float>.size)
    }

    private static func hasNonZero(_ samples: UnsafeBufferPointer<Float>) -> Bool {
        guard let base = samples.baseAddress, !samples.isEmpty else { return false }
        var peak: Float = 0
        vDSP_maxmgv(base, 1, &peak, vDSP_Length(samples.count))
        return peak > 0 || !peak.isFinite
    }
}

import CoreAudio
import Foundation
import OSLog
import Synchronization

/// Runs audio capture and analysis off the main thread and publishes the
/// latest features (milestone 3.2, TD-019).
///
/// Threading:
/// - `controlQueue` (serial) starts, stops and restarts the source.
/// - `ioQueue` (serial, user-interactive) receives audio; the analyzer and
///   smoothing are touched only there. The two must differ: Core Audio
///   dispatches IO blocks synchronously, and `AudioDeviceStop` waits for the
///   current IO cycle, so stopping from the delivery queue would deadlock.
/// - Readers on any thread call `snapshot()`, which copies the latest state
///   under a `Mutex`, so the render loop never waits on audio work.
final class AudioCaptureController: @unchecked Sendable {
    /// What the capture is doing, as far as can be observed.
    enum State: Equatable, Sendable {
        case stopped
        case running
        /// Running, but only digital silence has arrived since start while
        /// a user app is playing audio: probably a denied System Audio
        /// Recording permission (Core Audio offers no API to ask). Never
        /// reported once any signal has arrived, since that proves access.
        case likelyDenied
        case failed(String)
    }

    /// The latest analysis, copied out for readers.
    struct Snapshot: Sendable {
        var state: State = .stopped
        var raw: AudioFeatures = .silent
        var smoothed: AudioFeatures = .silent
        var sampleRate: Double = 0
        var channelCount: Int = 0
        /// Frames analysed since start (the debug view uses it to show
        /// that analysis is alive even in silence).
        var framesAnalysed: Int = 0
        /// Seconds since a non-zero sample arrived; nil before any did.
        var secondsSinceSignal: Double?
        /// Onsets detected since start (raw onset strength crossing 0.5).
        var onsetCount: Int = 0
        /// Delivery health (milestone 3.4).
        var delivery = DeliveryStats()
    }

    /// How promptly and completely audio arrives (milestone 3.4).
    struct DeliveryStats: Sendable, Equatable {
        /// Capture of a chunk's first sample → start of its analysis, in ms
        /// (smoothed over ~1 s). Includes the chunk's own duration.
        var latencyMs: Double = 0
        /// Largest latency in the last ~5 s, in ms.
        var maxLatencyMs: Double = 0
        /// Analysis time per chunk, in µs (smoothed).
        var processingMicroseconds: Double = 0
        /// Frames per delivered chunk (latest).
        var chunkFrames: Int = 0
        /// Discontinuities in the sample timeline while audio was playing
        /// (signal within the last second): real loss of audio.
        var gapCount: Int = 0
        /// Samples lost in those gaps.
        var lostSamples: Double = 0
        /// Discontinuities during digital silence. With nothing playing,
        /// Core Audio skips a cycle about once a second (measured live,
        /// 3.4); no audio is lost, so these are counted apart.
        var idleSkips: Int = 0
    }

    /// After this long of pure zeros while another process plays audio,
    /// the state becomes `.likelyDenied`.
    static let denialSuspicionSeconds: Double = 3

    private let makeSource: () -> AudioSource
    private let isOtherAudioPlaying: () -> Bool
    private let controlQueue = DispatchQueue(label: "local.auralis.audio.control", qos: .userInitiated)
    private let ioQueue = DispatchQueue(label: "local.auralis.audio.io", qos: .userInteractive)
    private let shared = Mutex(Snapshot())
    /// Recent frames for the debug view (milestone 3.3): 12 s at 48 kHz.
    private let history = Mutex(AudioFeatureHistory(capacity: 560))
    private let logger = Logger(subsystem: "local.auralis.AURALIS", category: "Audio")

    // controlQueue-confined.
    private var source: AudioSource?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    /// A coalesced restart after output changes (controlQueue only).
    private var pendingDeviceRestart: DispatchWorkItem?
    // ioQueue-confined.
    private var analyzer: AudioAnalyzer?
    private var smoothing = AudioSmoothing()
    private var streamTime: Double = 0
    private var lastSignalTime: Double?
    private var lastPlaybackCheck: Double = -.infinity
    private var otherAudioPlaying = false
    private var previousOnsetStrength: Float = 0
    private var expectedSampleTime: Double?
    private var stats = DeliveryStats()
    private var maxWindowStart: Double = 0
    private static let hostTicksPerSecond: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return 1e9 * Double(info.denom) / Double(info.numer)
    }()

    /// Waits before retrying a failed start (seconds); the last value
    /// repeats. A start can fail transiently: while the permission prompt
    /// waits for the user, Core Audio's start call times out (seen live,
    /// 4.1), and the user's Allow arrives after the failure.
    let retryDelays: [Double]
    /// A scheduled retry (controlQueue only).
    private var pendingRetry: DispatchWorkItem?
    private var failedAttempts = 0

    init(makeSource: @escaping () -> AudioSource = { SystemAudioTap() },
         isOtherAudioPlaying: @escaping () -> Bool = CoreAudioProperties.isOtherProcessPlayingAudio,
         retryDelays: [Double] = [2, 5, 15, 30]) {
        self.makeSource = makeSource
        self.isOtherAudioPlaying = isOtherAudioPlaying
        self.retryDelays = retryDelays
        controlQueue.setSpecific(key: Self.queueKey, value: ())
    }

    deinit {
        // Never sync onto our own queue (a deadlock); the last reference is
        // normally dropped on the main thread.
        if DispatchQueue.getSpecific(key: Self.queueKey) == nil {
            controlQueue.sync { stopOnQueue() }
        } else {
            stopOnQueue()
        }
    }

    private static let queueKey = DispatchSpecificKey<Void>()

    func snapshot() -> Snapshot { shared.withLock { $0 } }

    /// Frames analysed after `sequence` (oldest first) and the newest
    /// sequence number, for readers that want every frame (the debug view).
    func frames(after sequence: Int) -> (frames: [AudioFramePair], latest: Int) {
        history.withLock { ($0.frames(after: sequence), $0.latestSequence) }
    }

    /// Starts capture. Returns at once; failures show in `snapshot().state`.
    func start() {
        controlQueue.async {
            self.cancelRetry()
            self.startOnQueue()
        }
    }

    func stop() {
        controlQueue.async {
            self.cancelRetry()
            self.stopOnQueue()
        }
    }

    /// Stops and waits until the tap is destroyed (for app termination).
    func stopAndWait() {
        controlQueue.sync {
            cancelRetry()
            stopOnQueue()
        }
    }

    // MARK: - Queue-confined

    private func startOnQueue() {
        stopOnQueue()
        let source = makeSource()
        do {
            try source.start(on: ioQueue) { [weak self] buffers, format, timing in
                self?.receive(buffers, format: format, timing: timing)
            }
            self.source = source
            watchDefaultOutputDevice()
            failedAttempts = 0
            shared.withLock { $0 = Snapshot(state: .running) }
        } catch {
            let delay = retryDelays.isEmpty ? nil : retryDelays[min(failedAttempts, retryDelays.count - 1)]
            failedAttempts += 1
            logger.error("Audio capture failed to start (attempt \(self.failedAttempts)): \(String(describing: error), privacy: .public)")
            shared.withLock { $0 = Snapshot(state: .failed(String(describing: error))) }
            if let delay { scheduleRetry(after: delay) }
        }
    }

    private func scheduleRetry(after delay: Double) {
        cancelRetry()
        let retry = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingRetry = nil
            self.logger.info("Retrying audio capture")
            self.startOnQueue()
        }
        pendingRetry = retry
        controlQueue.asyncAfter(deadline: .now() + delay, execute: retry)
    }

    /// Called by every public start/stop: an explicit request replaces any
    /// scheduled retry and starts the backoff over.
    private func cancelRetry() {
        pendingRetry?.cancel()
        pendingRetry = nil
        failedAttempts = 0
    }

    private func stopOnQueue() {
        unwatchDefaultOutputDevice()
        source?.stop()
        source = nil
        // Waits out any delivery still in flight, then resets analysis.
        ioQueue.sync {
            analyzer = nil
            smoothing = AudioSmoothing()
            streamTime = 0
            lastSignalTime = nil
            lastPlaybackCheck = -.infinity
            otherAudioPlaying = false
            previousOnsetStrength = 0
            expectedSampleTime = nil
            stats = DeliveryStats()
            maxWindowStart = 0
            history.withLock { $0.removeAll() }
            shared.withLock { $0 = Snapshot(state: .stopped) }
        }
    }

    private func receive(_ buffers: UnsafePointer<AudioBufferList>, format: AudioStreamBasicDescription,
                         timing: AudioChunkTiming) {
        let arrival = mach_absolute_time()
        if analyzer == nil || analyzer?.sampleRate != format.mSampleRate {
            do {
                analyzer = try AudioAnalyzer(sampleRate: format.mSampleRate)
                smoothing = AudioSmoothing()
            } catch {
                logger.error("Analyzer setup failed: \(String(describing: error), privacy: .public)")
                shared.withLock { $0.state = .failed(String(describing: error)) }
                return
            }
        }
        guard let analyzer else { return }
        var latestRaw: AudioFeatures?
        var latestSmoothed: AudioFeatures?
        var pairs: [AudioFramePair] = []
        var frames = 0
        var onsets = 0
        let hasSignal = AudioBufferReader.feed(buffers, format: format, into: analyzer) { features in
            latestRaw = features
            if features.onsetStrength >= 0.5, previousOnsetStrength < 0.5 { onsets += 1 }
            previousOnsetStrength = features.onsetStrength
            let smoothed = smoothing.update(features, dt: analyzer.frameInterval)
            latestSmoothed = smoothed
            pairs.append(AudioFramePair(raw: features, smoothed: smoothed))
            frames += 1
        }
        let chunkFrames = Double(buffers.pointee.mBuffers.mDataByteSize) / Double(max(format.mBytesPerFrame, 1))
        let recentlyPlaying = hasSignal || lastSignalTime.map { streamTime - $0 < 1 } ?? false
        updateDeliveryStats(timing: timing, arrival: arrival, chunkFrames: chunkFrames, playing: recentlyPlaying)
        streamTime += chunkFrames / format.mSampleRate
        if hasSignal { lastSignalTime = streamTime }

        // Checking other processes costs a few property reads: once a second.
        if !hasSignal, lastSignalTime == nil, streamTime - lastPlaybackCheck >= 1 {
            lastPlaybackCheck = streamTime
            otherAudioPlaying = isOtherAudioPlaying()
        }
        let silentFor = streamTime - (lastSignalTime ?? 0)
        let state: State = (lastSignalTime == nil && otherAudioPlaying && silentFor >= Self.denialSuspicionSeconds)
            ? .likelyDenied : .running

        if !pairs.isEmpty {
            history.withLock { history in for pair in pairs { history.append(pair) } }
        }
        shared.withLock { snapshot in
            if case .failed = snapshot.state { return }
            snapshot.state = state
            if let latestRaw { snapshot.raw = latestRaw }
            if let latestSmoothed { snapshot.smoothed = latestSmoothed }
            snapshot.sampleRate = format.mSampleRate
            snapshot.channelCount = Int(format.mChannelsPerFrame)
            snapshot.framesAnalysed += frames
            snapshot.onsetCount += onsets
            snapshot.delivery = stats
            snapshot.secondsSinceSignal = lastSignalTime.map { streamTime - $0 }
        }
    }

    /// Latency, processing time and timeline gaps (ioQueue).
    private func updateDeliveryStats(timing: AudioChunkTiming, arrival: UInt64, chunkFrames: Double, playing: Bool) {
        let ticks = Self.hostTicksPerSecond
        let latency = arrival >= timing.hostTime ? Double(arrival - timing.hostTime) / ticks * 1000 : 0
        let processing = Double(mach_absolute_time() - arrival) / ticks * 1e6
        let blend = 0.05   // ~1 s at 10 ms chunks
        if stats.chunkFrames == 0 {
            stats.latencyMs = latency
            stats.processingMicroseconds = processing
        } else {
            stats.latencyMs += (latency - stats.latencyMs) * blend
            stats.processingMicroseconds += (processing - stats.processingMicroseconds) * blend
        }
        // Max over a ~5 s window: restart the window when it expires.
        if streamTime - maxWindowStart > 5 { stats.maxLatencyMs = 0; maxWindowStart = streamTime }
        stats.maxLatencyMs = max(stats.maxLatencyMs, latency)
        stats.chunkFrames = Int(chunkFrames)
        // More than half a sample off the expected position counts as a gap.
        if let expected = expectedSampleTime, abs(timing.sampleTime - expected) > 0.5 {
            guard playing else {
                stats.idleSkips += 1
                expectedSampleTime = timing.sampleTime + chunkFrames
                return
            }
            stats.gapCount += 1
            stats.lostSamples += max(timing.sampleTime - expected, 0)
            logger.info("Audio timeline gap: expected sample \(expected, format: .fixed(precision: 0)), got \(timing.sampleTime, format: .fixed(precision: 0))")
        }
        expectedSampleTime = timing.sampleTime + chunkFrames
    }

    /// The tap's aggregate device is clocked by the output device chosen at
    /// start; when the user switches output (headphones, AirPlay) capture is
    /// rebuilt on the new device.
    private func watchDefaultOutputDevice() {
        var address = CoreAudioProperties.address(kAudioHardwarePropertyDefaultOutputDevice)
        // Switching output can fire several notifications at once (seen
        // live, 3.4): restart once, 0.2 s after the last one.
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.source != nil else { return }
            self.pendingDeviceRestart?.cancel()
            let restart = DispatchWorkItem { [weak self] in
                guard let self, self.source != nil else { return }
                self.pendingDeviceRestart = nil
                self.logger.info("Default output device changed; restarting audio capture")
                self.startOnQueue()
            }
            self.pendingDeviceRestart = restart
            self.controlQueue.asyncAfter(deadline: .now() + 0.2, execute: restart)
        }
        let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, controlQueue, listener)
        if status == noErr {
            deviceListener = listener
        } else {
            logger.error("Could not watch the output device: \(AudioSourceError.fourCharacterCode(status), privacy: .public)")
        }
    }

    private func unwatchDefaultOutputDevice() {
        pendingDeviceRestart?.cancel()
        pendingDeviceRestart = nil
        guard let listener = deviceListener else { return }
        var address = CoreAudioProperties.address(kAudioHardwarePropertyDefaultOutputDevice)
        let status = AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, controlQueue, listener)
        if status != noErr {
            logger.error("Could not stop watching the output device: \(AudioSourceError.fourCharacterCode(status), privacy: .public)")
        }
        deviceListener = nil
    }
}

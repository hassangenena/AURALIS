import CoreAudio
import Foundation
import Synchronization
import Testing
@testable import AURALIS

/// A permitted, synthetic source: delivers a generated signal in 10 ms
/// stereo interleaved chunks from a timer on the capture queue.
private final class FakeSource: AudioSource, @unchecked Sendable {
    enum Signal { case tone, zeros, toneThenZeros, clicks }
    let signal: Signal
    let failure: AudioSourceError?
    private var timer: DispatchSourceTimer?
    private var phase: Double = 0
    private var sampleIndex = 0
    private var sampleTime: Double = 0
    private var chunkIndex = 0
    /// When > 0, every `dropEvery`th chunk jumps 480 samples ahead.
    var dropEvery = 0
    let stopCount = Mutex(0)

    init(_ signal: Signal, failure: AudioSourceError? = nil) {
        self.signal = signal
        self.failure = failure
    }

    static let format = AudioStreamBasicDescription(
        mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
        mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)

    func start(on queue: DispatchQueue,
               deliver: @escaping (UnsafePointer<AudioBufferList>, AudioStreamBasicDescription, AudioChunkTiming) -> Void) throws {
        if let failure { throw failure }
        let frames = 480
        var samples = [Float](repeating: 0, count: frames * 2)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        // Faster than real time (10 ms of audio every 2 ms) to keep tests short.
        timer.schedule(deadline: .now(), repeating: .milliseconds(2))
        timer.setEventHandler { [self] in
            for i in 0..<frames {
                var v: Float = 0
                switch signal {
                case .tone: v = Float(0.5 * sin(phase))
                case .toneThenZeros: v = sampleIndex < 48_000 ? Float(0.5 * sin(phase)) : 0
                case .clicks: v = sampleIndex % 12_000 < 48 ? 0.8 : 0
                case .zeros: v = 0
                }
                phase += 2 * .pi * 440 / 48_000
                sampleIndex += 1
                samples[2 * i] = v; samples[2 * i + 1] = v
            }
            samples.withUnsafeMutableBytes { bytes in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
                // Optionally skip ahead in the timeline every 50 chunks.
                if dropEvery > 0, chunkIndex > 0, chunkIndex % dropEvery == 0 { sampleTime += 480 }
                chunkIndex += 1
                deliver(&list, Self.format, AudioChunkTiming(hostTime: mach_absolute_time(), sampleTime: sampleTime))
                sampleTime += Double(frames)
            }
        }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
        stopCount.withLock { $0 += 1 }
    }
}

/// Polls `condition` until it holds or `timeout` passes. The timeout is a
/// ceiling, not a wait: generous because GPU tests compiling shaders in
/// parallel can starve the fake source's 2 ms timer for seconds.
private func eventually(timeout: Duration = .seconds(30), _ condition: () -> Bool) async -> Bool {
    let clock = ContinuousClock(), deadline = clock.now + timeout
    while clock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

struct AudioCaptureControllerTests {
    @Test func analysesASourceOffTheMainThread() async {
        let controller = AudioCaptureController(makeSource: { FakeSource(.tone) }, isOtherAudioPlaying: { false })
        controller.start()
        let ok = await eventually { controller.snapshot().framesAnalysed > 20 }
        #expect(ok)
        let s = controller.snapshot()
        #expect(s.state == .running)
        #expect(s.sampleRate == 48_000 && s.channelCount == 2)
        #expect(!s.raw.isSilent)
        #expect(abs(s.raw.loudnessDB - (-9.03)) < 0.5)       // 0.5-amplitude sine
        #expect(s.raw.bands.lowMid > 0.5)                      // 440 Hz: 250–500 Hz band
        #expect(s.secondsSinceSignal.map { $0 < 0.1 } == true)
        controller.stopAndWait()
        #expect(controller.snapshot().state == .stopped)
    }

    @Test func zerosWhileOthersPlayReadAsLikelyDenied() async {
        let controller = AudioCaptureController(makeSource: { FakeSource(.zeros) }, isOtherAudioPlaying: { true })
        controller.start()
        let denied = await eventually { controller.snapshot().state == .likelyDenied }
        #expect(denied)
        #expect(controller.snapshot().raw.isSilent)
        controller.stopAndWait()
    }

    @Test func zerosInAQuietSystemAreJustSilence() async {
        let controller = AudioCaptureController(makeSource: { FakeSource(.zeros) }, isOtherAudioPlaying: { false })
        controller.start()
        // 3 s of stream time arrives in ~0.6 s at the fake's 5× rate.
        let progressed = await eventually { controller.snapshot().framesAnalysed > 200 }
        #expect(progressed)
        #expect(controller.snapshot().state == .running)
        controller.stopAndWait()
    }

    @Test func startFailureIsReportedNotHidden() async {
        let controller = AudioCaptureController(
            makeSource: { FakeSource(.tone, failure: .coreAudio(step: "create process tap", status: -1)) },
            isOtherAudioPlaying: { false })
        controller.start()
        let failed = await eventually { if case .failed = controller.snapshot().state { true } else { false } }
        #expect(failed)
        if case .failed(let message) = controller.snapshot().state {
            #expect(message.contains("create process tap"))
        }
    }

    @Test func aFailedStartIsRetriedUntilItWorks() async {
        // Two transient failures (as while the permission prompt is open),
        // then success: capture must come up on its own.
        let attempts = Mutex(0)
        let controller = AudioCaptureController(
            makeSource: {
                let n = attempts.withLock { $0 += 1; return $0 }
                return n <= 2 ? FakeSource(.tone, failure: .coreAudio(step: "start aggregate device", status: 268451843))
                              : FakeSource(.tone)
            },
            isOtherAudioPlaying: { false }, retryDelays: [0.05])
        controller.start()
        let running = await eventually { controller.snapshot().framesAnalysed > 5 }
        #expect(running)
        #expect(attempts.withLock { $0 } == 3)
        controller.stopAndWait()
    }

    @Test func stoppingCancelsAPendingRetry() async {
        let attempts = Mutex(0)
        let controller = AudioCaptureController(
            makeSource: { attempts.withLock { $0 += 1 }; return FakeSource(.tone, failure: .coreAudio(step: "x", status: -1)) },
            isOtherAudioPlaying: { false }, retryDelays: [0.3])
        controller.start()
        _ = await eventually { attempts.withLock { $0 } >= 1 }
        controller.stopAndWait()
        // Under load a retry may already have run; none may run after stop.
        let atStop = attempts.withLock { $0 }
        try? await Task.sleep(for: .milliseconds(900))
        #expect(attempts.withLock { $0 } == atStop)
    }

    @Test func stopReleasesTheSourceAndRestartWorks() async {
        let sources = Mutex<[FakeSource]>([])
        let controller = AudioCaptureController(
            makeSource: { let s = FakeSource(.tone); sources.withLock { $0.append(s) }; return s },
            isOtherAudioPlaying: { false })
        controller.start()
        _ = await eventually { controller.snapshot().framesAnalysed > 5 }
        controller.stopAndWait()
        controller.start()
        let restarted = await eventually { controller.snapshot().framesAnalysed > 5 }
        #expect(restarted)
        controller.stopAndWait()
        let all = sources.withLock { $0 }
        #expect(all.count == 2)
        #expect(all.allSatisfy { $0.stopCount.withLock { $0 } >= 1 })
    }

    @Test func signalProvesAccessSoLaterSilenceIsNotDenial() async {
        // Tone first, then zeros: the zeros are a quiet system, not a denial.
        let controller = AudioCaptureController(makeSource: { FakeSource(.toneThenZeros) }, isOtherAudioPlaying: { true })
        controller.start()
        let silentLongEnough = await eventually { (controller.snapshot().secondsSinceSignal ?? 0) > 4 }
        #expect(silentLongEnough)
        #expect(controller.snapshot().state == .running)
        controller.stopAndWait()
    }

    @Test func clicksAreCountedAsOnsets() async {
        let controller = AudioCaptureController(makeSource: { FakeSource(.clicks) }, isOtherAudioPlaying: { false })
        controller.start()
        // 4 clicks per second of stream; 5 s of stream time.
        let ok = await eventually { controller.snapshot().framesAnalysed > 235 }
        #expect(ok)
        // The fake keeps running while we wait, so compare within one
        // snapshot: 4 clicks per second of analysed stream (±10%, +1 edge).
        let s = controller.snapshot()
        let seconds = Double(s.framesAnalysed) * 1024 / 48_000
        let expected = seconds * 4
        #expect(abs(Double(s.onsetCount) - expected) <= expected * 0.1 + 1,
                "onsets: \(s.onsetCount) in \(seconds) s")
        controller.stopAndWait()
    }

    @Test func onlyUserAppsAndTheirHelpersCountAsPlaying() {
        let apps = ["com.google.Chrome", "com.apple.Music"]
        #expect(CoreAudioProperties.isUserFacing(bundleID: "com.google.Chrome.helper", appBundleIDs: apps))
        #expect(CoreAudioProperties.isUserFacing(bundleID: "com.apple.Music", appBundleIDs: apps))
        #expect(!CoreAudioProperties.isUserFacing(bundleID: "com.apple.CoreSpeech", appBundleIDs: apps))
        #expect(!CoreAudioProperties.isUserFacing(bundleID: "com.google.ChromeX", appBundleIDs: apps))
    }

    @Test func deliveryStatsReportLatencyAndGaps() async {
        let controller = AudioCaptureController(makeSource: { let s = FakeSource(.tone); s.dropEvery = 50; return s },
                                                isOtherAudioPlaying: { false })
        controller.start()
        let ok = await eventually { controller.snapshot().delivery.gapCount >= 3 }
        #expect(ok)
        let d = controller.snapshot().delivery
        #expect(d.chunkFrames == 480)
        #expect(d.lostSamples == Double(d.gapCount) * 480)
        // The fake stamps chunks just before delivery: latency is tiny.
        #expect(d.latencyMs >= 0 && d.latencyMs < 50)
        #expect(d.maxLatencyMs >= d.latencyMs * 0.5)
        #expect(d.processingMicroseconds > 0)
        controller.stopAndWait()
    }

    @Test func skipsDuringSilenceAreNotLoss() async {
        let controller = AudioCaptureController(makeSource: { let s = FakeSource(.zeros); s.dropEvery = 50; return s },
                                                isOtherAudioPlaying: { false })
        controller.start()
        let ok = await eventually { controller.snapshot().delivery.idleSkips >= 3 }
        #expect(ok)
        #expect(controller.snapshot().delivery.gapCount == 0)
        controller.stopAndWait()
    }

    @Test func aContinuousTimelineHasNoGaps() async {
        let controller = AudioCaptureController(makeSource: { FakeSource(.tone) }, isOtherAudioPlaying: { false })
        controller.start()
        _ = await eventually { controller.snapshot().framesAnalysed > 100 }
        #expect(controller.snapshot().delivery.gapCount == 0)
        controller.stopAndWait()
    }

    @Test func formatValidationAcceptsFloatAndRejectsInteger() throws {
        try SystemAudioTap.validate(FakeSource.format)
        var integer = FakeSource.format
        integer.mFormatFlags = kAudioFormatFlagIsSignedInteger
        integer.mBitsPerChannel = 16
        #expect(throws: AudioSourceError.self) { try SystemAudioTap.validate(integer) }
    }

    @Test func coreAudioStatusesReadAsFourCharacterCodes() {
        #expect(AudioSourceError.fourCharacterCode(OSStatus(bitPattern: 0x7768_6F3F)) == "who?")
        #expect(AudioSourceError.fourCharacterCode(-50) == "-50")
    }
}

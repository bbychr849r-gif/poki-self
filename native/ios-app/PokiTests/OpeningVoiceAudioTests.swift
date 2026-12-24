import AudioToolbox
import AVFoundation
import WebRTC
import XCTest
@testable import Poki

final class OpeningVoiceAudioTests: XCTestCase {
    private final class DelegateProbe: NSObject, RTCAudioDeviceDelegate, @unchecked Sendable {
        let preferredInputSampleRate = 48_000.0
        let preferredOutputSampleRate = 48_000.0
        let preferredInputIOBufferDuration = 0.01
        let preferredOutputIOBufferDuration = 0.01
        private let lock = NSLock()
        private var _sent: [Int16] = []
        private var _chunkCounts: [Int] = []
        private var _deliveredSampleTimes: [Double] = []
        private var _recordedCallbackCount = 0
        private var _inputInterruptedCount = 0
        private var _outputInterruptedCount = 0
        private var _deliveryStatus: OSStatus = noErr
        private var _playoutSamples: [Int16] = []
        private var _playoutStatus: OSStatus = noErr
        private var _playoutSilent = false
        private let recordedWaiter = AsyncThresholdWaiter<Int>()
        private let inputInterruptedWaiter = AsyncThresholdWaiter<Int>()

        var sent: [Int16] { lock.withLock { _sent } }
        var chunkCounts: [Int] { lock.withLock { _chunkCounts } }
        var deliveredSampleTimes: [Double] { lock.withLock { _deliveredSampleTimes } }
        var recordedCallbackCount: Int { lock.withLock { _recordedCallbackCount } }
        var inputInterruptedCount: Int { lock.withLock { _inputInterruptedCount } }
        var outputInterruptedCount: Int { lock.withLock { _outputInterruptedCount } }
        var deliveryStatus: OSStatus { get { lock.withLock { _deliveryStatus } } set { lock.withLock { _deliveryStatus = newValue } } }
        var playoutSamples: [Int16] { get { lock.withLock { _playoutSamples } } set { lock.withLock { _playoutSamples = newValue } } }
        var playoutStatus: OSStatus { get { lock.withLock { _playoutStatus } } set { lock.withLock { _playoutStatus = newValue } } }
        var playoutSilent: Bool { get { lock.withLock { _playoutSilent } } set { lock.withLock { _playoutSilent = newValue } } }

        func waitForRecordedCallback(after priorCount: Int, timeout: Duration = .seconds(5),
                                     file: StaticString = #filePath, line: UInt = #line) async -> Int {
            await recordedWaiter.wait(timeout: timeout, description: "recorded callback after \(priorCount)",
                                      where: { $0 >= priorCount + 1 }, file: file, line: line) ?? priorCount
        }

        func waitForInputInterrupted(after priorCount: Int, timeout: Duration = .seconds(5),
                                     file: StaticString = #filePath, line: UInt = #line) async -> Int {
            await inputInterruptedWaiter.wait(timeout: timeout, description: "input interruption notification after \(priorCount)",
                                              where: { $0 >= priorCount + 1 }, file: file, line: line) ?? priorCount
        }

        var deliverRecordedData: RTCAudioDeviceDeliverRecordedDataBlock {
            { [weak self] _, timestamp, _, count, buffer, _, _ in
                guard let self else { return noErr }
                let (status, total): (OSStatus, Int) = self.lock.withLock {
                    self._recordedCallbackCount += 1
                    self._chunkCounts.append(Int(count))
                    self._deliveredSampleTimes.append(timestamp.pointee.mSampleTime)
                    if let data = buffer?.pointee.mBuffers.mData?.assumingMemoryBound(to: Int16.self) {
                        self._sent.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(count)))
                    }
                    return (self._deliveryStatus, self._recordedCallbackCount)
                }
                self.recordedWaiter.update(total)
                return status
            }
        }

        var getPlayoutData: RTCAudioDeviceGetPlayoutDataBlock {
            { [weak self] flags, _, _, count, buffer in
                guard let self else { return noErr }
                let (status, silent, samples) = self.lock.withLock { (self._playoutStatus, self._playoutSilent, self._playoutSamples) }
                if status != noErr { return status }
                if silent {
                    flags.pointee.insert(.unitRenderAction_OutputIsSilence)
                    return noErr
                }
                if let destination = buffer.pointee.mBuffers.mData?.assumingMemoryBound(to: Int16.self) {
                    let n = min(Int(count), samples.count)
                    for i in 0..<n { destination[i] = samples[i] }
                    if n < Int(count) { destination.advanced(by: n).update(repeating: 0, count: Int(count) - n) }
                }
                return noErr
            }
        }

        func notifyAudioInputParametersChange() {}
        func notifyAudioOutputParametersChange() {}
        func notifyAudioInputInterrupted() {
            let total = lock.withLock { _inputInterruptedCount += 1; return _inputInterruptedCount }
            inputInterruptedWaiter.update(total)
        }
        func notifyAudioOutputInterrupted() { lock.withLock { _outputInterruptedCount += 1 } }
        func dispatchAsync(_ block: @escaping () -> Void) { block() }
        func dispatchSync(_ block: @escaping () -> Void) { block() }
    }

    private final class GenerationRenderTracker: @unchecked Sendable {
        private let lock = NSLock()
        private var initialGeneration: UInt64?
        private var generations: Set<UInt64> = []
        private let waiter = AsyncThresholdWaiter<UInt64>()

        func record(_ generation: UInt64) -> Bool {
            let isInitial = lock.withLock {
                if initialGeneration == nil { initialGeneration = generation }
                generations.insert(generation)
                return generation == initialGeneration
            }
            waiter.update(generation)
            return isInitial
        }

        var observedGenerations: Set<UInt64> { lock.withLock { generations } }

        func waitForGeneration(greaterThan prior: UInt64, timeout: Duration = .seconds(5),
                               file: StaticString = #filePath, line: UInt = #line) async -> UInt64? {
            await waiter.wait(timeout: timeout, description: "render callback on AudioUnit generation > \(prior)",
                              where: { $0 > prior }, file: file, line: line)
        }
    }

    private func assertCallbackAdvances(on probe: DelegateProbe, timeout: Duration = .seconds(5),
                                        message: String = "", file: StaticString = #filePath, line: UInt = #line) async {
        let baseline = probe.recordedCallbackCount
        let next = await probe.waitForRecordedCallback(after: baseline, timeout: timeout, file: file, line: line)
        XCTAssertGreaterThan(next, baseline, message, file: file, line: line)
    }

    private func startRecording(_ audio: OpeningVoiceAudio, with probe: DelegateProbe, session: Int? = nil,
                                file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(audio.initialize(with: probe), file: file, line: line)
        XCTAssertTrue(audio.initializeRecording(), file: file, line: line)
        XCTAssertTrue(audio.startRecording(), file: file, line: line)
        if let session { XCTAssertTrue(audio.allowSending(session: session), file: file, line: line) }
    }

    @MainActor
    func testAudioUnitRenderErrorLogsExplicitlyAndReleasesSessionOnStop() throws {
        let capture = VoiceLogCapture("render-error")
        let session = RTCAudioSession.sharedInstance()
        let audio = OpeningVoiceAudio(session: 1, playReadyChime: false)
        try audio.startCapture()
        defer { _ = audio.stopCapture(session: 1) }

        XCTAssertTrue(audio.ensureRunning(), "startCapture must leave the VPIO audio unit and RTCAudioSession running")
        XCTAssertTrue(session.isActive)

        var flags: AudioUnitRenderActionFlags = []
        var timestamp = AudioTimeStamp()
        let status = audio.handleAudioUnitInput(ioActionFlags: &flags, inTimeStamp: &timestamp, inBusNumber: 99, inNumberFrames: 480)
        XCTAssertNotEqual(status, noErr, "Rendering from an invalid AudioUnit bus must return a real CoreAudio OSStatus error")
        XCTAssertTrue(
            capture.lines().contains { $0.contains("opening audio unit render error") && $0.contains("\(status)") },
            "AudioUnitRender failure must be logged explicitly instead of swallowed silently"
        )

        _ = audio.stopCapture(session: 1)
        XCTAssertFalse(audio.ensureRunning())
        XCTAssertFalse(session.isActive, "Stopping opening capture must release RTCAudioSession")
    }

    func testAudioUnitPlayoutCallbackWritesWebRTCInt16PCMAndHandlesErrors() {
        let probe = DelegateProbe()
        probe.playoutSamples = [1_234, -5_678, 9_012, -3_456]
        let audio = OpeningVoiceAudio(session: 1, playReadyChime: false)
        XCTAssertTrue(audio.initialize(with: probe))
        XCTAssertTrue(audio.initializePlayout())
        XCTAssertTrue(audio.startPlayout())
        XCTAssertTrue(audio.allowSending(session: 1))

        var flags: AudioUnitRenderActionFlags = []
        var timestamp = AudioTimeStamp()
        XCTAssertEqual(
            audio.handleAudioUnitPlayout(ioActionFlags: &flags, inTimeStamp: &timestamp, inNumberFrames: 4, ioData: nil),
            kAudio_ParamError
        )

        let ok = renderOpeningAudioPlayout(audio, frames: 4, fill: 99)
        XCTAssertEqual(ok.status, noErr)
        XCTAssertFalse(ok.silent)
        XCTAssertEqual(ok.samples, [1_234, -5_678, 9_012, -3_456])

        probe.playoutStatus = -50
        let failed = renderOpeningAudioPlayout(audio, frames: 4, fill: 77)
        XCTAssertEqual(failed.status, -50)
        XCTAssertTrue(failed.silent)
        XCTAssertEqual(failed.samples, [0, 0, 0, 0], "Failed WebRTC playout must zero the output buffer and mark silence")
    }

    @MainActor
    func testOpeningCaptureDeliversChunkedInt16AudioAndLogsDeliveryErrors() throws {
        let capture = VoiceLogCapture("deliver-error")
        let probe = DelegateProbe()
        let audio = OpeningVoiceAudio(session: 1, playReadyChime: false)
        startRecording(audio, with: probe)

        audio.input(try makeMonoPCM16Buffer(frames: 960, value: 4_200), at: AVAudioTime(sampleTime: 0, atRate: 48_000))
        XCTAssertEqual(audio.bufferedFrameCount, 960)
        XCTAssertTrue(probe.sent.isEmpty, "Opening audio must stay buffered until WebRTC handoff")

        XCTAssertTrue(audio.allowSending(session: 1))
        audio.input(try makeMonoPCM16Buffer(frames: 480, value: -2_100), at: AVAudioTime(sampleTime: 960, atRate: 48_000))
        XCTAssertEqual(probe.chunkCounts, [480, 480, 480])
        XCTAssertEqual(probe.deliveredSampleTimes, [0, 480, 960])
        XCTAssertEqual(probe.sent, [Int16](repeating: 4_200, count: 960) + [Int16](repeating: -2_100, count: 480))

        probe.deliveryStatus = -50
        audio.input(try makeMonoPCM16Buffer(frames: 480, value: 1_500), at: AVAudioTime(sampleTime: 1_440, atRate: 48_000))
        XCTAssertTrue(
            capture.lines().contains { $0.contains("opening audio deliverRecordedData error") && $0.contains("-50") },
            "WebRTC deliverRecordedData failure must be logged explicitly"
        )
    }

    @MainActor
    private func assertStoppedCleanly(_ audio: OpeningVoiceAudio, sessionID: Int, session: RTCAudioSession,
                                      message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        _ = audio.stopCapture(session: sessionID)
        XCTAssertNil(audio.activeAudioUnitGeneration, file: file, line: line)
        XCTAssertFalse(audio.ensureRunning(), file: file, line: line)
        XCTAssertFalse(session.isActive, message, file: file, line: line)
    }

    func testRecoveryPolicyEnforcesMonotonicBackgroundGrantAndAllowsForeground() {
        var policy = OpeningAudioRecoveryPolicy(enabled: true)
        for _ in 0..<75 { _ = policy.recordInput(frameCount: 960, maxSample: 0, isStopped: false) }
        func eval(_ trigger: OpeningAudioRecoveryPolicy.RestartTrigger, bg: Bool, now: TimeInterval) -> OpeningAudioRecoveryPolicy.RestartDecision {
            policy.evaluateRestart(trigger: trigger, isStopped: false, isInputMuted: false, inBackground: bg, now: now)
        }

        let allTriggers: [OpeningAudioRecoveryPolicy.RestartTrigger] = [
            .sustainedZeroInput(attempt: 1), .spatialCapabilitiesChanged, .interruptionEnded, .mediaServicesReset, .ensureRunning,
        ]
        for trigger in allTriggers {
            XCTAssertEqual(eval(trigger, bg: true, now: 100.0), .skip(.backgroundGrantExpired),
                           "Background restart for \(trigger.logDescription) must be denied without an active grant")
        }

        let grantToken = UUID()
        policy.setBackgroundGrant(BackgroundRecordingGrant(token: grantToken, deadline: 103.5))
        for (trigger, now, expected) in [
            (.sustainedZeroInput(attempt: 1), 101.5, .restart(attempt: 1, clearZeroBuffer: true)),
            (.spatialCapabilitiesChanged, 102.0, .restart(attempt: 2, clearZeroBuffer: true)),
            (.interruptionEnded, 103.49, .restartLifecycle),
            (.mediaServicesReset, 103.49, .restartLifecycle),
            (.ensureRunning, 103.49, .restartLifecycle),
        ] as [(OpeningAudioRecoveryPolicy.RestartTrigger, TimeInterval, OpeningAudioRecoveryPolicy.RestartDecision)] {
            XCTAssertEqual(eval(trigger, bg: true, now: now), expected)
        }
        for trigger in allTriggers {
            XCTAssertEqual(eval(trigger, bg: true, now: 103.5), .skip(.backgroundGrantExpired),
                           "Expired background grant at exact deadline must deny \(trigger.logDescription)")
        }
        for _ in 0..<200 {
            XCTAssertEqual(policy.recordInput(frameCount: 960, maxSample: 0, isStopped: false), .none,
                           "Expired background grant must suppress repeated zero-input callback dispatches")
        }

        policy.clearBackgroundGrant(token: UUID())
        XCTAssertEqual(policy.backgroundGrant?.token, grantToken)
        policy.clearBackgroundGrant(token: grantToken)
        XCTAssertNil(policy.backgroundGrant)

        policy.noteForeground()
        XCTAssertEqual(eval(.appBecameActive, bg: false, now: 105.0), .restart(attempt: 3, clearZeroBuffer: true))
        XCTAssertEqual(eval(.interruptionEnded, bg: false, now: 105.0), .restartLifecycle)
    }

    func testRecoveryPolicySkipsMutedWithoutRepeatDispatchCapsAtTenAndLatchesFirstNonZero() {
        var policy = OpeningAudioRecoveryPolicy(enabled: true)
        var triggered = 0
        for _ in 0..<75 where policy.recordInput(frameCount: 960, maxSample: 0, isStopped: false) == .requestZeroInputRecovery(attempt: 1) { triggered += 1 }
        XCTAssertEqual(triggered, 1)
        XCTAssertEqual(policy.evaluateRestart(trigger: .sustainedZeroInput(attempt: 1), isStopped: false, isInputMuted: true, inBackground: false, now: 200.0), .skip(.inputMuted))
        for _ in 0..<150 {
            XCTAssertEqual(policy.recordInput(frameCount: 960, maxSample: 0, isStopped: false), .none,
                           "Active input mute must stop repeated main-actor recovery dispatches on every callback")
        }

        policy.setInputMuted(false)
        for _ in 0..<74 { XCTAssertEqual(policy.recordInput(frameCount: 960, maxSample: 0, isStopped: false), .none) }
        XCTAssertEqual(policy.recordInput(frameCount: 960, maxSample: 0, isStopped: false), .requestZeroInputRecovery(attempt: 1))

        func spatial(_ p: inout OpeningAudioRecoveryPolicy, at now: TimeInterval) -> OpeningAudioRecoveryPolicy.RestartDecision {
            p.evaluateRestart(trigger: .spatialCapabilitiesChanged, isStopped: false, isInputMuted: false, inBackground: false, now: now)
        }
        XCTAssertEqual(spatial(&policy, at: 201.0), .restart(attempt: 1, clearZeroBuffer: true))
        XCTAssertEqual(spatial(&policy, at: 201.49), .skip(.spatialThrottled))
        XCTAssertEqual(spatial(&policy, at: 201.5), .restart(attempt: 2, clearZeroBuffer: true))

        var now = 202.0
        for expectedAttempt in 3...10 {
            XCTAssertEqual(spatial(&policy, at: now), .restart(attempt: expectedAttempt, clearZeroBuffer: true))
            now += 1.0
        }
        XCTAssertEqual(spatial(&policy, at: now), .skip(.attemptLimitReached), "Recovery restarts must stop at the concrete cap of 10")

        var latchPolicy = OpeningAudioRecoveryPolicy(enabled: true)
        _ = latchPolicy.recordInput(frameCount: 960, maxSample: 0, isStopped: false)
        XCTAssertEqual(spatial(&latchPolicy, at: 10.0), .restart(attempt: 1, clearZeroBuffer: true))
        XCTAssertEqual(spatial(&latchPolicy, at: 11.0), .restart(attempt: 2, clearZeroBuffer: true))
        XCTAssertEqual(latchPolicy.recordInput(frameCount: 960, maxSample: 1_800, isStopped: false), .recoveredNonZero(attempts: 2))
        XCTAssertTrue(latchPolicy.hasObservedNonZeroInput)
        XCTAssertEqual(latchPolicy.recordInput(frameCount: 960, maxSample: 1_600, isStopped: false), .none)
        for _ in 0..<200 { XCTAssertEqual(latchPolicy.recordInput(frameCount: 960, maxSample: 0, isStopped: false), .none) }
        XCTAssertEqual(spatial(&latchPolicy, at: 20.0), .skip(.alreadyObservedNonZero))
    }

    @MainActor
    func testExpiredBackgroundGrantPreservesRunningAudioUnitAcrossEveryTriggerAndForegroundRecovers() async throws {
        let session = RTCAudioSession.sharedInstance()
        let center = NotificationCenter()
        let clock = LockedClock(500.0)
        var inBackground = true
        var stopUnitOnNextQuery = false
        var simulateSelfRecoveryOnFollowUpQuery = false
        var overrideRunState: OpeningVoiceAudio.AudioUnitRunState?
        let lifecycleEvents = TestEventQueue<OpeningAudioRecoveryPolicy.RestartTrigger>()

        let probe = DelegateProbe()
        let audio = OpeningVoiceAudio(
            session: 1,
            playReadyChime: false,
            zeroInputRecoveryEnabled: true,
            notificationCenter: center,
            uptime: { clock.read() },
            isInputMuted: { false },
            isInBackground: { inBackground },
            queryAudioUnitRunState: { unit in
                if let overrideRunState { return overrideRunState }
                if stopUnitOnNextQuery {
                    stopUnitOnNextQuery = false
                    XCTAssertEqual(AudioOutputUnitStop(unit), noErr, "AudioOutputUnitStop must stop the real VPIO unit")
                    return OpeningVoiceAudio.queryCoreAudioRunState(unit)
                }
                return simulateSelfRecoveryOnFollowUpQuery ? .running : OpeningVoiceAudio.queryCoreAudioRunState(unit)
            },
            onLifecycleHandled: { lifecycleEvents.push($0) }
        )
        startRecording(audio, with: probe, session: 1)
        try audio.startCapture()
        defer { _ = audio.stopCapture(session: 1) }

        let initialGeneration = try XCTUnwrap(audio.activeAudioUnitGeneration)
        XCTAssertTrue(audio.ensureRunning(), "startCapture must leave real VPIO running")
        XCTAssertTrue(session.isActive)
        let firstCallback = await probe.waitForRecordedCallback(after: 0)
        XCTAssertGreaterThan(firstCallback, 0)

        audio.setBackgroundRecordingGrant(BackgroundRecordingGrant(token: UUID(), deadline: 503.5))
        clock.now = 503.6

        let expiredTriggers: [(label: String, name: Notification.Name, userInfo: [AnyHashable: Any]?,
                               expected: OpeningAudioRecoveryPolicy.RestartTrigger, logReason: String)] = [
            ("spatial-expired", AVAudioSession.spatialPlaybackCapabilitiesChangedNotification, nil,
             .spatialCapabilitiesChanged, "spatial playback capabilities changed"),
            ("interruption-expired", AVAudioSession.interruptionNotification,
             [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue],
             .interruptionEnded, "interruption ended"),
            ("reset-expired", AVAudioSession.mediaServicesWereResetNotification, nil,
             .mediaServicesReset, "media services reset"),
        ]
        for entry in expiredTriggers {
            let capture = VoiceLogCapture(entry.label)
            center.post(name: entry.name, object: nil, userInfo: entry.userInfo)
            let handled = await lifecycleEvents.next(timeout: .seconds(5), description: "\(entry.label) completion")
            XCTAssertEqual(handled, entry.expected)
            let logs = capture.lines()
            XCTAssertTrue(
                logs.contains { $0.contains("opening audio skipped VPIO restart for \(entry.logReason): background recording grant expired; keeping existing unit") },
                "\(entry.label) after grant expiry must log its own skip decision"
            )
            XCTAssertFalse(logs.contains { $0.contains("opening audio unit started:") || $0.contains("opening audio unit restarted") })
            XCTAssertEqual(audio.activeAudioUnitGeneration, initialGeneration)
            XCTAssertEqual(probe.inputInterruptedCount, 0)
            XCTAssertEqual(probe.outputInterruptedCount, 0)
            XCTAssertTrue(audio.ensureRunning())
            XCTAssertTrue(session.isActive)
            await assertCallbackAdvances(on: probe)
        }

        // Entry 4a: ensureRunning() sees a genuinely stopped CoreAudio VPIO unit while grant is expired.
        let ensureExpiredCapture = VoiceLogCapture("ensure-expired")
        stopUnitOnNextQuery = true
        simulateSelfRecoveryOnFollowUpQuery = true
        XCTAssertFalse(audio.ensureRunning(),
                       "ensureRunning must return false directly when background grant rejects restart, even if a follow-up query would report running")
        simulateSelfRecoveryOnFollowUpQuery = false
        let ensureExpiredLogs = ensureExpiredCapture.lines()
        XCTAssertTrue(ensureExpiredLogs.contains { $0.contains("opening audio skipped VPIO restart for ensureRunning: background recording grant expired; keeping existing unit") },
                      "ensureRunning after grant expiry must log its own skip decision")
        XCTAssertFalse(ensureExpiredLogs.contains { $0.contains("opening audio unit started:") || $0.contains("opening audio unit restarted") })
        XCTAssertEqual(audio.activeAudioUnitGeneration, initialGeneration, "Expired ensureRunning must preserve the existing AudioUnit generation")
        XCTAssertEqual(probe.inputInterruptedCount, 0)
        XCTAssertEqual(probe.outputInterruptedCount, 0)

        // Entry 4b: moving to foreground allows ensureRunning() to recover the real stopped VPIO unit.
        inBackground = false
        let ensureForegroundCapture = VoiceLogCapture("ensure-foreground")
        XCTAssertTrue(audio.ensureRunning(), "Foreground ensureRunning must restart a stopped VPIO unit and report running")
        let fgEnsureGeneration = try XCTUnwrap(audio.activeAudioUnitGeneration)
        XCTAssertGreaterThan(fgEnsureGeneration, initialGeneration, "Foreground ensureRunning must advance AudioUnit generation")
        let ensureForegroundLogs = ensureForegroundCapture.lines()
        XCTAssertTrue(ensureForegroundLogs.contains { $0.contains("opening audio unit restarted after ensureRunning") })
        XCTAssertTrue(ensureForegroundLogs.contains { $0.contains("opening audio unit started:") })
        XCTAssertEqual(probe.inputInterruptedCount, 1)
        XCTAssertEqual(probe.outputInterruptedCount, 1)
        XCTAssertTrue(session.isActive)
        await assertCallbackAdvances(on: probe)

        // Entry 4c: unknown CoreAudio status (status != noErr) must return false without tearing down the running unit.
        let ensureUnknownCapture = VoiceLogCapture("ensure-unknown")
        overrideRunState = .unknown(kAudioUnitErr_Uninitialized)
        XCTAssertFalse(audio.ensureRunning(), "Unknown CoreAudio run state must return false instead of reporting healthy")
        overrideRunState = nil
        let ensureUnknownLogs = ensureUnknownCapture.lines()
        XCTAssertTrue(ensureUnknownLogs.contains { $0.contains("could not query VPIO state") && $0.contains("\(kAudioUnitErr_Uninitialized)") })
        XCTAssertFalse(ensureUnknownLogs.contains { $0.contains("opening audio unit started:") || $0.contains("opening audio unit restarted") })
        XCTAssertEqual(audio.activeAudioUnitGeneration, fgEnsureGeneration, "Unknown run state must preserve the existing AudioUnit generation")
        XCTAssertEqual(probe.inputInterruptedCount, 1, "Unknown run state must preserve the existing AudioUnit")
        XCTAssertTrue(audio.ensureRunning(), "Existing VPIO unit must still be running after an unknown-state query")
        await assertCallbackAdvances(on: probe)

        // Foreground lifecycle notifications replace the real VPIO unit asynchronously and notify WebRTC.
        var previousGeneration = fgEnsureGeneration
        let foregroundRestarts: [(label: String, name: Notification.Name, userInfo: [AnyHashable: Any]?,
                                  expected: OpeningAudioRecoveryPolicy.RestartTrigger, logReason: String, interrupts: Int)] = [
            ("fg-interruption", AVAudioSession.interruptionNotification,
             [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue],
             .interruptionEnded, "interruption ended", 2),
            ("fg-reset", AVAudioSession.mediaServicesWereResetNotification, nil,
             .mediaServicesReset, "media services reset", 3),
        ]
        for entry in foregroundRestarts {
            let capture = VoiceLogCapture(entry.label)
            center.post(name: entry.name, object: nil, userInfo: entry.userInfo)
            let handled = await lifecycleEvents.next(timeout: .seconds(5), description: "\(entry.label) completion")
            XCTAssertEqual(handled, entry.expected)
            XCTAssertTrue(capture.lines().contains { $0.contains("opening audio unit restarted after \(entry.logReason)") })
            let nextGeneration = try XCTUnwrap(audio.activeAudioUnitGeneration)
            XCTAssertGreaterThan(nextGeneration, previousGeneration)
            previousGeneration = nextGeneration
            XCTAssertEqual(probe.inputInterruptedCount, entry.interrupts)
            XCTAssertTrue(audio.ensureRunning())
            await assertCallbackAdvances(on: probe)
        }

        assertStoppedCleanly(audio, sessionID: 1, session: session,
                             message: "stopCapture must balance all RTCAudioSession activations including real restarts")
    }

    @MainActor
    func testSustainedZeroInputThroughRealVPIOSkipsWhenGrantExpiredAndRecoversInForeground() async throws {
        let session = RTCAudioSession.sharedInstance()
        let center = NotificationCenter()
        let clock = LockedClock(500.0)

        func makeZeroInputAudio(
            sessionID: Int,
            inBackground: Bool,
            zeroOnlyInitial: Bool,
            tracker: GenerationRenderTracker,
            events: TestEventQueue<OpeningAudioRecoveryPolicy.RestartTrigger>
        ) -> OpeningVoiceAudio {
            OpeningVoiceAudio(
                session: sessionID,
                playReadyChime: false,
                zeroInputRecoveryEnabled: true,
                notificationCenter: center,
                uptime: { clock.read() },
                isInputMuted: { false },
                isInBackground: { inBackground },
                renderAudioUnitInput: { unit, generation, flags, timestamp, bus, frames, bufferList in
                    let status = OpeningVoiceAudio.renderCoreAudioInput(unit, flags, timestamp, bus, frames, bufferList)
                    guard status == noErr else { return status }
                    let isInitial = tracker.record(generation)
                    if (!zeroOnlyInitial || isInitial),
                       let data = bufferList.pointee.mBuffers.mData?.assumingMemoryBound(to: Int16.self) {
                        data.update(repeating: 0, count: Int(frames))
                    }
                    return noErr
                },
                onLifecycleHandled: { events.push($0) }
            )
        }

        // Part 1: Sustained zero input with expired background grant skips restart on the original generation.
        let expiredTracker = GenerationRenderTracker()
        let expiredEvents = TestEventQueue<OpeningAudioRecoveryPolicy.RestartTrigger>()
        let expiredProbe = DelegateProbe()
        let expiredAudio = makeZeroInputAudio(sessionID: 1, inBackground: true, zeroOnlyInitial: false, tracker: expiredTracker, events: expiredEvents)
        expiredAudio.setBackgroundRecordingGrant(BackgroundRecordingGrant(token: UUID(), deadline: 503.5))
        clock.now = 503.6
        startRecording(expiredAudio, with: expiredProbe, session: 1)
        let expiredCapture = VoiceLogCapture("sustained-zero-expired")
        try expiredAudio.startCapture()
        defer { _ = expiredAudio.stopCapture(session: 1) }

        let expiredInitialGeneration = try XCTUnwrap(expiredAudio.activeAudioUnitGeneration)
        let expiredEvent = await expiredEvents.next(timeout: .seconds(6), description: "expired sustained zero-input lifecycle completion")
        XCTAssertEqual(expiredEvent, .sustainedZeroInput(attempt: 1))
        let expiredLogs = expiredCapture.lines()
        XCTAssertTrue(expiredLogs.contains { $0.contains("opening audio skipped VPIO restart for sustained zero input (#1): background recording grant expired; keeping existing unit") })
        XCTAssertFalse(expiredLogs.contains { $0.contains("opening audio unit restarted") })
        XCTAssertEqual(expiredAudio.activeAudioUnitGeneration, expiredInitialGeneration)
        XCTAssertEqual(expiredProbe.inputInterruptedCount, 0)
        XCTAssertEqual(expiredProbe.outputInterruptedCount, 0)
        XCTAssertTrue(expiredAudio.ensureRunning())
        await assertCallbackAdvances(on: expiredProbe)
        XCTAssertEqual(expiredTracker.observedGenerations, [expiredInitialGeneration],
                       "Expired sustained zero input must keep rendering on the original AudioUnit generation")

        assertStoppedCleanly(expiredAudio, sessionID: 1, session: session)

        // Part 2: Sustained zero input in foreground clears the stale 72,000-frame prefix and replaces VPIO.
        let recoveryTracker = GenerationRenderTracker()
        let recoveryEvents = TestEventQueue<OpeningAudioRecoveryPolicy.RestartTrigger>()
        let recoveryProbe = DelegateProbe()
        let recoveryAudio = makeZeroInputAudio(sessionID: 2, inBackground: false, zeroOnlyInitial: true, tracker: recoveryTracker, events: recoveryEvents)
        startRecording(recoveryAudio, with: recoveryProbe)
        let recoveryCapture = VoiceLogCapture("sustained-zero-foreground")
        try recoveryAudio.startCapture()
        defer { _ = recoveryAudio.stopCapture(session: 2) }

        let recoveryInitialGeneration = try XCTUnwrap(recoveryAudio.activeAudioUnitGeneration)
        let recoveryEvent = await recoveryEvents.next(timeout: .seconds(6), description: "foreground sustained zero-input lifecycle completion")
        XCTAssertEqual(recoveryEvent, .sustainedZeroInput(attempt: 1))
        let interruptedCount = await recoveryProbe.waitForInputInterrupted(after: 0, timeout: .seconds(5))
        XCTAssertEqual(interruptedCount, 1)
        let recoveredGeneration = try XCTUnwrap(recoveryAudio.activeAudioUnitGeneration)
        XCTAssertGreaterThan(recoveredGeneration, recoveryInitialGeneration,
                             "Foreground sustained zero-input recovery must advance AudioUnit generation")
        XCTAssertTrue(recoveryCapture.lines().contains { $0.contains("opening audio unit restarted after sustained zero input (#1)") },
                      "Sustained zero input from real VPIO in foreground must replace the running audio unit")
        XCTAssertTrue(recoveryAudio.ensureRunning())
        XCTAssertLessThan(recoveryAudio.bufferedFrameCount, 72_000,
                          "Real zero-input recovery while buffering must clear the stale 72,000-frame zero prefix")

        XCTAssertTrue(recoveryAudio.allowSending(session: 2))
        await assertCallbackAdvances(on: recoveryProbe, message: "Replaced VPIO unit must continue delivering real AudioUnitRender callbacks")
        let renderedReplacement = await recoveryTracker.waitForGeneration(greaterThan: recoveryInitialGeneration, timeout: .seconds(5))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(renderedReplacement), recoveredGeneration,
                                    "Real AudioUnitRender callbacks after recovery must come from the new AudioUnit generation")

        assertStoppedCleanly(recoveryAudio, sessionID: 2, session: session,
                             message: "stopCapture must release RTCAudioSession after sustained zero-input restart")
    }

    @MainActor
    func testWaitForLiveInputDeterministicWakeupTimeoutStopAndCancellation() async throws {
        var muted = false
        let sharedSleep = ControllableSleep()
        let stopSleep = ControllableSleep()
        let cancelSleep = ControllableSleep()
        defer { sharedSleep.releaseAll(); stopSleep.releaseAll(); cancelSleep.releaseAll() }

        func makeAudio(_ session: Int, sleep: @escaping @Sendable (Duration) async throws -> Void,
                       inBackground: Bool = false, checkMuted: Bool = false) -> OpeningVoiceAudio {
            OpeningVoiceAudio(session: session, playReadyChime: false, zeroInputRecoveryEnabled: true,
                              sleep: sleep, isInputMuted: { checkMuted ? muted : false }, isInBackground: { inBackground })
        }

        let audio = makeAudio(1, sleep: { try await sharedSleep.sleep($0) }, checkMuted: true)
        muted = true
        let mutedResult = await audio.waitForLiveInput(timeout: .seconds(60))
        XCTAssertEqual(mutedResult, .skippedMuted)
        muted = false

        let (wait1, wait2) = (audio.startLiveInputWait(), audio.startLiveInputWait())
        audio.input(try makeMonoPCM16Buffer(frames: 480, value: 2_400), at: AVAudioTime(sampleTime: 0, atRate: 48_000))
        let wait1Result = await audio.awaitLiveInputWait(wait1, timeout: .seconds(60))
        let wait2Result = await audio.awaitLiveInputWait(wait2, timeout: .seconds(60))
        XCTAssertEqual([wait1Result, wait2Result], [.live, .live])

        let alreadyLive = await audio.waitForLiveInput(timeout: .seconds(60))
        XCTAssertEqual(alreadyLive, .live)
        let cancelledTask = Task { @MainActor in withUnsafeCurrentTask { $0?.cancel() }; return await audio.waitForLiveInput(timeout: .seconds(60)) }
        let cancelledResult = await awaitTask(cancelledTask, timeout: .seconds(5), description: "already-cancelled fast path")
        XCTAssertEqual(cancelledResult, .cancelled, "Cancelled task must report .cancelled instead of conflating with .live")

        let timedOutResult = await makeAudio(2, sleep: { _ in }, inBackground: true).waitForLiveInput(timeout: .seconds(8))
        XCTAssertEqual(timedOutResult, .timedOut)

        let stoppedAudio = makeAudio(3, sleep: { try await stopSleep.sleep($0) })
        let stopWait = stoppedAudio.startLiveInputWait()
        _ = stoppedAudio.stopCapture(session: 3)
        let stoppedResult = await stoppedAudio.awaitLiveInputWait(stopWait, timeout: .seconds(60))
        XCTAssertEqual(stoppedResult, .stopped, "stopCapture must wake waiters immediately with .stopped")

        let cancelAudio = makeAudio(4, sleep: { try await cancelSleep.sleep($0) })
        let cancelWait = cancelAudio.startLiveInputWait()
        let inFlightTask = Task { @MainActor in await cancelAudio.awaitLiveInputWait(cancelWait, timeout: .seconds(60)) }
        let sleepStarted = await cancelSleep.waitForSleepStarted(timeout: .seconds(5), description: "timeout sleep entry")
        XCTAssertTrue(sleepStarted)
        inFlightTask.cancel()
        let inFlightResult = await awaitTask(inFlightTask, timeout: .seconds(5), description: "in-flight live input wait cancellation")
        XCTAssertEqual(inFlightResult, .cancelled)
        let sleepCancelled = await cancelSleep.waitForSleepCancelled(timeout: .seconds(5), description: "timeout task cancellation")
        XCTAssertTrue(sleepCancelled, "Cancelling an in-flight wait must cancel its companion timeout task")
    }
}

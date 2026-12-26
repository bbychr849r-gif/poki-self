import AVFoundation
import Foundation
import Observation
import Speech

/// 语音唤醒（振华分身 4013）：Poki 在前台时一直听着，本机转写里出现「振华」就交给上层进入实时对话。
///
/// - 只听本机：`requiresOnDeviceRecognition`，音频不出手机；中文（zh-CN）识别器不支持本机时不听。
/// - `SFSpeechRecognizer` 一段会话约一分钟就到期，到 50 秒主动换一段；出错、被打断（来电/耳机）、
///   音频图变化后自己接回来。
/// - 什么时候该听由 `WakeWordMonitor` 定（前台、没有语音/对话在跑、开关打开）。命中后先停听、让出
///   麦克风与音频会话，再回调 `onWake`，由根视图走和点开 Talk 一样的入口。

enum WakeWordSettings {
    /// 设置页的「语音唤醒」开关；`voice.` 前缀，SettingsVault 一并备份。
    static let enabledKey = "voice.wake.enabled"
    /// 提示词：`SpeechContextHints.phrases` 已含「振华」，这里补上常用叫法。
    static let phrases = ["振华分身", "振华", "振华在吗", "嘿振华"]

    /// 默认开：没有写过这个 key 也算开。
    static var isEnabled: Bool { isEnabled(in: .live) }

    static func isEnabled(in storage: PokiStorage = .live) -> Bool {
        storage.defaults.object(forKey: enabledKey) as? Bool ?? true
    }

    static func setEnabled(_ enabled: Bool, in storage: PokiStorage = .live) {
        storage.defaults.set(enabled, forKey: enabledKey)
        if storage.defaults === UserDefaults.standard {
            SettingsVault.save()
        }
    }

    /// 去掉标点与空白后判断有没有「振华」（转写会把「振 华」拆开，或带逗号）；繁体「華」一并认。
    nonisolated static func isWakePhrase(_ text: String) -> Bool {
        var compact = ""
        for scalar in text.unicodeScalars where CharacterSet.alphanumerics.contains(scalar) {
            compact.unicodeScalars.append(scalar)
        }
        return compact.replacingOccurrences(of: "振華", with: "振华").contains("振华")
    }
}

/// 音频 tap 在音频线程上跑、识别请求在主线程上换：用一个锁把「当前这一段请求」交给 tap。
private final class WakeWordAudioBox: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?

    func swap(_ request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        self.request = request
        lock.unlock()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let current = request
        lock.unlock()
        current?.append(buffer)
    }
}

@MainActor
final class WakeWordListener {
    /// 命中唤醒词时回调（主线程）。回调前监听已停、麦克风已让出。
    var onWake: (() -> Void)?

    /// 还在听（含换识别会话、重建音频图的间隙）。false = 完全停掉。
    private(set) var isActive = false

    private static let sessionLifetime: TimeInterval = 50
    private static let rebuildQuietPeriod: TimeInterval = 1.0

    private let recognizer: SFSpeechRecognizer? = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private let box = WakeWordAudioBox()
    private var engine: AVAudioEngine?
    private var tapInstalled = false
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var sessionWatch: Task<Void, Never>?
    private var restartTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var generation: UInt64 = 0
    private var failures = 0
    private var recognitionFailures = 0
    private var lastTeardown = Date.distantPast
    private var loggedUnavailable = false

    // MARK: - 开关

    func start() {
        guard !isActive else { return }
        isActive = true
        failures = 0
        recognitionFailures = 0
        installObservers()
        startCapture()
    }

    func stop() {
        guard isActive else { return }
        isActive = false
        restartTask?.cancel()
        restartTask = nil
        teardownCapture()
        removeObservers()
        deactivateSession()
        AppLog.shared.add("voice", "wake word listening off")
    }

    // MARK: - 采集

    private func configureSession() throws {
        let session = AVAudioSession.sharedInstance()
        // 只占输入：mixWithOthers 不打断用户正在听的音乐/播客；不带 HFP，耳机在耳朵里走 A2DP，音质不掉。
        try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers])
        do {
            try session.setPreferredIOBufferDuration(0.02)
        } catch {
            // 只是偏好，设不上不影响听。
        }
        try session.setActive(true)
    }

    private func deactivateSession() {
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            AppLog.shared.add("voice", "wake word deactivate: \((error as NSError).code)")
        }
        lastTeardown = Date()
    }

    private func startCapture() {
        guard isActive else { return }
        do {
            try configureSession()
            let engine = AVAudioEngine()
            self.engine = engine
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw NSError(domain: "PokiWakeWord", code: 1, userInfo: [NSLocalizedDescriptionKey: "input format unavailable"])
            }
            box.swap(nil)
            input.installTap(onBus: 0, bufferSize: 2048, format: format) { [box] buffer, _ in
                box.append(buffer)
            }
            tapInstalled = true
            engine.prepare()
            try engine.start()
            failures = 0
            AppLog.shared.add("voice", "wake word listening (\(Int(format.sampleRate)) Hz, \(format.channelCount) ch)")
            beginRecognition()
        } catch {
            failures += 1
            if failures <= 2 {
                AppLog.shared.add("voice", "wake word capture failed: \((error as NSError).domain) \((error as NSError).code) \((error as NSError).localizedDescription)")
            }
            teardownCapture()
            scheduleRestart(after: min(30, 2 * Double(failures)), rebuildCapture: true)
        }
    }

    private func teardownCapture() {
        sessionWatch?.cancel()
        sessionWatch = nil
        restartTask?.cancel()
        restartTask = nil
        generation &+= 1
        if let engine {
            if tapInstalled { engine.inputNode.removeTap(onBus: 0) }
            if engine.isRunning { engine.stop() }
        }
        tapInstalled = false
        engine = nil
        lastTeardown = Date()
        box.swap(nil)
        task?.cancel()
        task = nil
        request = nil
    }

    // MARK: - 识别

    private func beginRecognition() {
        guard isActive else { return }
        generation &+= 1
        let current = generation
        sessionWatch?.cancel()
        sessionWatch = nil
        task?.cancel()
        task = nil
        request = nil
        box.swap(nil)

        guard let recognizer, recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            if !loggedUnavailable {
                loggedUnavailable = true
                AppLog.shared.add("voice", "wake word: on-device zh-CN speech recognition unavailable")
            }
            teardownCapture()
            scheduleRestart(after: 30, rebuildCapture: true)
            return
        }

        var phrases = SpeechContextHints.phrases
        for phrase in WakeWordSettings.phrases where !phrases.contains(phrase) { phrases.append(phrase) }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        // 严格本机识别：绝不把音频交给 Apple 的服务器。
        request.requiresOnDeviceRecognition = true
        request.contextualStrings = phrases
        self.request = request
        box.swap(request)
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor [weak self] in
                self?.handleRecognition(generation: current, text: text, isFinal: isFinal, failed: failed)
            }
        }
        // 一段识别到 50 秒主动换掉，不等系统的上限把它断掉。
        sessionWatch = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.sessionLifetime))
            guard !Task.isCancelled, let self, self.isActive, self.generation == current else { return }
            self.beginRecognition()
        }
    }

    private func handleRecognition(generation current: UInt64, text: String?, isFinal: Bool, failed: Bool) {
        guard isActive, current == generation else { return }
        if let text, WakeWordSettings.isWakePhrase(text) {
            AppLog.shared.add("voice", "wake word heard")
            stop()
            onWake?()
            return
        }
        guard isFinal || failed else { return }
        if let text, !text.isEmpty {
            recognitionFailures = 0
        } else {
            recognitionFailures += 1
        }
        // 一段说完 / 被系统结束 / 出错：换一段接着听；连续失败就把间隔拉开，别空转。
        scheduleRestart(after: min(5, 0.3 * Double(recognitionFailures)), rebuildCapture: false)
    }

    /// 稍后接着听。`rebuildCapture` 时连音频图一起重建（打断、耳机插拔、音频图变化之后）。
    private func scheduleRestart(after delay: TimeInterval, rebuildCapture: Bool) {
        guard isActive else { return }
        restartTask?.cancel()
        restartTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, let self, self.isActive else { return }
            if rebuildCapture || self.engine?.isRunning != true {
                self.teardownCapture()
                self.startCapture()
            } else {
                self.beginRecognition()
            }
        }
    }

    // MARK: - 打断 / 音频图变化

    private func installObservers() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        // 来电、闹钟、Siri 等打断：结束就接回来。
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let rawOptions = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleInterruption(
                    type: rawType.flatMap(AVAudioSession.InterruptionType.init(rawValue:)),
                    options: rawOptions.map { AVAudioSession.InterruptionOptions(rawValue: $0) } ?? []
                )
            }
        })
        // 耳机插拔、采样率变化：音频图要重建。
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleConfigurationChange() }
        })
        // 媒体服务被系统重置：全部重来。
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleMediaServicesReset() }
        })
    }

    private func removeObservers() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }

    private func handleInterruption(type: AVAudioSession.InterruptionType?, options: AVAudioSession.InterruptionOptions) {
        guard isActive, let type else { return }
        switch type {
        case .began:
            AppLog.shared.add("voice", "wake word interrupted")
            teardownCapture()
            // 有的打断（Siri 等）不发 ended：几秒后自己试着重来；通话进行中会失败并退避。
            scheduleRestart(after: 5, rebuildCapture: true)
        case .ended:
            AppLog.shared.add("voice", "wake word resuming after interruption")
            scheduleRestart(after: options.contains(.shouldResume) ? 0.4 : 1.2, rebuildCapture: true)
        @unknown default:
            scheduleRestart(after: 1.0, rebuildCapture: true)
        }
    }

    private func handleConfigurationChange() {
        guard isActive, let engine else { return }
        // 自己 teardown/重建后系统还会补发通知：静默期内且引擎还在跑就当它是回声，忽略；
        // 真的变化（引擎已经被停掉，或过了静默期）才重建。
        if Date().timeIntervalSince(lastTeardown) <= Self.rebuildQuietPeriod, engine.isRunning { return }
        AppLog.shared.add("voice", "wake word audio graph changed; rebuilding")
        scheduleRestart(after: 0.3, rebuildCapture: true)
    }

    private func handleMediaServicesReset() {
        guard isActive else { return }
        AppLog.shared.add("voice", "wake word: media services reset; rebuilding")
        scheduleRestart(after: 0.5, rebuildCapture: true)
    }
}

/// 唤醒策略：开关 + 前台/空闲条件 + 让麦克风给别人（输入框听写）。
@MainActor
@Observable
final class WakeWordMonitor {
    static let shared = WakeWordMonitor()

    /// App 刚回前台、语音对话刚结束：稍等再听，免得把收尾的声音听回来。
    static let startDelay: TimeInterval = 1.5

    /// 设置页的「语音唤醒」开关，默认开。
    var enabled: Bool = WakeWordSettings.isEnabled() {
        didSet {
            guard enabled != oldValue else { return }
            WakeWordSettings.setEnabled(enabled)
            reconcile()
        }
    }

    /// 正在听（给界面看的）。
    private(set) var isListening = false

    /// 命中唤醒词时的回调，由根视图装进来（等同点开 Talk）。
    @ObservationIgnored var onWake: (() -> Void)?

    /// 监听真的起来/停掉时通知：根视图接 `model.background.pauseAudio()/resumeAudio()`，跟输入框听写一样
    /// 让出静音保活（不然那条 `.playback` 的静音引擎会跟这里的录音抢音频会话）。
    @ObservationIgnored var onListeningChange: (@MainActor (Bool) -> Void)?

    private let listener = WakeWordListener()
    private var wants = false
    private var holds: Set<String> = []
    private var pending: Task<Void, Never>?
    private var holdWatch: Task<Void, Never>?
    /// 我们这边让出了静音保活（根视图的 `onListeningChange` 已经收到过一次"暂停"）。
    private var ownsBackgroundPause = false

    init() {
        listener.onWake = { [weak self] in self?.wakeHeard() }
    }

    /// 根视图每次判断完「现在该不该听」都报进来（前台 + 没有语音/对话在跑）。
    func setShouldListen(_ should: Bool) {
        if !should { holds.remove("wake") }
        wants = should
        reconcile()
    }

    /// 别的麦克风用途（输入框听写）临时让出去；同一个 reason 重复调用没事。
    func hold(_ reason: String) {
        guard holds.insert(reason).inserted else { return }
        reconcile()
    }

    func release(_ reason: String) {
        guard holds.remove(reason) != nil else { return }
        reconcile()
    }

    private var wanted: Bool { enabled && wants && holds.isEmpty }

    private func wakeHeard() {
        // 命中后等上层把语音对话挂起来（voice.isOn 变 true → should=false）；两层兜底：
        // 3 秒内没挂起来（比如没有可用的实时语音）就把让位收回，接着听。
        holds.insert("wake")
        endListening(resumeBackground: true)
        onWake?()
        holdWatch?.cancel()
        holdWatch = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            guard self.holds.remove("wake") != nil else { return }
            self.reconcile()
        }
    }

    private func beginListening() {
        isListening = true
        guard !ownsBackgroundPause else { return }
        ownsBackgroundPause = true
        onListeningChange?(true)
    }

    /// `resumeBackground` 为 false：外部让位（输入框听写自己 pause 了静音保活，也由它自己 resume，
    /// 所以这里只交回让位权、不替它恢复）。
    private func endListening(resumeBackground: Bool) {
        isListening = false
        guard ownsBackgroundPause else { return }
        ownsBackgroundPause = false
        if resumeBackground { onListeningChange?(false) }
    }

    private func reconcile() {
        pending?.cancel()
        pending = nil
        guard wanted else {
            // 先停引擎、还回音频会话，再看要不要恢复静音保活。
            listener.stop()
            endListening(resumeBackground: !holds.contains { $0 != "wake" })
            return
        }
        if listener.isActive {
            beginListening()
            return
        }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.startDelay))
            guard !Task.isCancelled, let self, self.wanted else { return }
            await self.startIfPermitted()
        }
    }

    private func startIfPermitted() async {
        if AVAudioApplication.shared.recordPermission == .undetermined {
            _ = await AVAudioApplication.requestRecordPermission()
        }
        guard wanted, !Task.isCancelled else { return }
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            _ = await OpeningSpeech.requestSpeechAuthorization()
        }
        guard wanted, !Task.isCancelled else { return }
        guard AVAudioApplication.shared.recordPermission == .granted,
              SFSpeechRecognizer.authorizationStatus() == .authorized else {
            AppLog.shared.add("voice", "wake word: microphone or speech permission not granted")
            return
        }
        beginListening()
        listener.start()
    }
}

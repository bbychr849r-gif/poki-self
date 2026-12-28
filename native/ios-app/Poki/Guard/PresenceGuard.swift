// 振华分身 4019 · 守机（Presence Guard）
//
// 主上要的：手机只许本人用。前台每 30 秒看一眼镜头前——没人，或不是记录的那张脸，就锁住界面，
// 要「看面容解锁」（Face ID）才回来。
//
// 借鉴（设计，不拷代码）：
//   - appoly/VisionLock：Face ID 认证一次，之后靠前置镜头持续确认「在不在」。
//   - mladjan/PrivacyScreen：前摄 VGA + Vision 人脸检测，.leftMirrored 方向，一次一帧。
//   - ahmadraza100/continuousauth-edge：不是一次对错，而是「连续两次才判定」。
//   - john-comptonemail-com/malinois：只做检测与报警，不假装自己比系统的锁更硬。
//
// 边界（写清楚，免得误会）：人脸特征比对只是「报警线索」，不是安全级——能被人脸照片糊过去。
// 真正放行「解锁」的永远是 Face ID。

import AVFoundation
import AudioToolbox
import CoreMedia
import LocalAuthentication
import Observation
import SwiftUI
import UIKit
import Vision

// MARK: - 设置与样本

enum PresenceGuardStore {
    static let enabledKey = "guard.presence.enabled"
    static let printKey = "guard.presence.faceprint"
    static let thresholdKey = "guard.presence.threshold"

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    static func setEnabled(_ on: Bool) { UserDefaults.standard.set(on, forKey: enabledKey) }

    static func savePrint(_ v: [Float]) {
        UserDefaults.standard.set(v.withUnsafeBufferPointer { Data(buffer: $0) }, forKey: printKey)
    }

    static func loadPrint() -> [Float]? {
        guard let d = UserDefaults.standard.data(forKey: printKey), !d.isEmpty, d.count % 4 == 0 else { return nil }
        return d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    static func saveThreshold(_ v: Float) { UserDefaults.standard.set(Double(v), forKey: thresholdKey) }

    static let sensitivityKey = "guard.presence.sensitivity"

    /// 三档：宽松 0.72 · 标准 0.60 · 严格 0.45
    static func threshold() -> Float {
        let v = UserDefaults.standard.double(forKey: thresholdKey)
        if v > 0 { return Float(v) }
        switch UserDefaults.standard.string(forKey: sensitivityKey) {
        case "loose": return 0.72
        case "strict": return 0.45
        default: return 0.60
        }
    }

    static func setSensitivity(_ s: String) {
        UserDefaults.standard.set(s, forKey: sensitivityKey)
        UserDefaults.standard.removeObject(forKey: thresholdKey)
    }
}

// MARK: - 扫一眼（前置摄像头，约 1 秒）

final class FaceScan: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    struct Outcome {
        var usable = false      // 相机起来了、拿到了帧
        var faces = 0
        var faceArea: Float = 0
        var vector: [Float]?    // 最大那张脸的特征向量
    }

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "poki.guard.facescan")
    private var continuation: CheckedContinuation<Outcome, Never>?
    private var outcome = Outcome()
    private var frames = 0
    private var finished = false

    /// 开前摄，取到第 2、3 帧就分析，最多等 `timeout` 秒。相机不可用/没权限 → usable=false。
    static func once(timeout: Double = 2.5) async -> Outcome {
        await withCheckedContinuation { (cont: CheckedContinuation<Outcome, Never>) in
            let scan = FaceScan()
            scan.begin(cont, timeout: timeout)
        }
    }

    private func begin(_ cont: CheckedContinuation<Outcome, Never>, timeout: Double) {
        continuation = cont
        queue.async { [self] in configure() }
        queue.asyncAfter(deadline: .now() + timeout) { [self] in finish() }
    }

    private func configure() {
        session.beginConfiguration()
        session.sessionPreset = .vga640x480
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            session.commitConfiguration()
            finish()
            return
        }
        session.addInput(input)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            finish()
            return
        }
        session.addOutput(output)
        session.commitConfiguration()
        outcome.usable = true
        session.startRunning()
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        if frames == 0 { outcome.usable = false }
        if session.isRunning { session.stopRunning() }
        let out = outcome
        let cont = continuation
        continuation = nil
        DispatchQueue.main.async { cont?.resume(returning: out) }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !finished else { return }
        frames += 1
        if frames < 2 { return }        // 第 1 帧常偏暗，跳过
        analyze(sampleBuffer)
        if frames >= 3 { finish() }
    }

    private func analyze(_ sampleBuffer: CMSampleBuffer) {
        guard let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let faces = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixel, orientation: .leftMirrored, options: [:])
        do { try handler.perform([faces]) } catch { return }
        let obs = (faces.results ?? []).sorted {
            $0.boundingBox.width * $0.boundingBox.height > $1.boundingBox.width * $1.boundingBox.height
        }
        outcome.faces = obs.count
        guard let primary = obs.first else { return }
        let bb = primary.boundingBox
        outcome.faceArea = Float(bb.width * bb.height)

        // 脸框外扩一圈算图象特征（Vision 只认整图特征，脸要当 ROI 给它）
        let fp = VNGenerateImageFeaturePrintRequest()
        let padW = bb.width * 0.35
        let padH = bb.height * 0.35
        let roi = CGRect(x: bb.minX - padW, y: bb.minY - padH, width: bb.width + padW * 2, height: bb.height + padH * 2)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        fp.regionOfInterest = roi
        let h2 = VNImageRequestHandler(cvPixelBuffer: pixel, orientation: .leftMirrored, options: [:])
        do { try h2.perform([fp]) } catch { return }
        if let print = fp.results?.first {
            let v = FaceScan.vector(print)
            if !v.isEmpty { outcome.vector = v }
        }
    }

    static func vector(_ p: VNFeaturePrintObservation) -> [Float] {
        let n = p.elementCount
        let data = p.data
        guard n > 0, data.count == n * MemoryLayout<Float>.size else { return [] }
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    /// 欧氏距离：越小越像。0.55 阈值起，实测后再调（设置页显示每次的距离）。
    static func distance(_ a: [Float], _ b: [Float]) -> Float? {
        guard a.count == b.count, !a.isEmpty else { return nil }
        var sum: Float = 0
        for i in 0..<a.count {
            let d = a[i] - b[i]
            sum += d * d
        }
        return sqrt(sum)
    }
}

// MARK: - 引擎

@MainActor
@Observable
final class PresenceGuard {
    static let shared = PresenceGuard()

    enum State: Equatable {
        case off
        case watching
        case locked(String)
    }

    private(set) var enabled: Bool = PresenceGuardStore.isEnabled
    private(set) var state: State = .off
    private(set) var enrolled: Bool = PresenceGuardStore.loadPrint() != nil
    private(set) var lastScanAt: Date?
    private(set) var lastDistance: Float?
    private(set) var lastFaces: Int = 0
    private(set) var lastNote: String = ""
    private(set) var lastTest: String = ""

    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var misses = 0
    @ObservationIgnored private var strangers = 0
    @ObservationIgnored private var enrolling = false

    var stateText: String {
        switch state {
        case .off: return enabled ? "已开" : "关"
        case .watching: return "守护中"
        case .locked(let why): return "已锁定（\(why)）"
        }
    }

    // MARK: 开关

    func setEnabled(_ on: Bool) {
        if !on {
            PresenceGuardStore.setEnabled(false)
            enabled = false
            stop()
            state = .off
            lastNote = "已关"
            return
        }
        PresenceGuardStore.setEnabled(true)
        enabled = true
        if case .off = state { state = .watching }
        start()
        Task { await enrollIfNeeded() }
    }

    /// 开的时候：先请求相机权限 → 扫一张脸记下来（「记录的那张脸」）。
    private func enrollIfNeeded() async {
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
        }
        enrolling = true
        defer { enrolling = false }
        let oc = await FaceScan.once()
        guard oc.usable else {
            lastNote = "相机没起来（没权限？）— 先只做「在不在」，没有「是不是你」"
            return
        }
        if let v = oc.vector, !v.isEmpty {
            PresenceGuardStore.savePrint(v)
            enrolled = true
            lastNote = "已记下你的脸（第 \(oc.faces) 张脸，面积 \(String(format: "%.2f", oc.faceArea))）"
        } else {
            lastNote = oc.faces == 0 ? "没看到脸——把手机对着自己，下次自动再录" : "没能记下脸"
        }
    }

    // MARK: 节拍

    func sceneChanged(_ phase: ScenePhase) {
        if phase == .active, enabled { start() }
    }

    private func start() {
        guard enabled, loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func stop() {
        loop?.cancel()
        loop = nil
    }

    private func tick() async {
        guard enabled, !enrolling else { return }
        guard UIApplication.shared.applicationState == .active else { return }
        if case .locked = state { return }
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }

        let oc = await FaceScan.once()
        guard oc.usable else { return }
        lastScanAt = Date()
        lastFaces = oc.faces

        if oc.faces == 0 {
            // 一次没看到脸（低头、转过脸）不算；4 秒后再看一眼还没有 → 锁
            try? await Task.sleep(for: .seconds(4))
            guard UIApplication.shared.applicationState == .active else { return }
            let again = await FaceScan.once()
            if again.usable && again.faces == 0 { lock("没看到人") }
            return
        }
        misses = 0
        if oc.faces >= 2 { lastNote = "屏幕前不止一张脸" }

        guard let v = oc.vector, !v.isEmpty, let base = PresenceGuardStore.loadPrint(),
              let d = FaceScan.distance(v, base) else { return }
        lastDistance = d
        if d > PresenceGuardStore.threshold() {
            strangers += 1
            if strangers >= 2 { lock("不是那张脸") } else { lastNote = "这张脸对不上（第 1 次）" }
        } else {
            strangers = 0
            if lastNote.hasPrefix("这张脸对不上") { lastNote = "是本人" }
        }
    }

    private func lock(_ why: String) {
        state = .locked(why)
        lastNote = "已锁定：\(why)"
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        AudioServicesPlaySystemSound(1005)
        AppLog.shared.add("guard", "PresenceGuard locked: \(why)")
    }

    /// 设置页「现在测一次」：当场扫一次，把脸数/距离/判定亮出来，方便标定阈值。
    func scanNow() async {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            lastTest = "还没相机权限——把上面的开关关一下再开"
            return
        }
        lastTest = "扫…"
        let oc = await FaceScan.once()
        lastScanAt = Date()
        lastFaces = oc.faces
        guard oc.usable else { lastTest = "相机没起来"; return }
        if oc.faces == 0 { lastTest = "没看到脸"; return }
        guard let v = oc.vector, !v.isEmpty, let base = PresenceGuardStore.loadPrint(),
              let d = FaceScan.distance(v, base) else {
            lastTest = "看到 \(oc.faces) 张脸（还没录你的脸）"
            return
        }
        lastDistance = d
        let th = PresenceGuardStore.threshold()
        lastTest = String(format: "脸 %d 张 · 距离 %.2f / 阈值 %.2f → %@", oc.faces, d, th, d <= th ? "本人" : "对不上")
    }

    func unlockWithFaceID() async {
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) else {
            lastNote = "这台手机没设面容/触控—先设密码"
            return
        }
        do {
            let ok = try await ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "解锁振华分身")
            if ok {
                state = .watching
                misses = 0
                strangers = 0
                lastNote = "已解锁"
            }
        } catch {
            lastNote = "面容没通过"
        }
    }
}

// MARK: - 界面：上锁遮罩

struct PresenceGuardOverlay: View {
    var body: some View {
        if case .locked(let why) = PresenceGuard.shared.state {
            ZStack {
                Color.black.opacity(0.6).ignoresSafeArea()
                VStack(spacing: 14) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(.white)
                    Text("守机 · 已锁定")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                    Text(why)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.85))
                    Button("看面容解锁") {
                        Task { await PresenceGuard.shared.unlockWithFaceID() }
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 6)
                }
                .padding(28)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
        }
    }
}

// MARK: - 界面：设置页一行

struct PresenceGuardSettingsSection: View {
    @State private var sensitivity: String = UserDefaults.standard.string(forKey: PresenceGuardStore.sensitivityKey) ?? "normal"

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { PresenceGuard.shared.enabled },
                                set: { PresenceGuard.shared.setEnabled($0) })) {
                Label("守机 · 30 秒巡检", systemImage: "shield.lefthalf.filled")
            }
            LabeledContent("状态", value: PresenceGuard.shared.stateText)
            Picker("灵敏度", selection: $sensitivity) {
                Text("宽松").tag("loose")
                Text("标准").tag("normal")
                Text("严格").tag("strict")
            }
            .onChange(of: sensitivity) { _, v in PresenceGuardStore.setSensitivity(v) }
            Button("现在测一次") { Task { await PresenceGuard.shared.scanNow() } }
            if let d = PresenceGuard.shared.lastDistance {
                LabeledContent("与记录那张脸的距离", value: String(format: "%.2f / 阈值 %.2f", d, PresenceGuardStore.threshold()))
            }
            if !PresenceGuard.shared.lastTest.isEmpty {
                Text(PresenceGuard.shared.lastTest).font(.footnote).foregroundStyle(.secondary)
            }
            if !PresenceGuard.shared.lastNote.isEmpty {
                Text(PresenceGuard.shared.lastNote).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Group { Text("守机") }.settingsHeader()
        } footer: {
            Group {
                Text("开着时：前台每 30 秒看一次镜头前。没看到人，或不是记录的那张脸，就锁住界面——要点「看面容解锁」才回来。都是本机算，不上传。")
            }
            .settingsFooter()
        }
    }
}

import Foundation
import SwiftUI
import FluidAudio

/// 4025 声纹门 · 只听主上的声音。
/// 声纹 = FluidAudio 的 CAM++ 声纹嵌入（192 维，CoreML 本机算，不上传）。
/// 极速语音（说一句）每句先验声纹：不像就丢掉不执行；还没录过声纹时，把第一句录成声纹。
@MainActor
final class OwnerVoiceGate {
    static let shared = OwnerVoiceGate()

    /// 判为「同一个人」的余弦阈值（CAM++ 同人一般 0.5 以上，异人 0.3 以下；先取 0.45，按日志再调）。
    static let threshold: Float = 0.45

    private let defaults = UserDefaults.standard
    private static let enabledKey = "voice.gate.enabled"
    private static let printKey = "voice.gate.voiceprint"

    private var embedder: CampPlusEmbedder?
    private var loadTask: Task<CampPlusEmbedder?, Never>?

    var isEnabled: Bool {
        get { defaults.bool(forKey: Self.enabledKey) }
        set { defaults.set(newValue, forKey: Self.enabledKey) }
    }

    /// 192 维声纹（L2 归一化）。nil = 还没录。
    var voiceprint: [Float]? {
        get {
            guard let data = defaults.data(forKey: Self.printKey),
                  data.count == CampPlusEmbedder.embeddingDim * MemoryLayout<Float>.size else { return nil }
            return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }
        set {
            if let v = newValue {
                let data = v.withUnsafeBufferPointer { Data(buffer: $0) }
                defaults.set(data, forKey: Self.printKey)
            } else {
                defaults.removeObject(forKey: Self.printKey)
            }
        }
    }

    /// 16 kHz mono Int16 PCM -> [-1, 1] Float 采样
    nonisolated static func floats(fromPCM16 pcm: Data) -> [Float] {
        let n = pcm.count / MemoryLayout<Int16>.size
        guard n > 0 else { return [] }
        var out = [Float](repeating: 0, count: n)
        pcm.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: Int16.self)
            for i in 0..<n { out[i] = Float(p[i]) / 32768.0 }
        }
        return out
    }

    private func embedderIfReady() async -> CampPlusEmbedder? {
        if let embedder { return embedder }
        if let loadTask { return await loadTask.value }
        let task = Task<CampPlusEmbedder?, Never> {
            do { return try await CampPlusEmbedder.load() } catch { return nil }
        }
        loadTask = task
        let loaded = await task.value
        embedder = loaded
        loadTask = nil
        return loaded
    }

    func embedding(samples: [Float]) async -> [Float]? {
        guard samples.count >= 8_000, let e = await embedderIfReady() else { return nil }
        return try? await e.embed(audio: samples)
    }

    /// 与声纹的余弦相似度。nil = 模型还没就绪 / 还没录声纹（此时调用方放行，不拦）。
    func similarity(ofPCM16 pcm: Data) async -> Float? {
        guard let ref = voiceprint else { return nil }
        guard let emb = await embedding(samples: Self.floats(fromPCM16: pcm)) else { return nil }
        return CampPlusEmbedder.cosine(emb, ref)
    }

    /// 把这一句录成声纹。至少 1 秒有效采样。
    @discardableResult
    func enroll(pcm16: Data) async -> Bool {
        guard let emb = await embedding(samples: Self.floats(fromPCM16: pcm16)) else { return false }
        voiceprint = emb
        return true
    }

    func clearVoiceprint() { voiceprint = nil }
}

/// 设置页那一段（放在「安全与访问」下、守机之后）。
struct OwnerVoiceGateSettingsSection: View {
    @State private var tick = 0

    var body: some View {
        let _ = tick
        Section {
            Toggle(isOn: Binding(get: { OwnerVoiceGate.shared.isEnabled },
                                set: { OwnerVoiceGate.shared.isEnabled = $0; tick += 1 })) {
                Label("声纹 · 只听我的声音", systemImage: "waveform.badge.mic")
            }
            LabeledContent("声纹", value: OwnerVoiceGate.shared.voiceprint == nil ? "未录入（下次说话自动录）" : "已录入")
            if OwnerVoiceGate.shared.voiceprint != nil {
                Button("清除声纹，重新录入") {
                    OwnerVoiceGate.shared.clearVoiceprint()
                    tick += 1
                }
            }
        } header: {
            Group { Text("声纹") }.settingsHeader()
        } footer: {
            Group {
                Text("开着时：说一句（快）的每一句先比对声纹，不像你的声音（旁边人说话、电视）直接丢掉不执行。本机算，不上传。开着后头一句会当作你的声纹记下来。")
            }
            .settingsFooter()
        }
    }
}

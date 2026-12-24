import Foundation

/// 打包时塞进 App 包里的 seed-provider.json：启动时把自定义提供商（百炼）的地址、密钥、
/// 实时语音开关和语音模型一次性写好，省得在手机上一步步点。包里没有这个文件就什么都不做。
/// 只做一次（留标记），之后用户自己的改动不会被覆盖。
enum ProviderSeed {
    private struct Mac: Decodable {
        var url: String
        var token: String
        var label: String?
    }

    private struct Seed: Decodable {
        var name: String?
        var url: String
        var apiKey: String?
        var voiceModel: String?
        var voiceModels: [String]?
        var mac: Mac?
    }

    private static let doneKey = "seed.provider.done"
    private static let macDoneKey = "seed.mac.done"

    /// 配对的 Mac（MacForward）：地址 + bearer token，VoiceModel 每次开语音时自己会去 discoverSession。
    @MainActor
    private static func applyMac(_ mac: Mac) {
        guard !UserDefaults.standard.bool(forKey: macDoneKey) else { return }
        guard let endpoint = MacForwardEndpoint(string: mac.url),
              let config = MacForwardConfig(endpoint: endpoint, token: mac.token, label: mac.label) else { return }
        do {
            try MacForwardStore.save(config, in: .live)
            UserDefaults.standard.set(true, forKey: macDoneKey)
        } catch {
            // 存 keychain 失败就下次再试，不卡启动。
        }
    }

    @MainActor
    static func applyIfNeeded() {
        guard let url = Bundle.main.url(forResource: "seed-provider", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let seed = try? JSONDecoder().decode(Seed.self, from: data) else { return }
        if !UserDefaults.standard.bool(forKey: doneKey) { applyProvider(seed) }
        if let mac = seed.mac { applyMac(mac) }
    }

    @MainActor
    private static func applyProvider(_ seed: Seed) {
        let address = ModelCatalog.normalizedAddress(seed.url)
        let host = URLComponents(string: address)?.host ?? ""
        var provider = CustomProviders.all.first { p in
            p.endpoints.contains { $0.normalized == address || (!host.isEmpty && $0.normalized.contains(host)) }
        } ?? {
            var p = CustomProvider()
            p.endpoints = [CustomEndpoint(url: address)]
            return p
        }()
        if provider.name.isEmpty { provider.name = seed.name ?? host }
        provider.liveVoice = true
        CustomProviders.upsert(provider)
        if let key = seed.apiKey, !key.isEmpty { try? CustomProviders.saveKey(key, for: provider.id) }
        let id = provider.id
        let listedKey = "models.listed.voice.custom.\(id.uuidString)"
        var listed = UserDefaults.standard.stringArray(forKey: listedKey) ?? []
        for model in seed.voiceModels ?? seed.voiceModel.map({ [$0] }) ?? [] where !listed.contains(model) {
            listed.append(model)
        }
        if !listed.isEmpty { UserDefaults.standard.set(listed, forKey: listedKey) }
        if let model = seed.voiceModel {
            ModelCatalog.setVoiceModelID(model, for: .custom(id))
            ModelCatalog.setVoice(model, on: true, for: .custom(id))
        }
        VoiceDirect.set(.custom(id), on: true, explicit: true)
        UserDefaults.standard.set(true, forKey: doneKey)
    }
}

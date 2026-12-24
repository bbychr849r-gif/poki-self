import Foundation

struct MacForwardEndpoint: Equatable, Hashable, Sendable {
    let mcpURL: URL

    init?(string raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else { return nil }
        self.init(url: url)
    }

    init?(url: URL) {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              !host.utf8.contains(where: { $0 <= 0x20 || $0 == 0x7F }),
              components.port.map({ (1...65535).contains($0) }) ?? true,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil else {
            return nil
        }
        components.scheme = scheme
        var normalizedPath = components.path
        while normalizedPath.count > 1 && normalizedPath.hasSuffix("/") {
            normalizedPath.removeLast()
        }
        if normalizedPath.isEmpty || normalizedPath == "/" {
            normalizedPath = "/mcp"
        }
        components.path = normalizedPath
        guard let normalizedURL = components.url else { return nil }
        self.mcpURL = normalizedURL
    }

    var pairExchangeURL: URL? {
        guard var components = URLComponents(url: mcpURL, resolvingAgainstBaseURL: false) else { return nil }
        components.path = "/pair/exchange"
        components.query = nil
        components.fragment = nil
        return components.url
    }

    var displayHost: String {
        let host = mcpURL.host() ?? ""
        if let port = mcpURL.port {
            return "\(host):\(port)"
        }
        return host
    }
}

struct MacForwardConfig: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let endpoint: MacForwardEndpoint
    let token: String
    let label: String?

    init?(endpoint: MacForwardEndpoint, token: String, label: String? = nil) {
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty,
              !trimmedToken.utf8.contains(where: { $0 < 0x20 || $0 == 0x7F }) else {
            return nil
        }
        self.endpoint = endpoint
        self.token = trimmedToken
        let trimmedLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.label = trimmedLabel?.isEmpty == false ? trimmedLabel : nil
    }

    init?(urlString: String, token: String, label: String? = nil) {
        guard let endpoint = MacForwardEndpoint(string: urlString) else { return nil }
        self.init(endpoint: endpoint, token: token, label: label)
    }

    var displayName: String {
        label ?? endpoint.displayHost
    }

    var description: String {
        "MacForwardConfig(host: \(endpoint.displayHost), path: \(endpoint.mcpURL.path), token: <redacted>)"
    }

    var debugDescription: String { description }
}

enum MacForwardStore {
    private static let endpointKey = "macForward.mcpURL"
    private static let labelKey = "macForward.label"
    private static let tokenAccount = "macForward.bearerToken"

    static func load(in storage: PokiStorage = .live) -> MacForwardConfig? {
        guard let rawURL = storage.defaults.string(forKey: endpointKey),
              let endpoint = MacForwardEndpoint(string: rawURL),
              let tokenData = try? Keychain.read(tokenAccount, storage: storage),
              let token = String(data: tokenData, encoding: .utf8) else {
            return nil
        }
        let label = storage.defaults.string(forKey: labelKey)
        return MacForwardConfig(endpoint: endpoint, token: token, label: label)
    }

    static func save(_ config: MacForwardConfig, in storage: PokiStorage = .live) throws {
        try Keychain.write(Data(config.token.utf8), account: tokenAccount, storage: storage)
        storage.defaults.set(config.endpoint.mcpURL.absoluteString, forKey: endpointKey)
        if let label = config.label {
            storage.defaults.set(label, forKey: labelKey)
        } else {
            storage.defaults.removeObject(forKey: labelKey)
        }
    }

    static func clear(in storage: PokiStorage = .live) {
        Keychain.delete(tokenAccount, storage: storage)
        storage.defaults.removeObject(forKey: endpointKey)
        storage.defaults.removeObject(forKey: labelKey)
    }
}

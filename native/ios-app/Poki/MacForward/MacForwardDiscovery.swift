import Darwin
import Foundation
import Network
import Observation

struct MacForwardDiscoveredMac: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let serviceName: String
    let displayName: String
    let endpoint: MacForwardEndpoint

    var baseURLString: String {
        var components = URLComponents(url: endpoint.mcpURL, resolvingAgainstBaseURL: false)
        components?.path = ""
        components?.query = nil
        components?.fragment = nil
        return components?.url?.absoluteString ?? endpoint.mcpURL.absoluteString
    }

    static func friendlyName(from serviceName: String) -> String {
        let trimmed = serviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Mac" }
        let prefix = "Poki-CLI-"
        if trimmed.lowercased().hasPrefix(prefix.lowercased()) {
            let suffix = String(trimmed.dropFirst(prefix.count))
                .replacingOccurrences(of: "-", with: " ")
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            if !suffix.isEmpty { return suffix }
        }
        return trimmed
    }
}

enum MacForwardDiscoveryEvent: Equatable, Sendable {
    case searching
    case updated([MacForwardDiscoveredMac])
    case permissionDenied
    case failed(String)
}

@MainActor
protocol MacForwardServiceBrowsing: AnyObject {
    func start(onEvent: @escaping @MainActor (MacForwardDiscoveryEvent) -> Void)
    func stop()
}

@MainActor
final class LiveMacForwardBonjourBrowser: NSObject, MacForwardServiceBrowsing, NetServiceDelegate {
    static let serviceType = "_poki-cli._tcp"
    static let serviceDomain = "local."

    private var browser: NWBrowser?
    private var resolvers: [String: NetService] = [:]
    private var resolvedPaths: [String: String] = [:]
    private var discovered: [String: MacForwardDiscoveredMac] = [:]
    private var onEvent: (@MainActor (MacForwardDiscoveryEvent) -> Void)?

    static func isLocalNetworkPermissionError(_ error: NWError) -> Bool {
        switch error {
        case .dns(let code):
            return code == DNSServiceErrorType(-65570)
        case .posix(let code):
            return code == .EPERM || code == .EACCES
        default:
            return false
        }
    }

    func start(onEvent: @escaping @MainActor (MacForwardDiscoveryEvent) -> Void) {
        stop()
        self.onEvent = onEvent
        onEvent(.searching)

        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(
            type: Self.serviceType,
            domain: Self.serviceDomain
        )
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = false
        let browser = NWBrowser(for: descriptor, using: parameters)
        self.browser = browser

        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, self.browser === browser else { return }
                switch state {
                case .ready:
                    self.onEvent?(.searching)
                case .waiting(let error), .failed(let error):
                    if Self.isLocalNetworkPermissionError(error) {
                        self.onEvent?(.permissionDenied)
                    } else {
                        self.onEvent?(.failed(error.localizedDescription))
                    }
                case .cancelled, .setup:
                    break
                @unknown default:
                    break
                }
            }
        }

        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                guard let self, self.browser === browser else { return }
                self.handleResults(results)
            }
        }

        browser.start(queue: .main)
    }

    func stop() {
        browser?.stateUpdateHandler = nil
        browser?.browseResultsChangedHandler = nil
        browser?.cancel()
        browser = nil
        for service in resolvers.values {
            service.delegate = nil
            service.stop()
        }
        resolvers.removeAll()
        resolvedPaths.removeAll()
        discovered.removeAll()
        onEvent = nil
    }

    private func handleResults(_ results: Set<NWBrowser.Result>) {
        var activeKeys = Set<String>()
        for result in results {
            guard case .service(let name, let type, let domain, _) = result.endpoint else { continue }
            let key = Self.serviceKey(name: name, type: type, domain: domain)
            activeKeys.insert(key)

            let txtPath = Self.extractPath(from: result.metadata)
            resolvedPaths[key] = txtPath

            if resolvers[key] == nil && discovered[key] == nil {
                let normalizedType = type.hasSuffix(".") ? type : "\(type)."
                let service = NetService(domain: domain, type: normalizedType, name: name)
                service.delegate = self
                service.schedule(in: .main, forMode: .common)
                resolvers[key] = service
                service.resolve(withTimeout: 5)
            }
        }

        var changed = false
        for staleKey in Array(resolvers.keys) where !activeKeys.contains(staleKey) {
            resolvers[staleKey]?.delegate = nil
            resolvers[staleKey]?.stop()
            resolvers.removeValue(forKey: staleKey)
            resolvedPaths.removeValue(forKey: staleKey)
        }
        for staleKey in Array(discovered.keys) where !activeKeys.contains(staleKey) {
            discovered.removeValue(forKey: staleKey)
            changed = true
        }
        if changed {
            publishDiscovered()
        }
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        let name = sender.name
        let type = sender.type
        let domain = sender.domain
        let hostName = sender.hostName
        let port = sender.port
        let addresses = sender.addresses
        let txtData = sender.txtRecordData()
        Task { @MainActor [weak self] in
            self?.finishResolve(
                name: name,
                type: type,
                domain: domain,
                hostName: hostName,
                port: port,
                addresses: addresses,
                txtData: txtData
            )
        }
    }

    nonisolated func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        let name = sender.name
        let type = sender.type
        let domain = sender.domain
        Task { @MainActor [weak self] in
            guard let self else { return }
            let key = Self.serviceKey(name: name, type: type, domain: domain)
            self.resolvers[key]?.delegate = nil
            self.resolvers[key]?.stop()
            self.resolvers.removeValue(forKey: key)
        }
    }

    private func finishResolve(
        name: String,
        type: String,
        domain: String,
        hostName: String?,
        port: Int,
        addresses: [Data]?,
        txtData: Data?
    ) {
        let key = Self.serviceKey(name: name, type: type, domain: domain)
        defer {
            resolvers[key]?.delegate = nil
            resolvers[key]?.stop()
            resolvers.removeValue(forKey: key)
        }
        guard (1...65535).contains(port) else { return }

        let cleanedHost = hostName?.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let host: String
        if let cleanedHost, !cleanedHost.isEmpty {
            host = cleanedHost
        } else if let ipv4 = Self.extractIPv4Address(from: addresses) {
            host = ipv4
        } else {
            return
        }

        let txtPath = Self.extractPath(from: txtData) ?? resolvedPaths[key] ?? "/mcp"
        let formattedHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        let normalizedPath = txtPath.hasPrefix("/") ? txtPath : "/\(txtPath)"
        let rawURL = "http://\(formattedHost):\(port)\(normalizedPath)"
        guard case .success(let endpoint) = MacForwardPairingLink.validateEndpoint(from: rawURL) else {
            return
        }

        discovered[key] = MacForwardDiscoveredMac(
            id: key,
            serviceName: name,
            displayName: MacForwardDiscoveredMac.friendlyName(from: name),
            endpoint: endpoint
        )
        publishDiscovered()
    }

    private func publishDiscovered() {
        let sorted = discovered.values.sorted { lhs, rhs in
            if lhs.displayName.localizedStandardCompare(rhs.displayName) != .orderedSame {
                return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
            }
            return lhs.endpoint.displayHost < rhs.endpoint.displayHost
        }
        onEvent?(.updated(sorted))
    }

    private static func serviceKey(name: String, type: String, domain: String) -> String {
        let cleanType = type.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let cleanDomain = domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return "\(name).\(cleanType).\(cleanDomain)"
    }

    private static func extractPath(from metadata: NWBrowser.Result.Metadata) -> String? {
        guard case .bonjour(let txt) = metadata else { return nil }
        if case .string(let path) = txt.getEntry(for: "path") {
            return path
        }
        return nil
    }

    private static func extractPath(from txtData: Data?) -> String? {
        guard let txtData else { return nil }
        let dict = NetService.dictionary(fromTXTRecord: txtData)
        guard let value = dict["path"], let text = String(data: value, encoding: .utf8) else { return nil }
        return text
    }

    private static func extractIPv4Address(from addresses: [Data]?) -> String? {
        guard let addresses else { return nil }
        for data in addresses {
            let result: String? = data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: sockaddr.self),
                      Int(base.pointee.sa_family) == AF_INET,
                      rawBuffer.count >= MemoryLayout<sockaddr_in>.size else {
                    return nil
                }
                let addr = rawBuffer.baseAddress!.assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
                var ip = addr
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                guard inet_ntop(AF_INET, &ip, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
                    return nil
                }
                return String(cString: buffer)
            }
            if let result, !result.hasPrefix("169.254.") {
                return result
            }
        }
        return nil
    }
}

@Observable
@MainActor
final class MacForwardDiscovery {
    enum State: Equatable, Sendable {
        case idle
        case searching
        case permissionDenied
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var macs: [MacForwardDiscoveredMac] = []
    private(set) var isRunning = false

    @ObservationIgnored private let browserFactory: @MainActor () -> any MacForwardServiceBrowsing
    @ObservationIgnored private var browser: (any MacForwardServiceBrowsing)?
    @ObservationIgnored private var activeSessions: Set<UUID> = []

    init(browserFactory: @escaping @MainActor () -> any MacForwardServiceBrowsing = { LiveMacForwardBonjourBrowser() }) {
        self.browserFactory = browserFactory
    }

    @discardableResult
    func beginSession() -> UUID {
        let token = UUID()
        activeSessions.insert(token)
        if !isRunning {
            startBrowser()
        }
        return token
    }

    func endSession(_ token: UUID) {
        activeSessions.remove(token)
        if activeSessions.isEmpty {
            stopBrowser()
        }
    }

    func restart() {
        guard !activeSessions.isEmpty else { return }
        stopBrowser()
        startBrowser()
    }

    func retryIfPermissionDenied() {
        guard state == .permissionDenied, !activeSessions.isEmpty else { return }
        restart()
    }

    func stopAll() {
        activeSessions.removeAll()
        stopBrowser()
    }

    private func startBrowser() {
        stopBrowser()
        isRunning = true
        state = .searching
        let created = browserFactory()
        browser = created
        created.start { [weak self] event in
            guard let self, self.browser === created else { return }
            switch event {
            case .searching:
                if self.state != .permissionDenied {
                    self.state = .searching
                }
            case .updated(let found):
                self.macs = found
                if self.state != .permissionDenied {
                    self.state = .searching
                }
            case .permissionDenied:
                self.macs = []
                self.state = .permissionDenied
            case .failed(let message):
                self.state = .failed(message)
            }
        }
    }

    private func stopBrowser() {
        browser?.stop()
        browser = nil
        isRunning = false
        state = .idle
    }
}

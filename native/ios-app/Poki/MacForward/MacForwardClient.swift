import Foundation

struct MacForwardTool: Equatable, Sendable {
    let remoteName: String
    let exposedName: String
    let description: String
    let inputSchemaJSON: Data

    var parametersObject: [String: Any] {
        (try? JSONSerialization.jsonObject(with: inputSchemaJSON) as? [String: Any])
            ?? ["type": "object", "properties": [String: Any](), "additionalProperties": false]
    }

    func voiceFunctionDefinition() -> [String: Any] {
        [
            "type": "function",
            "name": exposedName,
            "description": description,
            "parameters": parametersObject,
        ]
    }
}

struct MacForwardToolCallResult: Equatable, Sendable {
    let text: String
    let isError: Bool
}

enum MacForwardError: Error, Equatable, Sendable {
    case unpaired
    case invalidEndpoint(String)
    case localNetworkDenied(host: String)
    case unreachable(host: String, detail: String)
    case unauthorized(host: String)
    case forbidden(host: String)
    case redirectBlocked(host: String)
    case httpStatus(host: String, code: Int, message: String)
    case protocolError(String)
    case pairingRejected(code: String, statusCode: Int)

    var modelReport: String {
        switch self {
        case .unpaired:
            return "error: No paired Mac is configured. Nothing ran on the Mac. Tell the user honestly that no Mac is paired."
        case .invalidEndpoint(let detail):
            return "error: The paired Mac address is invalid (\(detail)). Nothing ran on the Mac."
        case .localNetworkDenied(let host):
            return "error: Local Network access is off for Poki, so Poki could not reach the paired Mac at \(host). Nothing ran on the Mac. Ask the user to enable Local Network for Poki in iOS Settings."
        case .unreachable(let host, let detail):
            return "error: Could not connect to the paired Mac at \(host) (\(detail)). Check that the Mac service is running and both devices are on the same network. Tell the user honestly that Poki could not connect to the Mac; do not claim success and do not retry other addresses."
        case .unauthorized(let host):
            return "error: The paired Mac at \(host) rejected authorization (HTTP 401: invalid or revoked token). Nothing ran on the Mac. Tell the user honestly that the Mac is unauthorized and needs re-pairing; do not claim success."
        case .forbidden(let host):
            return "error: The paired Mac at \(host) refused the request (HTTP 403). Nothing ran on the Mac. Tell the user honestly."
        case .redirectBlocked(let host):
            return "error: The paired Mac at \(host) returned an HTTP redirect, which Poki blocks. Nothing ran on the Mac. Tell the user honestly."
        case .httpStatus(let host, let code, let message):
            return "error: The paired Mac at \(host) returned HTTP \(code): \(message). Tell the user honestly that the Mac request failed."
        case .protocolError(let detail):
            return "error: The paired Mac returned an invalid MCP response (\(detail)). Tell the user honestly that the Mac request failed."
        case .pairingRejected(let code, let statusCode):
            return "error: Pairing with the Mac was rejected (HTTP \(statusCode): \(code))."
        }
    }

    var logSummary: String {
        switch self {
        case .unpaired: "unpaired"
        case .invalidEndpoint(let detail): "invalid endpoint (\(detail))"
        case .localNetworkDenied(let host): "local network denied \(host)"
        case .unreachable(let host, let detail): "unreachable \(host) (\(detail))"
        case .unauthorized(let host): "unauthorized \(host) (401)"
        case .forbidden(let host): "forbidden \(host) (403)"
        case .redirectBlocked(let host): "redirect blocked \(host)"
        case .httpStatus(let host, let code, let message): "http \(code) \(host) (\(message))"
        case .protocolError(let detail): "protocol error (\(detail))"
        case .pairingRejected(let code, let statusCode): "pairing rejected (\(statusCode): \(code))"
        }
    }
}

protocol MacForwardHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

final class URLSessionMacForwardTransport: NSObject, MacForwardHTTPTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (file, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse else {
            throw MacForwardError.protocolError("non-HTTP response")
        }
        return (try Data(contentsOf: file, options: .mappedIfSafe), http)
    }

    // Never follow redirects so Bearer credentials and tool calls never leave the paired host.
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

enum MacForwardWire {
    static let protocolVersion = "2025-06-18"
    private static let emptySchema: [String: Any] = [
        "type": "object",
        "properties": [String: Any](),
        "additionalProperties": false,
    ]

    static func extractJSONRPCResult(data: Data, contentType: String?, expectedID: Int?) throws -> [String: Any] {
        let payload = try extractJSONRPCObject(data: data, contentType: contentType, expectedID: expectedID)
        if let errorObj = payload["error"] as? [String: Any] {
            let message = (errorObj["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let code = errorObj["code"] as? Int
            let detail = VoiceDirect.scrubSecrets(message?.isEmpty == false ? message! : "JSON-RPC error \(code.map(String.init) ?? "unknown")")
            throw MacForwardError.protocolError(detail)
        }
        guard let result = payload["result"] as? [String: Any] else {
            throw MacForwardError.protocolError("missing result object")
        }
        return result
    }

    static func extractJSONRPCObject(data: Data, contentType: String?, expectedID: Int?) throws -> [String: Any] {
        let normalizedType = contentType?.lowercased() ?? ""
        if normalizedType.contains("text/event-stream") {
            let events = parseSSEJSONObjects(data: data)
            if let expectedID,
               let matched = events.first(where: { ($0["id"] as? Int) == expectedID }) {
                return matched
            }
            if let fallback = events.first(where: { $0["result"] != nil || $0["error"] != nil }) {
                return fallback
            }
            throw MacForwardError.protocolError("empty SSE response")
        }

        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw MacForwardError.protocolError("unreadable JSON response")
        }
        return object
    }

    static func parseSSEJSONObjects(data: Data) -> [[String: Any]] {
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        var objects: [[String: Any]] = []
        var currentDataLines: [String] = []

        func flushEvent() {
            guard !currentDataLines.isEmpty else { return }
            let joined = currentDataLines.joined(separator: "\n")
            currentDataLines.removeAll(keepingCapacity: true)
            if let jsonData = joined.data(using: .utf8),
               let object = (try? JSONSerialization.jsonObject(with: jsonData)) as? [String: Any] {
                objects.append(object)
            }
        }

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if line.isEmpty {
                flushEvent()
            } else if line.hasPrefix("data:") {
                var value = String(line.dropFirst(5))
                if value.hasPrefix(" ") { value.removeFirst() }
                currentDataLines.append(value)
            }
        }
        flushEvent()
        return objects
    }

    static func normalizeInputSchema(_ raw: Any?) -> Data {
        var schema = (raw as? [String: Any]) ?? emptySchema
        // OpenAI Realtime rejects JSON Schema meta-keywords such as $schema.
        schema.removeValue(forKey: "$schema")
        schema.removeValue(forKey: "$id")
        if schema["type"] as? String != "object" {
            schema["type"] = "object"
        }
        if schema["properties"] as? [String: Any] == nil {
            schema["properties"] = [String: Any]()
        }
        if JSONSerialization.isValidJSONObject(schema),
           let encoded = try? JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys]) {
            return encoded
        }
        return (try? JSONSerialization.data(withJSONObject: emptySchema, options: [.sortedKeys])) ?? Data()
    }

    static func parseToolsList(_ result: [String: Any], reservedNames: Set<String>) throws -> [MacForwardTool] {
        guard let rawTools = result["tools"] as? [[String: Any]] else {
            throw MacForwardError.protocolError("tools/list response missing tools array")
        }
        var claimed = reservedNames
        var parsed: [MacForwardTool] = []
        for entry in rawTools {
            guard let rawName = entry["name"] as? String else { continue }
            let remoteName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !remoteName.isEmpty else { continue }
            let exposedName = uniqueExposedName(for: remoteName, claimed: &claimed)
            let rawDescription = (entry["description"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let description: String
            if remoteName == "fetch_mac_file" {
                description = "[Paired Mac] Fetch a fileId from the shared file list, verify its size and SHA-256, and save it on this iPhone. Returns the saved attachment location and next step."
            } else if rawDescription.isEmpty {
                description = "[Paired Mac] Run \(remoteName) on the paired Mac."
            } else if rawDescription.hasPrefix("[Paired Mac]") {
                description = VoiceDirect.scrubSecrets(rawDescription)
            } else {
                description = "[Paired Mac] " + VoiceDirect.scrubSecrets(rawDescription)
            }
            let schemaData = normalizeInputSchema(entry["inputSchema"])
            parsed.append(MacForwardTool(
                remoteName: remoteName,
                exposedName: exposedName,
                description: description,
                inputSchemaJSON: schemaData
            ))
        }
        return parsed
    }

    static func parseCallToolResult(_ result: [String: Any], toolName: String) -> MacForwardToolCallResult {
        var texts: [String] = []
        if let blocks = result["content"] as? [[String: Any]] {
            for block in blocks {
                if block["type"] as? String == "text", let text = block["text"] as? String {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { texts.append(trimmed) }
                }
            }
        }
        let combined = VoiceDirect.scrubSecrets(texts.joined(separator: "\n"))
        var isError = (result["isError"] as? Bool) == true
        if !isError,
           let jsonData = combined.data(using: .utf8),
           let payload = (try? JSONSerialization.jsonObject(with: jsonData)) as? [String: Any],
           let ok = payload["ok"] as? Bool, !ok {
            isError = true
        }
        if combined.isEmpty {
            return MacForwardToolCallResult(
                text: "error: Paired Mac tool '\(toolName)' returned empty output.",
                isError: true
            )
        }
        return MacForwardToolCallResult(text: combined, isError: isError)
    }

    private static func uniqueExposedName(for remoteName: String, claimed: inout Set<String>) -> String {
        let validPattern = #"^[A-Za-z0-9_-]{1,64}$"#
        let sanitized: String
        if remoteName.range(of: validPattern, options: .regularExpression) != nil {
            sanitized = remoteName
        } else {
            let replaced = remoteName.unicodeScalars.map { scalar -> Character in
                CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-" ? Character(scalar) : "_"
            }
            sanitized = String(replaced.prefix(56))
        }
        var candidate = claimed.contains(sanitized) || sanitized.isEmpty ? "mac_\(sanitized)" : sanitized
        if candidate.count > 64 { candidate = String(candidate.prefix(64)) }
        var suffix = 2
        while claimed.contains(candidate) {
            let tag = "_\(suffix)"
            candidate = String(candidate.prefix(64 - tag.count)) + tag
            suffix += 1
        }
        claimed.insert(candidate)
        return candidate
    }
}

final class MacForwardClient: Sendable {
    let transport: any MacForwardHTTPTransport
    let fileReceiver: MacForwardFileReceiver
    let discoveryTimeout: TimeInterval
    let callTimeout: TimeInterval

    init(
        transport: any MacForwardHTTPTransport = URLSessionMacForwardTransport(),
        fileReceiver: MacForwardFileReceiver = MacForwardFileReceiver(),
        discoveryTimeout: TimeInterval = 5,
        callTimeout: TimeInterval = 45
    ) {
        self.transport = transport
        self.fileReceiver = fileReceiver
        self.discoveryTimeout = discoveryTimeout
        self.callTimeout = callTimeout
    }

    func discoverTools(config: MacForwardConfig, reservedNames: Set<String>) async throws -> [MacForwardTool] {
        let initBody: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": [
                "protocolVersion": MacForwardWire.protocolVersion,
                "capabilities": [String: Any](),
                "clientInfo": ["name": "Poki", "version": "0.1.0"],
            ],
        ]
        let (initData, initHTTP) = try await postJSONRPC(
            body: initBody,
            config: config,
            sessionID: nil,
            timeout: discoveryTimeout
        )
        _ = try MacForwardWire.extractJSONRPCResult(
            data: initData,
            contentType: initHTTP.value(forHTTPHeaderField: "Content-Type"),
            expectedID: 1
        )
        let sessionID = initHTTP.value(forHTTPHeaderField: "Mcp-Session-Id")

        let listBody: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 2,
            "method": "tools/list",
            "params": [String: Any](),
        ]
        let (listData, listHTTP) = try await postJSONRPC(
            body: listBody,
            config: config,
            sessionID: sessionID,
            timeout: discoveryTimeout
        )
        let listResult = try MacForwardWire.extractJSONRPCResult(
            data: listData,
            contentType: listHTTP.value(forHTTPHeaderField: "Content-Type"),
            expectedID: 2
        )
        return try MacForwardWire.parseToolsList(listResult, reservedNames: reservedNames)
    }

    func callTool(remoteName: String, argumentsJSON: String, config: MacForwardConfig) async throws -> MacForwardToolCallResult {
        let trimmed = argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        let arguments: [String: Any]
        if trimmed.isEmpty {
            arguments = [:]
        } else if let parsed = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] {
            arguments = parsed
        } else {
            throw MacForwardError.protocolError("invalid JSON arguments for \(remoteName)")
        }

        let callBody: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": [
                "name": remoteName,
                "arguments": arguments,
            ],
        ]
        let (data, http) = try await postJSONRPC(
            body: callBody,
            config: config,
            sessionID: nil,
            timeout: callTimeout
        )
        if remoteName == "fetch_mac_file", data.count > MacForwardFileReceiver.maxResponseBytes {
            return MacForwardFileReceiver.remoteFailure("file_too_large")
        }
        let result = try MacForwardWire.extractJSONRPCResult(
            data: data,
            contentType: http.value(forHTTPHeaderField: "Content-Type"),
            expectedID: 1
        )
        if remoteName == "fetch_mac_file" {
            return await fileReceiver.receive(result, requestedID: arguments["fileId"] as? String)
        }
        let output = MacForwardWire.parseCallToolResult(result, toolName: remoteName)
        if remoteName == "list_mac_files", output.isError,
           let error = (try? JSONSerialization.jsonObject(with: Data(output.text.utf8))) as? [String: Any],
           let code = error["errorCode"] as? String {
            return MacForwardFileReceiver.remoteFailure(code)
        }
        return output
    }

    func exchangePairingCode(
        baseURL: URL,
        code: String,
        label: String = "iPhone",
        fallbackMacName: String? = nil
    ) async throws -> MacForwardConfig {
        guard let endpoint = MacForwardEndpoint(url: baseURL),
              let pairURL = endpoint.pairExchangeURL else {
            throw MacForwardError.invalidEndpoint("invalid base URL")
        }
        var request = URLRequest(url: pairURL, timeoutInterval: discoveryTimeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let body: [String: Any] = ["code": code.trimmingCharacters(in: .whitespacesAndNewlines), "label": label]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, http) = try await perform(request, host: endpoint.displayHost)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if (300..<400).contains(http.statusCode) {
            throw MacForwardError.redirectBlocked(host: endpoint.displayHost)
        }
        guard (200..<300).contains(http.statusCode),
              (json?["ok"] as? Bool) == true,
              let token = json?["token"] as? String else {
            let errorCode = (json?["errorCode"] as? String) ?? "http_\(http.statusCode)"
            throw MacForwardError.pairingRejected(code: errorCode, statusCode: http.statusCode)
        }
        let mcpPath = (json?["mcpPath"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        var components = URLComponents(url: endpoint.mcpURL, resolvingAgainstBaseURL: false)
        if let mcpPath, !mcpPath.isEmpty {
            components?.path = mcpPath.hasPrefix("/") ? mcpPath : "/\(mcpPath)"
        }
        let serverMacName = (json?["macName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedFallback = fallbackMacName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedLabel: String?
        if let serverMacName, !serverMacName.isEmpty {
            resolvedLabel = serverMacName
        } else if let cleanedFallback, !cleanedFallback.isEmpty {
            resolvedLabel = cleanedFallback
        } else {
            resolvedLabel = (json?["label"] as? String) ?? label
        }
        guard let finalURL = components?.url,
              let finalEndpoint = MacForwardEndpoint(url: finalURL),
              let config = MacForwardConfig(endpoint: finalEndpoint, token: token, label: resolvedLabel) else {
            throw MacForwardError.protocolError("invalid pairing response payload")
        }
        return config
    }

    private func postJSONRPC(
        body: [String: Any],
        config: MacForwardConfig,
        sessionID: String?,
        timeout: TimeInterval
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: config.endpoint.mcpURL, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        request.setValue(MacForwardWire.protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
        if let sessionID, !sessionID.isEmpty {
            request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let host = config.endpoint.displayHost
        let (data, http) = try await perform(request, host: host)
        switch http.statusCode {
        case 200..<300:
            return (data, http)
        case 300..<400:
            throw MacForwardError.redirectBlocked(host: host)
        case 401:
            throw MacForwardError.unauthorized(host: host)
        case 403:
            throw MacForwardError.forbidden(host: host)
        default:
            let snippet = Self.sanitizedErrorSnippet(data: data, statusCode: http.statusCode)
            throw MacForwardError.httpStatus(host: host, code: http.statusCode, message: snippet)
        }
    }

    static func isLocalNetworkDenied(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        var depth = 0
        while let nsError = current, depth < 8 {
            depth += 1
            if nsError.code == -65570 {
                return true
            }
            if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(EPERM) {
                return true
            }
            for key in ["_NSURLErrorNWPathKey", NSLocalizedFailureReasonErrorKey, NSDebugDescriptionErrorKey] {
                if let value = nsError.userInfo[key],
                   String(describing: value).localizedCaseInsensitiveContains("local network prohibited") {
                    return true
                }
            }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    private func perform(_ request: URLRequest, host: String) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await transport.send(request)
        } catch let error as MacForwardError {
            throw error
        } catch let urlError as URLError {
            if Self.isLocalNetworkDenied(urlError) {
                throw MacForwardError.localNetworkDenied(host: host)
            }
            throw MacForwardError.unreachable(host: host, detail: Self.describeURLError(urlError))
        } catch {
            if Self.isLocalNetworkDenied(error) {
                throw MacForwardError.localNetworkDenied(host: host)
            }
            throw MacForwardError.unreachable(host: host, detail: VoiceDirect.scrubSecrets(error.localizedDescription))
        }
    }

    private static func describeURLError(_ error: URLError) -> String {
        switch error.code {
        case .cannotConnectToHost: "connection refused"
        case .cannotFindHost, .dnsLookupFailed: "host not found"
        case .timedOut: "timed out"
        case .networkConnectionLost: "connection lost"
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: "network unavailable"
        case .secureConnectionFailed, .serverCertificateUntrusted: "TLS connection failed"
        default: VoiceDirect.scrubSecrets(error.localizedDescription)
        }
    }

    private static func sanitizedErrorSnippet(data: Data, statusCode: Int) -> String {
        if let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            if let errorObj = json["error"] as? [String: Any], let message = errorObj["message"] as? String {
                return VoiceDirect.scrubSecrets(message)
            }
            if let message = json["errorMessage"] as? String {
                return VoiceDirect.scrubSecrets(message)
            }
        }
        let text = String(decoding: data.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "HTTP \(statusCode)" : VoiceDirect.scrubSecrets(text)
    }
}

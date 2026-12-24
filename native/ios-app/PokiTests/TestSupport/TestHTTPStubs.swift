import Foundation
import XCTest
@testable import Poki

/// Shared JSON encode/decode helpers for test fixtures and assertions.
enum TestJSON {
    static func encodeObject(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    static func encodeString(_ object: Any) throws -> String {
        String(decoding: try encodeObject(object), as: UTF8.self)
    }

    static func decodeObject(
        _ data: Data,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any], file: file, line: line)
    }

    static func decodeObject(
        _ text: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> [String: Any] {
        try decodeObject(Data(text.utf8), file: file, line: line)
    }

    static func decodeObjectIfPresent(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func roundTrip<T: Codable>(_ value: T) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
    }

    static func writeEncoded<T: Encodable>(_ value: T, to url: URL) throws {
        try JSONEncoder().encode(value).write(to: url)
    }

    static func makePOSTRequest(
        _ address: String,
        headers: [String: String] = [:],
        json fields: [String: Any],
        setContentLength: Bool = false,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> URLRequest {
        var request = URLRequest(url: try XCTUnwrap(URL(string: address), file: file, line: line))
        request.httpMethod = "POST"
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let body = try encodeObject(fields)
        request.httpBody = body
        if setContentLength {
            request.setValue("\(body.count)", forHTTPHeaderField: "Content-Length")
        }
        return request
    }
}

/// Shared URLProtocol utilities.
enum TestURLProtocol {
    /// URLSession moves `httpBody` into `httpBodyStream` before handing a request to URLProtocol.
    static func readBody(from request: URLRequest) -> Data {
        if let body = request.httpBody, !body.isEmpty { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

/// Stubs model endpoints without the network, through URLSession.shared as pi sends requests.
final class ModelServerStub: URLProtocol {
    struct Sent {
        let url: URL?
        let body: Data
        let headers: [String: String]
        var json: [String: Any] {
            TestJSON.decodeObjectIfPresent(body) ?? [:]
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) static var answer: (status: Int, body: String)?
    nonisolated(unsafe) static var failure: URLError.Code = .timedOut
    nonisolated(unsafe) static var responder: (@Sendable (URLRequest, Data) -> (status: Int, type: String, body: String))?
    nonisolated(unsafe) static var additionalHosts: Set<String> = []
    nonisolated(unsafe) private static var recorded: [Sent] = []

    static var requests: [Sent] { lock.withLock { recorded } }
    static func recordedReset() { lock.withLock { recorded.removeAll() } }

    static func clear() {
        lock.withLock {
            answer = nil
            failure = .timedOut
            responder = nil
            additionalHosts = []
            recorded.removeAll()
        }
    }

    static func withStub<T>(
        additionalHosts: Set<String> = [],
        answer: (status: Int, body: String)? = nil,
        responder: (@Sendable (URLRequest, Data) -> (status: Int, type: String, body: String))? = nil,
        _ body: () async throws -> T
    ) async throws -> T {
        clear()
        Self.additionalHosts = additionalHosts
        Self.answer = answer
        Self.responder = responder
        URLProtocol.registerClass(Self.self)
        defer {
            URLProtocol.unregisterClass(Self.self)
            clear()
        }
        return try await body()
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host() else { return false }
        return ["model-server.test", "openrouter.ai", "api.anthropic.com", "opencode.ai"].contains(host)
            || lock.withLock { additionalHosts.contains(host) }
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = TestURLProtocol.readBody(from: request)
        let customResponder = Self.lock.withLock { () -> (@Sendable (URLRequest, Data) -> (status: Int, type: String, body: String))? in
            // Only inspect non-secret routing fields in tests: never retain
            // Authorization, API keys, cookies or other credential headers.
            let visible: Set<String> = ["x-opencode-session", "x-opencode-client", "user-agent"]
            let headers = (request.allHTTPHeaderFields ?? [:]).reduce(into: [String: String]()) { result, field in
                let name = field.key.lowercased()
                if visible.contains(name) { result[name] = field.value }
            }
            Self.recorded.append(Sent(url: request.url, body: body, headers: headers))
            return Self.responder
        }
        let reply: (status: Int, type: String, body: String)
        if let customResponder {
            reply = customResponder(request, body)
        } else if let answer = Self.lock.withLock({ Self.answer }) {
            reply = (answer.status, answer.status == 200 ? "text/event-stream" : "application/json", answer.body)
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(Self.lock.withLock { Self.failure }))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: ["content-type": reply.type])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Scripted HTTP transport for MacForward pairing and MCP discovery/call tests.
final class ScriptedMacTransport: MacForwardHTTPTransport, @unchecked Sendable {
    struct RecordedRequest {
        let method: String
        let url: URL
        let headers: [String: String]
        let body: Data

        var json: [String: Any]? {
            TestJSON.decodeObjectIfPresent(body)
        }
    }

    private let lock = NSLock()
    private var _requests: [RecordedRequest] = []
    private let handler: (RecordedRequest) throws -> (Data, HTTPURLResponse)

    var requests: [RecordedRequest] { lock.withLock { _requests } }

    init(handler: @escaping (RecordedRequest) throws -> (Data, HTTPURLResponse)) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let recorded = RecordedRequest(
            method: request.httpMethod ?? "GET",
            url: request.url!,
            headers: request.allHTTPHeaderFields ?? [:],
            body: request.httpBody ?? Data()
        )
        lock.withLock { _requests.append(recorded) }
        return try handler(recorded)
    }

    static func jsonResponse(
        url: URL,
        status: Int,
        object: [String: Any],
        headers: [String: String] = [:]
    ) -> (Data, HTTPURLResponse) {
        let data = (try? TestJSON.encodeObject(object)) ?? Data()
        var allHeaders = ["Content-Type": "application/json; charset=utf-8"]
        for (key, value) in headers { allHeaders[key] = value }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: allHeaders)!
        return (data, response)
    }

    static func sseResponse(
        url: URL,
        status: Int = 200,
        object: [String: Any],
        headers: [String: String] = [:]
    ) -> (Data, HTTPURLResponse) {
        let jsonData = (try? TestJSON.encodeObject(object)) ?? Data()
        let line = "event: message\ndata: " + String(decoding: jsonData, as: UTF8.self) + "\n\n"
        var allHeaders = ["Content-Type": "text/event-stream"]
        for (key, value) in headers { allHeaders[key] = value }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: allHeaders)!
        return (Data(line.utf8), response)
    }

    static func mcpProbeResponse(
        for request: RecordedRequest,
        toolNames: [String]
    ) -> (Data, HTTPURLResponse) {
        let body = request.json
        let method = body?["method"] as? String ?? ""
        let id = body?["id"] ?? 1
        if method == "initialize" {
            return jsonResponse(url: request.url, status: 200, object: [
                "jsonrpc": "2.0",
                "id": id,
                "result": ["protocolVersion": "2025-06-18", "capabilities": ["tools": [:]]],
            ])
        }
        return jsonResponse(url: request.url, status: 200, object: [
            "jsonrpc": "2.0",
            "id": id,
            "result": ["tools": toolNames.map { ["name": $0] }],
        ])
    }

    static func mcpUnauthorizedResponse(url: URL) -> (Data, HTTPURLResponse) {
        jsonResponse(url: url, status: 401, object: [
            "jsonrpc": "2.0",
            "error": ["code": -32001, "message": "Unauthorized"],
            "id": NSNull(),
        ])
    }

    static func pairExchangeSuccess(
        url: URL,
        token: String,
        tokenId: String? = nil,
        label: String? = nil,
        macName: String? = nil,
        mcpPath: String = "/mcp"
    ) -> (Data, HTTPURLResponse) {
        var object: [String: Any] = ["ok": true, "token": token, "mcpPath": mcpPath]
        if let tokenId { object["tokenId"] = tokenId }
        if let label { object["label"] = label }
        if let macName { object["macName"] = macName }
        return jsonResponse(url: url, status: 200, object: object)
    }

    static func pairExchangeFailure(
        url: URL,
        status: Int = 401,
        errorCode: String,
        errorMessage: String? = nil
    ) -> (Data, HTTPURLResponse) {
        var object: [String: Any] = ["ok": false, "errorCode": errorCode]
        if let errorMessage { object["errorMessage"] = errorMessage }
        return jsonResponse(url: url, status: status, object: object)
    }
}

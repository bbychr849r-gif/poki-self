#if DEBUG
import Foundation
import PokiCore

/// Black-box UI test data. Installed only for the explicit -pokiUITestMemorySource
/// launch argument; never used by release builds or normal app launches.
@MainActor
enum MemorySourceUITestFixture {
    static let sourceID = "poki-uitest-memory-source"
    static let activeID = "poki-uitest-active-chat"
    static let marker = "Synthetic saved source transcript"
    static let draft = "Synthetic unsent composer draft"
    static let normalSearchMarker = "Synthetic ordinary search needle"
    static let greetingSearchMarker = "Synthetic greeting search needle"
    static let unrelatedGreeting = "Synthetic unrelated approval greeting"
    private static var wantsLiveTask: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("-pokiUITestMemorySource") && args.contains("-pokiUITestLiveTask")
    }

    static func beginActualLiveTaskIfRequested(_ chat: ChatModel) {
        guard wantsLiveTask else { return }
        // This follows the real send path; no synthetic running=true flag.
        // The model request is held by the URLProtocol below.
        chat.send("Synthetic owner task held while reading Memory Source")
    }

    static func installIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-pokiUITestArchivedContinuation918") {
            installArchivedContinuationFixture()
            return
        }
        let searchFixture = args.contains("-pokiUITestConversationSearch")
        guard args.contains("-pokiUITestMemorySource") || searchFixture else { return }
        let defaults = UserDefaults.standard
        defaults.set(searchFixture ? "details" : "memoryRecent", forKey: "pokiScreen")
        defaults.set(draft, forKey: "pokiDraft")
        defaults.set(FirstRun.Record.done.rawValue, forKey: FirstRun.key)
        defaults.set(true, forKey: SessionStore.archivedEarlierKey)

        // Only the narrow UI scenario needs a genuinely running ChatModel.
        // The intercepted stream leaves its HTTP request open so the saved
        // source must enter a preview instead of replacing the active chat.
        if wantsLiveTask {
            let provider = CustomProviders.upsert(CustomProvider(
                endpoints: [CustomEndpoint(url: "https://model-server.test/v1", api: .chatCompletions)],
                model: "memory-source-live-fixture"
            ))
            ModelKeys.selectedProvider = .custom
            ModelKeys.selectedModel = CustomProviders.choiceID(provider.id, provider.model)
            URLProtocol.registerClass(MemorySourceLiveModelProtocol.self)
        }

        let folder = SessionStore.defaultFolder
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let now = Date()
            let active = SavedSession(
                id: activeID, kind: .poki, title: "Active synthetic chat",
                started: now.addingTimeInterval(-1800), updated: now,
                live: false, outcome: .done,
                entries: [ChatEntry(.you("Active synthetic chat", delivered: true))], calls: []
            )
            let source = SavedSession(
                id: sourceID, kind: .poki, title: "Saved synthetic conversation",
                started: now.addingTimeInterval(-7200), updated: now.addingTimeInterval(-3600),
                live: false, outcome: .done,
                entries: [ChatEntry(.you(marker, delivered: true))], calls: []
            )
            // Search acceptance fixture: an opening greeting and a separate ordinary
            // match, followed by enough content to make an exact-message jump observable.
            let searchEntries: [ChatEntry] = [
                ChatEntry(.poki(greetingSearchMarker)),
                ChatEntry(.poki(unrelatedGreeting)),
                ChatEntry(.you(normalSearchMarker, delivered: true))
            ] + (0..<35).map { ChatEntry(.you("Synthetic later message \($0)", delivered: true)) }
            let searchable = SavedSession(
                id: "poki-uitest-search-target", kind: .poki,
                title: "Synthetic search destination",
                started: now.addingTimeInterval(-10000), updated: now.addingTimeInterval(-5000),
                live: false, outcome: .done, entries: searchEntries, calls: []
            )
            let encoder = JSONEncoder()
            for session in (searchFixture ? [active, source, searchable] : [active, source]) {
                try encoder.encode(session).write(
                    to: folder.appendingPathComponent(session.id + ".json"),
                    options: .atomic
                )
            }
            _ = RoutineStore.shared.remember(
                "Synthetic source memory", by: RoutineStore.owner,
                heard: NoteOrigin(session: sourceID, app: nil)
            )
        } catch {
            assertionFailure("Memory source UI fixture failed to seed: \(error)")
        }
    }
    /// Adapted from Dreaminmaster/poki commit 62ef6c2 for issue #918.
    /// Two synthetic sessions in the dedicated UI-test app container.
    /// Only enabled explicitly on the fresh test simulator.
    private static func installArchivedContinuationFixture() {
        let defaults = UserDefaults.standard
        defaults.set("details", forKey: "pokiScreen")
        defaults.removeObject(forKey: "pokiDraft")
        defaults.set(FirstRun.Record.done.rawValue, forKey: FirstRun.key)
        defaults.set(true, forKey: SessionStore.archivedEarlierKey)
        let provider = CustomProviders.upsert(CustomProvider(
            endpoints: [CustomEndpoint(url: "https://archive-routing-fixture.test/v1", api: .chatCompletions)],
            model: "archive-routing-fixture"
        ))
        ModelKeys.selectedProvider = .custom
        ModelKeys.selectedModel = CustomProviders.choiceID(provider.id, provider.model)
        URLProtocol.registerClass(ArchivedContinuation918ModelProtocol.self)
        let folder = SessionStore.defaultFolder
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let now = Date()
            let first = SavedSession(id: "poki-uitest-918-a", kind: .poki,
                title: "Synthetic task A WiFi", started: now.addingTimeInterval(-3600), updated: now.addingTimeInterval(-1800),
                live: true, outcome: nil,
                entries: [ChatEntry(.you("Synthetic task A WiFi", delivered: true)), ChatEntry(.plan([])),
                          ChatEntry(.step("Synthetic receipt A only", ok: true))], calls: [], archived: now)
            let second = SavedSession(id: "poki-uitest-918-b", kind: .poki,
                title: "Synthetic task B Notes", started: now.addingTimeInterval(-900), updated: now,
                live: true, outcome: nil,
                entries: [ChatEntry(.you("Synthetic task B Notes", delivered: true)), ChatEntry(.plan([])),
                          ChatEntry(.step("Synthetic receipt B only", ok: true))], calls: [])
            for session in [first, second] {
                try JSONEncoder().encode(session).write(to: folder.appendingPathComponent(session.id + ".json"), options: .atomic)
            }
        } catch {
            assertionFailure("Synthetic archive routing fixture failed: \(error)")
        }
    }

}

final class MemorySourceLiveModelProtocol: URLProtocol {
    private var heartbeat: DispatchSourceTimer?

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host() == "model-server.test"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(
                  url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                  headerFields: ["Content-Type": "text/event-stream", "Cache-Control": "no-cache"]
              ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        // Keep the actual streaming HTTP request alive throughout a slower
        // XCUITest navigation. A header-only response could time out before
        // the owner returns to the composer and create a false failure.
        // SSE comments do not terminate the provider stream or complete a turn.
        let ticker = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "poki-uitest-live-model-heartbeat"))
        ticker.schedule(deadline: .now() + .milliseconds(100), repeating: .seconds(1))
        ticker.setEventHandler { [weak self] in
            guard let self else { return }
            self.client?.urlProtocol(self, didLoad: Data(": fixture keepalive\n\n".utf8))
        }
        heartbeat = ticker
        ticker.resume()
        // Neither [DONE] nor didFinishLoading is sent: the ChatModel request
        // stays genuinely in flight, not just marked running by test state.
    }

    override func stopLoading() {
        heartbeat?.cancel()
        heartbeat = nil
    }
}

final class ArchivedContinuation918ModelProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host() == "archive-routing-fixture.test"
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        // Match FakeCompletions.text in the passing hosted ChatHarness test:
        // a complete Chat Completions event including created/model metadata
        // and a terminal finish_reason, followed by the SSE terminator.
        // Run #62 reached this model route but the previous partial fixture
        // stream ended without a finish_reason recognized by the client.
        let chunk: [String: Any] = [
            "id": "chatcmpl-archive-routing-fixture",
            "object": "chat.completion.chunk",
            "created": 0,
            "model": "archive-routing-fixture",
            "choices": [["index": 0,
                         "delta": ["role": "assistant", "content": "Synthetic routing probe reply."],
                         "finish_reason": "stop"]]
        ]
        guard let url = request.url,
              request.httpMethod == "POST",
              url.path.hasSuffix("/chat/completions"),
              let json = try? JSONSerialization.data(withJSONObject: chunk) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let payload = Data(("data: " + String(decoding: json, as: UTF8.self) + "\n\ndata: [DONE]\n\n").utf8)
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                  headerFields: ["Content-Type": "text/event-stream", "Cache-Control": "no-cache",
                                 "Content-Length": String(payload.count)]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        print("Archive routing synthetic model request: POST /chat/completions; terminal SSE fixture")
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

#endif

import Foundation

extension VoiceModel {
    var macForwardConfig: MacForwardConfig? {
        MacForwardStore.load(in: macForwardStorage)
    }

    var observedMacForwardConfig: MacForwardConfig? {
        _ = macForward.configRevision
        return MacForwardStore.load(in: macForwardStorage)
    }

    var activeMacForwardTools: [MacForwardTool] {
        macForward.sessionSnapshot.tools
    }

    @discardableResult
    func configureMacForward(endpoint: String, token: String, label: String? = nil) throws -> MacForwardConfig {
        guard let config = MacForwardConfig(urlString: endpoint, token: token, label: label) else {
            throw MacForwardError.invalidEndpoint("invalid Mac URL or empty Bearer token")
        }
        try MacForwardStore.save(config, in: macForwardStorage)
        macForward.didChangeConfiguration(to: config)
        return config
    }

    @discardableResult
    func pairMacForward(
        baseURL: URL,
        code: String,
        label: String = "iPhone",
        fallbackMacName: String? = nil
    ) async throws -> MacForwardConfig {
        let config = try await macForward.client.exchangePairingCode(
            baseURL: baseURL,
            code: code,
            label: label,
            fallbackMacName: fallbackMacName
        )
        try MacForwardStore.save(config, in: macForwardStorage)
        macForward.didChangeConfiguration(to: config)
        return config
    }

    @discardableResult
    func probeMacForwardConnection(
        now: () -> Date = { Date() }
    ) async -> MacForwardProbeResult? {
        await macForward.probeConnection(storage: macForwardStorage, now: now)
    }

    func probeMacForwardConnectionIfNeeded() async {
        guard let config = observedMacForwardConfig else { return }
        if macForward.probeState.isChecking(config.endpoint)
            || macForward.probeState.result(for: config.endpoint) != nil {
            return
        }
        await probeMacForwardConnection()
    }

    @discardableResult
    func handleMacPairingLink(
        _ url: URL,
        autoDismissAfter: Duration? = .seconds(8)
    ) -> Task<MacForwardPairingStatus, Never>? {
        switch MacForwardPairingLink.parse(url) {
        case .notPairingLink:
            return nil
        case .invalid(let linkError):
            let failure = MacForwardPairingFailure.link(linkError)
            macForward.setPairingStatus(.failed(failure))
            AppLog.shared.add("voice", "mac pairing link rejected: \(linkError)")
            return Task { @MainActor in .failed(failure) }
        case .valid(let link):
            return macForward.runPairingTask(
                initialStatus: .pairing(macName: link.displayName),
                autoDismissAfter: autoDismissAfter
            ) { [weak self] in
                guard let self else { return .idle }
                do {
                    let config = try await self.pairMacForward(
                        baseURL: link.baseURL,
                        code: link.code,
                        label: "iPhone",
                        fallbackMacName: link.displayName
                    )
                    AppLog.shared.add("voice", "mac pairing succeeded with \(config.endpoint.displayHost)")
                    return .connected(macName: config.displayName)
                } catch {
                    let failure = MacForwardPairingFailure.classify(error, fallbackHost: link.endpoint.displayHost)
                    let summary = (error as? MacForwardError)?.logSummary ?? "pairing failed"
                    AppLog.shared.add("voice", "mac pairing failed on \(link.endpoint.displayHost): \(summary)")
                    return .failed(failure)
                }
            }
        }
    }

    func dismissMacPairingStatus() {
        macForward.dismissPairingStatus()
    }

    func clearMacForward() {
        MacForwardStore.clear(in: macForwardStorage)
        macForward.reset()
    }

    func callMacForwardTool(name: String, arguments: String) async -> PhoneAnswer {
        await macForward.callTool(name: name, arguments: arguments, storage: macForwardStorage)
    }

    func macForwardRehearsalToken(macTools: MacForwardSessionSnapshot) -> VoiceBridge.Token {
        #if DEBUG && targetEnvironment(simulator)
        if let active = MacForwardSimulatorSession.active {
            let sessionPayload = VoiceDirect.session(in: macForwardStorage, macTools: macTools)
            active.recordSession(payload: sessionPayload, snapshot: macTools)
            return VoiceBridge.Token(
                value: "mac-sim",
                model: "mac-sim",
                local_tools: VoiceDirect.localTools + macTools.registeredToolNames
            )
        }
        return TalkRehearsal.token
        #else
        preconditionFailure("a talk with no key and no bridge outside a rehearsal")
        #endif
    }

    #if DEBUG
    func handleMacForwardLaunch(_ url: URL) -> Bool {
        #if targetEnvironment(simulator)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let configArg = items.first(where: { $0.name == "macSim" })?.value, !configArg.isEmpty else {
            return false
        }
        Task { @MainActor in
            await runMacForwardSimulation(configPath: configArg)
        }
        return true
        #else
        return false
        #endif
    }
    #endif
}

#if DEBUG && targetEnvironment(simulator)
@MainActor
final class MacForwardSimulatorSession {
    struct Spec: Decodable {
        let mcpURL: String?
        let token: String?
        let clearConfig: Bool?
        let utterance: String
        let preferredTool: String?
        let arguments: [String: String]?
        let resultPath: String
    }

    static var active: MacForwardSimulatorSession?
    static var isActive: Bool { active != nil }

    let spec: Spec
    private(set) var sessionToolNames: [String] = []
    private(set) var snapshot: MacForwardSessionSnapshot = .unpaired
    private(set) var lastToolOutput: String?
    private(set) var spokenReply: String?
    private var completionWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private(set) var completed = false

    init(spec: Spec) {
        self.spec = spec
    }

    func recordSession(payload: [String: Any], snapshot: MacForwardSessionSnapshot) {
        self.snapshot = snapshot
        let tools = payload["tools"] as? [[String: Any]] ?? []
        self.sessionToolNames = tools.compactMap { $0["name"] as? String }
    }

    func markCompleted(toolOutput: String?, spokenReply: String) {
        self.lastToolOutput = toolOutput
        self.spokenReply = spokenReply
        self.completed = true
        let pending = completionWaiters.values
        completionWaiters.removeAll()
        for waiter in pending { waiter.resume() }
    }

    func waitUntilCompleted(timeoutSeconds: Double = 30) async {
        guard !completed, !Task.isCancelled else { return }
        let id = UUID()
        let timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(timeoutSeconds)) }
            catch { return }
            self?.finishWaiting(id)
        }
        defer { timeout.cancel() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !completed, !Task.isCancelled else {
                    continuation.resume()
                    return
                }
                completionWaiters[id] = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finishWaiting(id) }
        }
    }

    private func finishWaiting(_ id: UUID) {
        completionWaiters.removeValue(forKey: id)?.resume()
    }

    static func makeConnection(
        onEvent: @escaping @MainActor ([String: Any]) -> Void,
        onClosed: @escaping @MainActor (String) -> Void
    ) -> VoiceConnection {
        guard let active else { return VoiceLink(onEvent: onEvent, onClosed: onClosed) }
        return MacForwardSimulatorConnection(session: active, onEvent: onEvent, onClosed: onClosed)
    }
}

private final class MacForwardSimulatorConnection: VoiceConnection, @unchecked Sendable {
    private let session: MacForwardSimulatorSession
    private let onEvent: @MainActor ([String: Any]) -> Void
    private let onClosed: @MainActor (String) -> Void
    private var task: Task<Void, Never>?
    private var pendingToolOutput: String?
    private var awaitingResponse = false

    init(
        session: MacForwardSimulatorSession,
        onEvent: @escaping @MainActor ([String: Any]) -> Void,
        onClosed: @escaping @MainActor (String) -> Void
    ) {
        self.session = session
        self.onEvent = onEvent
        self.onClosed = onClosed
    }

    @MainActor
    func connect(secret: String, base: URL?, microphone: Bool, direct: Bool) async throws {
        let onEvent = self.onEvent
        let session = self.session
        task = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            onEvent(["type": "session.created"])

            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            onEvent(["type": "input_audio_buffer.speech_started"])
            onEvent(["type": "input_audio_buffer.speech_stopped"])
            onEvent([
                "type": "conversation.item.input_audio_transcription.completed",
                "transcript": session.spec.utterance,
            ])

            let selectedTool = Self.selectMacTool(
                sessionTools: session.sessionToolNames,
                preferredTool: session.spec.preferredTool
            )
            guard let selectedTool else {
                let reply = "No paired Mac is configured, so I could not run that on your Mac."
                Self.emitSpokenReply(reply, responseID: "mac-sim-unpaired", onEvent: onEvent)
                session.markCompleted(toolOutput: nil, spokenReply: reply)
                return
            }

            let argumentsJSON: String
            if selectedTool == MacForwardSessionSnapshot.fallbackToolName {
                let data = (try? JSONSerialization.data(withJSONObject: ["request": session.spec.utterance])) ?? Data("{}".utf8)
                argumentsJSON = String(decoding: data, as: UTF8.self)
            } else if let args = session.spec.arguments, !args.isEmpty,
                      let data = try? JSONSerialization.data(withJSONObject: args) {
                argumentsJSON = String(decoding: data, as: UTF8.self)
            } else {
                argumentsJSON = "{}"
            }

            let callID = "mac-sim-call-1"
            onEvent(["type": "response.created", "response": ["id": "mac-sim-1"]])
            onEvent([
                "type": "response.output_item.done",
                "item": [
                    "type": "function_call",
                    "call_id": callID,
                    "name": selectedTool,
                    "arguments": argumentsJSON,
                ],
            ])
            onEvent(["type": "response.done", "response": ["id": "mac-sim-1"]])
        }
    }

    @discardableResult
    func send(_ event: [String: Any]) -> Bool {
        let type = event["type"] as? String
        if type == "conversation.item.create",
           let item = event["item"] as? [String: Any],
           item["type"] as? String == "function_call_output",
           let output = item["output"] as? String {
            Task { @MainActor in
                self.pendingToolOutput = output
                if self.awaitingResponse {
                    self.deliverSpokenAnswer()
                }
            }
        } else if type == "response.create" {
            Task { @MainActor in
                self.awaitingResponse = true
                if self.pendingToolOutput != nil {
                    self.deliverSpokenAnswer()
                }
            }
        }
        return true
    }

    @MainActor
    private func deliverSpokenAnswer() {
        guard let output = pendingToolOutput else { return }
        pendingToolOutput = nil
        awaitingResponse = false
        let reply = Self.composeSpokenReply(from: output)
        Self.emitSpokenReply(reply, responseID: "mac-sim-2", onEvent: onEvent)
        session.markCompleted(toolOutput: output, spokenReply: reply)
    }

    func setRemoteVolume(_ value: Double) {}
    func diagnose(_ write: @escaping @MainActor (String) -> Void) {}
    @MainActor func close() { task?.cancel() }

    private static func selectMacTool(sessionTools: [String], preferredTool: String?) -> String? {
        let reserved = Set(VoiceDirect.localTools + [VoiceDirect.cancelCurrentTask])
        let macTools = sessionTools.filter { !reserved.contains($0) }
        if let preferredTool, macTools.contains(preferredTool) {
            return preferredTool
        }
        return macTools.first
    }

    @MainActor
    private static func emitSpokenReply(
        _ reply: String,
        responseID: String,
        onEvent: @MainActor ([String: Any]) -> Void
    ) {
        onEvent(["type": "response.created", "response": ["id": responseID]])
        onEvent(["type": "output_audio_buffer.started"])
        onEvent(["type": "response.output_audio_transcript.done", "transcript": reply])
        onEvent(["type": "response.done", "response": ["id": responseID]])
        onEvent(["type": "output_audio_buffer.stopped"])
    }

    private static func composeSpokenReply(from toolOutput: String) -> String {
        if toolOutput.contains("HTTP 401") || toolOutput.localizedCaseInsensitiveContains("unauthorized") {
            return "Mac authorization failed: the token is invalid or revoked, so nothing ran on your Mac."
        }
        if toolOutput.localizedCaseInsensitiveContains("Could not connect to the paired Mac") {
            return "Could not connect to your paired Mac because the Mac service is unreachable."
        }
        if let data = toolOutput.data(using: .utf8),
           let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            let ok = json["ok"] as? Bool ?? false
            if ok {
                let cells = json["cells"] as? [String: Any]
                let a2 = cells?["A2"] as? String ?? ""
                let b2 = cells?["B2"] as? String ?? ""
                let c2 = cells?["C2"] as? String ?? ""
                let d2 = cells?["D2"] as? String ?? ""
                if !a2.isEmpty || !d2.isEmpty {
                    return "Done on your Mac and verified: wrote \(a2), \(b2), \(c2), \(d2) into Numbers."
                }
                if let value = json["value"] as? String {
                    return "Read from your Mac spreadsheet: \(value)."
                }
                return "Done on your Mac: verified."
            }
            if let errorMessage = json["errorMessage"] as? String, !errorMessage.isEmpty {
                return "Mac task failed: \(VoiceDirect.scrubSecrets(errorMessage))"
            }
        }
        if toolOutput.hasPrefix("error:") {
            return VoiceDirect.scrubSecrets(toolOutput)
        }
        return "Mac returned: \(VoiceDirect.scrubSecrets(String(toolOutput.prefix(200))))"
    }
}

private extension VoiceModel {
    func runMacForwardSimulation(configPath: String) async {
        let resolvedURL: URL
        if configPath.hasPrefix("/") {
            resolvedURL = URL(fileURLWithPath: configPath)
        } else {
            resolvedURL = FileManager.default.temporaryDirectory.appendingPathComponent(configPath)
        }
        guard let data = try? Data(contentsOf: resolvedURL),
              let spec = try? JSONDecoder().decode(MacForwardSimulatorSession.Spec.self, from: data) else {
            AppLog.shared.add("voice", "mac sim failed to read spec")
            return
        }

        if spec.clearConfig == true {
            clearMacForward()
        } else if let mcpURL = spec.mcpURL, let token = spec.token {
            do {
                _ = try configureMacForward(endpoint: mcpURL, token: token, label: "SimMac")
            } catch {
                AppLog.shared.add("voice", "mac sim config rejected")
                return
            }
        }

        let simSession = MacForwardSimulatorSession(spec: spec)
        MacForwardSimulatorSession.active = simSession
        muted = true
        await start(microphone: false)
        await simSession.waitUntilCompleted(timeoutSeconds: 30)

        let callSummary = calls.map { call -> [String: Any] in
            [
                "name": call.name,
                "state": call.state == .done ? "done" : (call.state == .failed ? "failed" : "running"),
                "delivered": call.delivered,
                "output": VoiceDirect.scrubSecrets(call.output),
            ]
        }
        let lineSummary = lines.map { line -> [String: Any] in
            [
                "role": "\(line.role)",
                "text": VoiceDirect.scrubSecrets(line.text),
            ]
        }
        let resultPayload: [String: Any] = [
            "sessionTools": simSession.sessionToolNames,
            "registeredMacTools": simSession.snapshot.registeredToolNames,
            "calls": callSummary,
            "spokenReply": simSession.spokenReply ?? "",
            "lines": lineSummary,
            "completed": simSession.completed,
        ]
        if let resultBytes = try? JSONSerialization.data(withJSONObject: resultPayload, options: [.prettyPrinted, .sortedKeys]) {
            try? resultBytes.write(to: URL(fileURLWithPath: spec.resultPath), options: .atomic)
        }
    }
}
#endif

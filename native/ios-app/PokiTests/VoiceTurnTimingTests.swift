import Foundation
import PokiCore
import XCTest
@testable import Poki

private final class DirectVoiceTimingStub: URLProtocol {
    static let baseURL = "https://voice-direct-timing.test/v1"
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "voice-direct-timing.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        respond(body: #"{"value":"ek_direct_timing","model":"gpt-realtime-2.1"}"#)
    }
    override func stopLoading() {}
}

private final class MacToolsBridgeStub: URLProtocol {
    static let address = "http://voice-mac-tools-timing.test/voice/0123456789abcdef"
    private static let lock = NSLock()
    nonisolated(unsafe) static var tapChangesScreen = true
    nonisolated(unsafe) static var tapConfirmsTarget = true
    nonisolated(unsafe) static var readConfirmsTarget = true
    nonisolated(unsafe) static var legacyMode = false
    nonisolated(unsafe) static var tapBridgeMS = 180
    nonisolated(unsafe) static var readBridgeMS = 95
    nonisolated(unsafe) private static var recordedRequests: [[String: Any]] = []

    static var requests: [[String: Any]] { lock.withLock { recordedRequests } }
    static func reset() {
        lock.withLock {
            tapChangesScreen = true
            tapConfirmsTarget = true
            readConfirmsTarget = true
            legacyMode = false
            tapBridgeMS = 180
            readBridgeMS = 95
            recordedRequests.removeAll()
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "voice-mac-tools-timing.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url?.lastPathComponent ?? ""
        let body: String
        if path == "token" {
            body = #"{"value":"ek_mac_bridge","model":"gpt-realtime-2.1","local_tools":["get_ios_version"]}"#
        } else if path == "tool" {
            let json = (try? JSONSerialization.jsonObject(with: request.testHTTPBodyData)) as? [String: Any] ?? [:]
            Self.lock.withLock { Self.recordedRequests.append(json) }
            let name = json["name"] as? String ?? ""
            let checked = json["checked"] as? [String: Any]
            let afterAction = json["after_action"] as? Bool ?? false
            let (changesScreen, tapConfirms, readConfirms, legacy, tapMS, readMS) = Self.lock.withLock {
                (Self.tapChangesScreen, Self.tapConfirmsTarget, Self.readConfirmsTarget, Self.legacyMode, Self.tapBridgeMS, Self.readBridgeMS)
            }
            if legacy {
                body = #"{"call_id":"legacy-1","state":"done","output":"{\"sent\":true,\"screen_change\":\"changed\",\"screen_change_verified\":true}","ms":90,"replayed":false}"#
            } else if name == "tap_text", checked == nil {
                body = #"{"call_id":"t1","state":"check","app":{"bundle_id":"com.apple.calculator","name":"Calculator"},"target":{"text":"7","says":"7"},"ms":45,"action_host":"mac_tools","observation_source":"mac_mcp_accessibility","effective_action":false,"target_confirmed":false,"replayed":false}"#
            } else if name == "tap_text" {
                let change = changesScreen ? "changed" : "unchanged"
                let effective = changesScreen ? "true" : "false"
                let confirmed = (changesScreen && tapConfirms) ? "true" : "false"
                body = #"{"call_id":"t1","state":"done","output":"{\"sent\":true,\"screen_change\":\"\#(change)\",\"screen_change_verified\":true}","ms":\#(tapMS),"action_host":"mac_tools","observation_source":"mac_mcp_action_readback","effective_action":\#(effective),"target_confirmed":\#(confirmed),"replayed":false}"#
            } else if name == "read_screen" {
                let confirmed = (afterAction && readConfirms) ? "true" : "false"
                body = #"{"call_id":"r1","state":"done","output":"{\"source\":\"accessibility\",\"elements\":[{\"role\":\"StaticText\",\"label\":\"7\"}]}","ms":\#(readMS),"action_host":"mac_tools","observation_source":"mac_mcp_accessibility","effective_action":false,"target_confirmed":\#(confirmed),"replayed":false}"#
            } else {
                body = #"{"call_id":"x","state":"done","output":"{\"bundle_id\":\"com.apple.Preferences\",\"foreground_verified\":true}","ms":60,"action_host":"mac_tools","observation_source":"mac_mcp_action_readback","effective_action":true,"target_confirmed":true,"replayed":false}"#
            }
        } else {
            body = "{}"
        }
        respond(body: body)
    }
    override func stopLoading() {}
}

@MainActor
final class VoiceTurnTimingTests: XCTestCase {
    private var storage: IsolatedTestStorage!

    override func setUpWithError() throws {
        try super.setUpWithError()
        storage = try IsolatedTestStorage(prefix: "voice-turn-timing")
        VoiceDirect.setEnabled(false, in: storage.storage)
        AppLog.shared.clear()
        URLProtocol.registerClass(BridgeStub.self)
        URLProtocol.registerClass(DirectVoiceTimingStub.self)
        URLProtocol.registerClass(MacToolsBridgeStub.self)
        MacToolsBridgeStub.reset()
    }

    override func tearDownWithError() throws {
        URLProtocol.unregisterClass(BridgeStub.self)
        URLProtocol.unregisterClass(DirectVoiceTimingStub.self)
        URLProtocol.unregisterClass(MacToolsBridgeStub.self)
        if let storage {
            self.storage = nil
            try storage.tearDown()
        }
        try super.tearDownWithError()
    }

    private func makeHarness(
        time: FakeTime? = nil,
        clearTap: @escaping @MainActor (String, String?, String?) async -> TapClearance = { _, _, _ in .clear },
        phoneTool: @escaping @MainActor (String, String) async -> PhoneAnswer = { _, _ in ("", false, nil) },
        codex: (any SubscriptionVoice)? = nil
    ) -> VoiceHarness {
        VoiceHarness(time: time, codex: codex, storage: storage.storage, setDefaultBridge: false, clearTap: clearTap, phoneTool: phoneTool)
    }

    private func startMutedSession(
        bridge: String? = BridgeStub.address,
        time: FakeTime? = nil,
        clearTap: @escaping @MainActor (String, String?, String?) async -> TapClearance = { _, _, _ in .clear },
        phoneTool: @escaping @MainActor (String, String) async -> PhoneAnswer = { _, _ in ("", false, nil) }
    ) async -> VoiceHarness {
        let h = makeHarness(time: time, clearTap: clearTap, phoneTool: phoneTool)
        if let bridge { XCTAssertTrue(h.voice.setBridge(bridge)) }
        h.voice.muted = true
        await h.voice.start(microphone: false)
        h.link.play(["type": "session.created"])
        return h
    }

    private func calculatorScreen(
        display: String,
        header: String = "",
        changedDisplay: Bool = false,
        extraLine: String? = nil,
        includeButton7: Bool = true,
        tag: String
    ) -> PhoneAnswer {
        var lines = ["app: Calculator (com.apple.calculator)   read: 2026-11-27T01:00:00Z (35 ms)"]
        if !header.isEmpty { lines.append(header) }
        let count = 1 + (extraLine != nil ? 1 : 0) + (includeButton7 ? 1 : 0)
        lines.append("elements (\(count)):")
        lines.append("\(changedDisplay ? "~" : " ")1 StaticText \"\(display)\" [10,10,40,40]")
        if let extraLine { lines.append(extraLine) }
        if includeButton7 { lines.append(" \(extraLine == nil ? 2 : 3) Button \"7\" [10,200,40,40]") }
        return (lines.joined(separator: "\n"), false, Data(tag.utf8))
    }

    private func sayAndTranscribe(_ transcript: String, bytes: Int = 1_200, on h: VoiceHarness) {
        h.voice.say(pcm24k: Data(repeating: 0, count: bytes))
        h.link.playTranscription(transcript)
    }

    private func timingLines() -> [String] { AppLog.shared.lines.filter { $0.contains("[\(VoiceTurnTiming.logArea)]") } }

    private func waitForDelivered(callID: String, on voice: VoiceModel) async {
        await waitForCondition { voice.calls.first(where: { $0.id == callID })?.delivered == true }
    }

    func testPhoneDirectSilentTurnLogsCompleteTimelineAndAnnotations() async throws {
        var provider = CustomProvider(name: "Direct Test", endpoints: [CustomEndpoint(url: DirectVoiceTimingStub.baseURL)], model: "gpt-realtime-2.1")
        provider.liveVoice = true
        CustomProviders.setAll([provider], in: storage.storage)

        let time = FakeTime()
        let h = await startMutedSession(bridge: nil, time: time, phoneTool: { name, _ in
            await time.clock.sleep(.milliseconds(140))
            if name == "look" { return self.calculatorScreen(display: "0", tag: "before") }
            return self.calculatorScreen(display: "7", header: "did: tap \"7\" (sent, 30 ms)\nscreen_changed: true (the elements changed)",
                                         changedDisplay: true, tag: "after")
        })
        defer { h.voice.stop() }

        h.voice.say(pcm24k: Data(repeating: 0, count: 4_800))
        await time.advance(0.08)
        h.link.play(["type": "conversation.item.added", "item": ["role": "user"]],
                    ["type": "conversation.item.input_audio_transcription.completed", "transcript": "Calculator show 7"])
        await time.advance(0.12)
        h.link.playToolCall("c-look", "look", responseID: "r1")
        await time.advance(0.14)
        XCTAssertNil(h.voice.clock.firstEffectiveAction, "look is read-only")
        XCTAssertNil(h.voice.clock.targetConfirmed, "pre-action look showing 0 must not confirm target 7")

        await time.advance(0.10)
        h.link.playToolCall("c-tap", "do", arguments: #"{"actions":[{"tap":2}]}"#, responseID: "r2")
        await time.advance(0.14)
        await time.advance(0.09)
        h.link.playSpokenReply(id: "r3", transcript: "7 is entered.")

        XCTAssertEqual(h.voice.clock.entryRoute, .directEphemeralCredential)
        XCTAssertEqual(h.voice.clock.voiceHost, .phoneDirect)
        XCTAssertEqual(h.voice.clock.actionHost, .phoneLocal)
        XCTAssertEqual(h.voice.clock.observationSource, .phoneTreeAndScreenshot)
        XCTAssertEqual(h.voice.clock.ms(.said), 0)
        XCTAssertEqual(h.voice.clock.ms(.heard), 80)
        XCTAssertEqual(h.voice.clock.ms(.call), 200)
        XCTAssertEqual(h.voice.clock.ms(.firstEffectiveAction), 440)
        XCTAssertEqual(h.voice.clock.ms(.toolDone), 580)
        XCTAssertEqual(h.voice.clock.ms(.targetConfirmed), 580)
        XCTAssertEqual(h.voice.clock.ms(.delivered), 580)
        XCTAssertEqual(h.voice.clock.ms(.spoken), 670)
        XCTAssertEqual(h.voice.clock.phoneLocalMS, 280)
        XCTAssertEqual(h.voice.clock.macToolsMS, 0)
        XCTAssertEqual(h.voice.clock.macToolsRoundtripMS, 0)

        let logs = timingLines()
        assertContainsAll(try XCTUnwrap(logs.first { $0.contains("event=entry_selected") }),
                          ["entry_route=direct_ephemeral_credential", "voice_host=phone_direct", "default_action_host=phone_local"])
        assertContainsAll(try XCTUnwrap(logs.last { $0.contains("event=turn_spoken") }), [
            "flow=voice", "entry_route=direct_ephemeral_credential", "voice_host=phone_direct",
            "action_host=phone_local", "observation_source=phone_tree_and_screenshot",
            "said_ms=0", "heard_ms=80", "call_ms=200", "first_effective_action_ms=440",
            "tool_done_ms=580", "target_confirmed_ms=580", "delivered_ms=580", "spoken_ms=670",
            "phone_local_ms=280", "mac_tools_ms=0", "mac_tools_roundtrip_ms=0",
        ])
    }

    func testVoiceBridgePhoneLocalSilentTurnSeparatesVoiceHostFromActionHost() async throws {
        let time = FakeTime()
        let h = await startMutedSession(time: time, phoneTool: { _, _ in
            await time.clock.sleep(.milliseconds(160))
            return (
                """
                app: Settings (com.apple.Preferences)   read: 2026-11-27T01:00:00Z (60 ms)
                did: launch com.apple.Preferences (sent, 90 ms)
                screen_changed: true (the elements changed)
                elements (1):
                 1 StaticText "Settings" [0,0,100,40]
                """,
                false, Data("settings".utf8)
            )
        })
        defer { h.voice.stop() }

        h.voice.say(pcm24k: Data(repeating: 0, count: 4_800))
        await time.advance(0.06)
        h.link.play(["type": "conversation.item.added", "item": ["role": "user"]])
        await time.advance(0.10)
        h.link.playToolCall("c-open", "do", arguments: #"{"actions":[{"launch":"com.apple.Preferences"}]}"#, responseID: "r1")
        await time.advance(0.16)
        await time.advance(0.09)
        h.link.playSpokenReply(id: "r2", transcript: "Settings is open.")

        XCTAssertEqual(h.voice.clock.entryRoute, .voiceBridge)
        XCTAssertEqual(h.voice.clock.voiceHost, .voiceBridge)
        XCTAssertEqual(h.voice.clock.actionHost, .phoneLocal)
        XCTAssertEqual(h.voice.clock.observationSource, .phoneTreeAndScreenshot)
        XCTAssertEqual(h.voice.clock.ms(.firstEffectiveAction), 160)
        XCTAssertEqual(h.voice.clock.ms(.targetConfirmed), 320)
        XCTAssertEqual(h.voice.clock.ms(.spoken), 410)
        XCTAssertEqual(h.voice.clock.phoneLocalMS, 160)
        XCTAssertEqual(h.voice.clock.macToolsMS, 0)

        let logs = timingLines()
        assertContainsAll(try XCTUnwrap(logs.first { $0.contains("event=entry_selected") }),
                          ["entry_route=voice_bridge", "default_action_host=phone_local"])
        assertContainsAll(try XCTUnwrap(logs.last { $0.contains("event=turn_spoken") }), [
            "entry_route=voice_bridge", "voice_host=voice_bridge", "action_host=phone_local",
            "observation_source=phone_tree_and_screenshot", "said_ms=0", "heard_ms=60",
            "call_ms=160", "first_effective_action_ms=160", "tool_done_ms=320",
            "target_confirmed_ms=320", "delivered_ms=320", "spoken_ms=410",
            "phone_local_ms=160", "mac_tools_ms=0",
        ])
    }

    func testMacToolsTurnAttributesDurationSeparatesRoundtripPassesTargetAndNeverPhoneDirect() async throws {
        let time = FakeTime()
        let approvalEntered = expectation(description: "tap_text reached phone approval check")
        let h = await startMutedSession(bridge: MacToolsBridgeStub.address, time: time, clearTap: { _, _, _ in
            approvalEntered.fulfill()
            await time.clock.sleep(.milliseconds(200))
            return .approved("owner tapped allow")
        })
        defer { h.voice.stop() }

        h.voice.say(pcm24k: Data(repeating: 0, count: 4_800))
        await time.advance(0.05)
        h.link.play(["type": "conversation.item.added", "item": ["role": "user"]],
                    ["type": "conversation.item.input_audio_transcription.completed", "transcript": "Calculator show 7"])
        await time.advance(0.07)
        h.link.playToolCall("t1", "tap_text", arguments: #"{"text":"7"}"#, responseID: "r1")
        await fulfillment(of: [approvalEntered], timeout: 2)
        await time.advance(0.20)
        await waitForCondition { h.voice.clock.delivered != nil }
        await time.advance(0.08)
        h.link.playSpokenReply(id: "r2", transcript: "Tapped 7.")

        let targetPayload = try XCTUnwrap(try XCTUnwrap(MacToolsBridgeStub.requests.last)["target_condition"] as? [String: Any])
        XCTAssertEqual(targetPayload["kind"] as? String, "screen_text")
        XCTAssertEqual(targetPayload["expected"] as? String, "7")
        XCTAssertEqual(targetPayload["app"] as? String, "Calculator")

        XCTAssertEqual(h.voice.clock.entryRoute, .voiceBridge)
        XCTAssertEqual(h.voice.clock.voiceHost, .voiceBridge)
        XCTAssertEqual(h.voice.clock.actionHost, .macTools)
        XCTAssertEqual(h.voice.clock.observationSource, .macMCPActionReadback)
        XCTAssertEqual(h.voice.clock.phoneLocalMS, 0)
        XCTAssertEqual(h.voice.clock.macToolsMS, 225)
        XCTAssertLessThan(h.voice.clock.macToolsRoundtripMS, 200, "phone approval wait must not be charged to Mac roundtrip")
        XCTAssertEqual(h.voice.clock.ms(.call), 120)
        XCTAssertEqual(h.voice.clock.ms(.firstEffectiveAction), 320)
        XCTAssertNotNil(h.voice.clock.ms(.targetConfirmed))

        let logs = timingLines()
        XCTAssertTrue(try XCTUnwrap(logs.first { $0.contains("event=entry_selected") }).contains("default_action_host=mac_tools"))
        assertContainsAll(try XCTUnwrap(logs.last { $0.contains("event=action_end") }), ["action_host=mac_tools", "bridge_ms=225", "roundtrip_ms="])
        let spoken = try XCTUnwrap(logs.last { $0.contains("event=turn_spoken") })
        assertContainsAll(spoken, ["voice_host=voice_bridge", "action_host=mac_tools", "observation_source=mac_mcp_action_readback",
                                   "phone_local_ms=0", "mac_tools_ms=225", "mac_tools_roundtrip_ms="])
        XCTAssertFalse(spoken.contains("phone_direct"), spoken)
    }

    func testLegacyMacBridgeWithoutClassificationFieldsFailsClosed() async throws {
        MacToolsBridgeStub.legacyMode = true
        let h = await startMutedSession(bridge: MacToolsBridgeStub.address)
        defer { h.voice.stop() }
        sayAndTranscribe("Calculator show 7", on: h)
        await h.time.advance(0.10)
        h.link.playToolCall("legacy-1", "tap_text", arguments: #"{"text":"7"}"#, responseID: "r1")
        await waitForDelivered(callID: "legacy-1", on: h.voice)

        XCTAssertEqual(h.voice.clock.actionHost, .macTools)
        XCTAssertEqual(h.voice.clock.macToolsMS, 90)
        XCTAssertEqual(h.voice.clock.phoneLocalMS, 0)
        XCTAssertEqual(h.voice.clock.observationSource, .none, "legacy Mac bridge without classification fields must fail closed")
        XCTAssertNil(h.voice.clock.firstEffectiveAction, "legacy Mac bridge without effective_action must fail closed")
        XCTAssertNil(h.voice.clock.targetConfirmed, "legacy Mac bridge without target_confirmed must fail closed")
    }

    func testPhoneCalculatorTarget7RejectsUnconfirmedTouchAndWrongScreen9() async throws {
        let time = FakeTime()
        var step = 0
        let h = await startMutedSession(time: time, phoneTool: { _, _ in
            step += 1
            await time.clock.sleep(.milliseconds(50))
            switch step {
            case 1: return self.calculatorScreen(display: "9", tag: "pre-9")
            case 2: return ("not_sent: element 9 is not in the latest read; nothing was sent.", true, nil)
            case 3:
                return self.calculatorScreen(
                    display: "9",
                    header: "did: tap \"7\" (sent, 20 ms)\nscreen_changed: false (the elements and the picture are the same)\ntouch effect: unconfirmed (sent reports the input request, not the app's response).",
                    tag: "unconfirmed"
                )
            case 4: return self.calculatorScreen(display: "9", tag: "still-9")
            case 5:
                return self.calculatorScreen(
                    display: "9", header: "did: tap \"9\" (sent, 20 ms)\nscreen_changed: true (the elements changed)",
                    changedDisplay: true, extraLine: "+2 StaticText \"Error\" [10,55,40,20]", tag: "changed-wrong"
                )
            case 6: return self.calculatorScreen(display: "9", tag: "post-still-9")
            case 7, 8:
                let display = step == 7 ? "7.5" : "7,5"
                return self.calculatorScreen(display: display, tag: display)
            default: return self.calculatorScreen(display: "7", tag: "verified-7")
            }
        })
        defer { h.voice.stop() }
        sayAndTranscribe("Calculator show 7", on: h)

        @MainActor func runToolCall(_ id: String, _ name: String, _ args: String) async {
            await time.advance(0.05)
            h.link.playToolCall(id, name, arguments: args, responseID: "resp-\(id)")
            await time.advance(0.05)
        }

        await runToolCall("c1", "look", "{}")
        XCTAssertNil(h.voice.clock.firstEffectiveAction)
        XCTAssertNil(h.voice.clock.targetConfirmed, "pre-action look showing 9 must not confirm target 7")

        await runToolCall("c2", "do", #"{"actions":[{"tap":9}]}"#)
        XCTAssertNil(h.voice.clock.firstEffectiveAction, "not_sent refusal must not count as effective")
        XCTAssertNil(h.voice.clock.targetConfirmed)

        await runToolCall("c3", "do", #"{"actions":[{"tap":2}]}"#)
        XCTAssertNil(h.voice.clock.firstEffectiveAction, "touch effect: unconfirmed with screen_changed: false must not count as effective")
        XCTAssertNil(h.voice.clock.targetConfirmed)

        await runToolCall("c4", "look", "{}")
        XCTAssertNil(h.voice.clock.targetConfirmed, "read showing 9 after an unconfirmed touch must not confirm target 7")

        await runToolCall("c5", "do", #"{"actions":[{"tap":2}]}"#)
        XCTAssertNotNil(h.voice.clock.firstEffectiveAction, "verified screen_changed: true counts as first effective action")
        XCTAssertNil(h.voice.clock.targetConfirmed, "screen showing display 9 alongside keypad button 7 must not confirm target 7")

        for (id, reason) in [("c6", "post-action read still showing 9"), ("c7", "display 7.5"), ("c8", "display 7,5")] {
            await runToolCall(id, "look", "{}")
            XCTAssertNil(h.voice.clock.targetConfirmed, "\(reason) must not confirm target 7")
        }

        await runToolCall("c9", "look", "{}")
        let firstConfirmedMS = try XCTUnwrap(h.voice.clock.ms(.targetConfirmed), "post-action independent read showing display 7 confirms target 7")
        XCTAssertEqual(h.voice.clock.observationSource, .phoneTreeAndScreenshot)

        await runToolCall("c10", "look", "{}")
        XCTAssertEqual(h.voice.clock.ms(.targetConfirmed), firstConfirmedMS, "follow-up read-only look must preserve the first target_confirmed timestamp")
        XCTAssertEqual(timingLines().filter { $0.contains("event=target_confirmed") }.count, 1)
    }

    func testPhoneSettingsEntryDoesNotConfirmBatteryPageUntilItsTitleIsRead() async throws {
        let time = FakeTime()
        var step = 0
        let h = await startMutedSession(time: time, phoneTool: { _, _ in
            step += 1
            await time.clock.sleep(.milliseconds(50))
            let title = step < 3 ? "Settings" : "Battery"
            let actionHeader = step == 1 ? "screen_changed: true (the elements changed)" : ""
            return (
                """
                app: Settings (com.apple.Preferences)   read: 2026-11-27T01:00:00Z (35 ms)
                \(actionHeader)
                elements (2):
                 1 Heading "\(title)" [10,10,80,40]
                 2 Button "Battery" [10,200,80,40]
                """,
                false, Data(title.utf8)
            )
        })
        defer { h.voice.stop() }
        sayAndTranscribe("Open battery settings", on: h)

        for (index, name, args) in [(1, "open_app", #"{"page":"battery"}"#), (2, "look", "{}"), (3, "look", "{}"), (4, "look", "{}")] {
            await time.advance(0.05)
            h.link.playToolCall("battery-\(index)", name, arguments: args, responseID: "battery-\(index)")
            await time.advance(0.05)
            XCTAssertNotNil(h.voice.clock.firstEffectiveAction)
            if index < 3 { XCTAssertNil(h.voice.clock.targetConfirmed, "the Battery entry on Settings must not confirm entering Battery") }
            else { XCTAssertNotNil(h.voice.clock.targetConfirmed, "the Battery page title confirms the target after the action") }
        }
        XCTAssertEqual(timingLines().filter { $0.contains("event=first_effective_action") }.count, 1)
        XCTAssertEqual(timingLines().filter { $0.contains("event=target_confirmed") }.count, 1)
    }

    func testMacToolsUnchangedTapIsNotEffectiveAndPostActionReadConfirmsTarget() async throws {
        MacToolsBridgeStub.tapChangesScreen = false
        let h = await startMutedSession(bridge: MacToolsBridgeStub.address)
        defer { h.voice.stop() }
        sayAndTranscribe("Calculator show 7", on: h)

        await h.time.advance(0.10)
        h.link.playToolCall("t1", "tap_text", arguments: #"{"text":"7"}"#, responseID: "r1")
        await waitForDelivered(callID: "t1", on: h.voice)
        XCTAssertNil(h.voice.clock.firstEffectiveAction, "unchanged Mac tap must not set first_effective_action")
        XCTAssertNil(h.voice.clock.targetConfirmed)

        MacToolsBridgeStub.tapChangesScreen = true
        MacToolsBridgeStub.tapConfirmsTarget = false
        await h.time.advance(0.05)
        h.link.playToolCall("t2", "tap_text", arguments: #"{"text":"7"}"#, responseID: "r2")
        await waitForDelivered(callID: "t2", on: h.voice)
        XCTAssertEqual(h.voice.clock.ms(.firstEffectiveAction), 150)
        XCTAssertNil(h.voice.clock.targetConfirmed)

        await h.time.advance(0.06)
        h.link.playToolCall("r1", "read_screen", responseID: "r3")
        await waitForDelivered(callID: "r1", on: h.voice)
        XCTAssertEqual(try XCTUnwrap(MacToolsBridgeStub.requests.last)["after_action"] as? Bool, true)
        XCTAssertEqual(h.voice.clock.ms(.targetConfirmed), 210)
        XCTAssertEqual(h.voice.clock.observationSource, .macMCPAccessibility)
        XCTAssertEqual(h.voice.clock.phoneLocalMS, 0)
    }

    func testUntargetedReadAndGetIOSVersionFailClosedUnlessRequested() async throws {
        let h = await startMutedSession(phoneTool: { _, _ in
            self.calculatorScreen(display: "9", includeButton7: false, tag: "screen")
        })
        defer { h.voice.stop() }

        sayAndTranscribe("Check something", on: h)
        h.link.playToolCall("v1", "get_ios_version", responseID: "r1")
        await h.time.settle()
        XCTAssertNil(h.voice.clock.targetConfirmed, "get_ios_version must fail closed when no device_info target was requested")

        h.link.playToolCall("l1", "look", responseID: "r2")
        await h.time.settle()
        XCTAssertNil(h.voice.clock.targetConfirmed, "look must fail closed when no screen_read target was requested")

        sayAndTranscribe("What iOS version is this phone running?", on: h)
        h.link.playToolCall("v2", "get_ios_version", responseID: "r3")
        await h.time.settle()
        XCTAssertNotNil(h.voice.clock.targetConfirmed)
        XCTAssertEqual(h.voice.clock.observationSource, .phoneDeviceInfo)
    }

    func testDictationEmptyPlanDoesNotFabricateEffectiveActionOrConfirmation() async throws {
        let keys = ["chat.provider", "chat.customURL", "chat.customModel", "custom.providers", "chat.customProvider", "chat.model.custom"]
        let saved = Dictionary(uniqueKeysWithValues: keys.map { ($0, UserDefaults.standard.object(forKey: $0)) })
        defer { for key in keys { UserDefaults.standard.set(saved[key] ?? nil, forKey: key) } }

        let server = try FakeCompletions(replies: [
            FakeCompletions.tool("report_plan", ["steps": ["Check Calculator"], "currentStep": 1]),
            FakeCompletions.text("I made a plan without touching the phone."),
        ])
        ModelKeys.customURL = "http://127.0.0.1:\(server.port)/v1"
        ModelKeys.customModel = "fake-model"
        ModelKeys.selectedProvider = .custom

        let automation = FakeAutomation()
        let app = AppModel(launcher: FakeLauncher(), pairer: FakePairing(), automation: automation, transport: SessionScreenTransport(session: automation))
        let chat = ChatModel(app: app, kind: .poki)
        await withIsolatedAskPoki(app: app, chat: chat) {
            storage.defaults.set(ModelProvider.anthropic.rawValue, forKey: "chat.provider")
            let h = makeHarness()
            h.voice.muted = true
            let dictation = Dictation()
            h.voice.activateDictation(dictation, listen: {})
            await h.voice.finishDictation(dictation) { "Calculator show 7" }.value

            XCTAssertEqual(h.voice.clock.entryRoute, .dictationChatTTS)
            XCTAssertEqual(h.voice.clock.voiceHost, .phoneDirect)
            XCTAssertEqual(h.voice.clock.actionHost, .none, "plan-only chat turn must not attribute phone_local action host")
            XCTAssertEqual(h.voice.clock.observationSource, .phoneChatLoop)
            XCTAssertEqual(h.voice.clock.phoneLocalMS, 0)
            XCTAssertNil(h.voice.clock.firstEffectiveAction, "empty plan card must not fabricate first_effective_action")
            XCTAssertNil(h.voice.clock.targetConfirmed, "empty plan card must not fabricate target_confirmed")
            XCTAssertNotNil(h.voice.clock.spoken)
            h.voice.stop()
        }
    }

    func testLateTranscriptDuringPhoneToolStillConfirmsTarget() async throws {
        let time = FakeTime()
        let h = await startMutedSession(time: time, phoneTool: { _, _ in
            await time.clock.sleep(.milliseconds(120))
            return self.calculatorScreen(display: "7", header: "did: tap \"7\" (sent, 20 ms)\nscreen_changed: true (the elements changed)",
                                         changedDisplay: true, tag: "after-7")
        })
        defer { h.voice.stop() }
        h.voice.say(pcm24k: Data(repeating: 0, count: 1_200))
        await time.advance(0.05)
        h.link.play(["type": "conversation.item.added", "item": ["role": "user"]])
        h.link.playToolCall("c-late", "do", arguments: #"{"actions":[{"tap":2}]}"#, responseID: "r1")
        await time.advance(0.04)
        h.link.play(["type": "conversation.item.input_audio_transcription.completed", "transcript": "Calculator show 7"])
        await time.advance(0.08)

        XCTAssertEqual(h.voice.clock.ms(.firstEffectiveAction), 50)
        XCTAssertEqual(h.voice.clock.ms(.targetConfirmed), 170)
    }

    func testRealEntryRoutesViaVoiceModelCoverAllFourRoutesAndCodexTurn() async throws {
        var provider = CustomProvider(name: "Direct Route", endpoints: [CustomEndpoint(url: DirectVoiceTimingStub.baseURL)], model: "gpt-realtime-2.1")
        provider.liveVoice = true
        CustomProviders.setAll([provider], in: storage.storage)
        let time = FakeTime()
        let direct = makeHarness(time: time)
        direct.voice.muted = true
        await direct.voice.start(microphone: false)
        XCTAssertTrue(timingLines().contains { $0.contains("event=entry_selected") && $0.contains("entry_route=direct_ephemeral_credential") && $0.contains("voice_host=phone_direct") })
        direct.voice.stop()

        CustomProviders.setAll([], in: storage.storage)
        AppLog.shared.clear()
        let bridge = makeHarness(time: time)
        bridge.voice.muted = true
        XCTAssertTrue(bridge.voice.setBridge(BridgeStub.address))
        await bridge.voice.start(microphone: false)
        XCTAssertTrue(timingLines().contains { $0.contains("event=entry_selected") && $0.contains("entry_route=voice_bridge") && $0.contains("voice_host=voice_bridge") })
        bridge.voice.stop()

        _ = try storage.seedCodexCredential()
        storage.defaults.set(ModelProvider.chatgpt.rawValue, forKey: "chat.provider")
        AppLog.shared.clear()
        let codex = FakeSubscriptionVoice()
        let codexH = makeHarness(time: time, phoneTool: { _, _ in
            await time.clock.sleep(.milliseconds(90))
            return ("app: Settings (com.apple.Preferences)   read: 2026-11-27T01:00:00Z (30 ms)\nelements (1):\n 1 StaticText \"Settings\" [0,0,100,40]", false, Data("settings".utf8))
        }, codex: codex)
        codexH.voice.muted = true
        await codexH.voice.start(microphone: true)
        XCTAssertTrue(timingLines().contains {
            $0.contains("event=entry_selected") && $0.contains("entry_route=chatgpt_responses")
                && $0.contains("voice_host=phone_direct") && $0.contains("transport=codex_live")
        })
        codex.userSaid("Open Settings")
        await time.advance(0.05)
        async let toolAnswer = codex.callTool("open_app", #"{"app":"Settings"}"#)
        await time.advance(0.09)
        let toolResult = await toolAnswer
        XCTAssertEqual(toolResult?.failed, false)
        codexH.link.remoteSpeech = true
        await time.advance(0.20)
        XCTAssertEqual(codexH.voice.clock.entryRoute, .chatgptResponses)
        XCTAssertEqual(codexH.voice.clock.voiceHost, .phoneDirect)
        XCTAssertEqual(codexH.voice.clock.actionHost, .phoneLocal)
        XCTAssertEqual(codexH.voice.clock.ms(.firstEffectiveAction), 50)
        XCTAssertEqual(codexH.voice.clock.ms(.targetConfirmed), 140)
        XCTAssertNotNil(codexH.voice.clock.spoken)
        codexH.voice.stop()

        let dictationH = makeHarness(time: time)
        dictationH.voice.muted = true
        for (providerKind, expectedRoute, expectedTransport) in [
            (ModelProvider.chatgpt, "chatgpt_responses", "responses"),
            (ModelProvider.anthropic, "dictation_chat_tts", "dictation"),
        ] {
            storage.defaults.set(providerKind.rawValue, forKey: "chat.provider")
            AppLog.shared.clear()
            dictationH.voice.activateDictation(Dictation(), listen: {})
            XCTAssertTrue(timingLines().contains {
                $0.contains("event=entry_selected") && $0.contains("entry_route=\(expectedRoute)") && $0.contains("transport=\(expectedTransport)")
            })
            dictationH.voice.stop()
        }

        let custom = VoiceAccount.custom(UUID())
        XCTAssertEqual(
            VoiceEntryRoute.resolve(usesChatGPTSubscription: true, directAccount: .openai, hasDirectKey: true, hasBridge: true, canDictate: true, microphone: true, chatProvider: .chatgpt, chatGPTSignedIn: true, rehearsing: false),
            .chatgptResponses
        )
        XCTAssertEqual(
            VoiceEntryRoute.resolve(usesChatGPTSubscription: false, directAccount: custom, hasDirectKey: true, hasBridge: true, canDictate: true, microphone: true, chatProvider: .anthropic, chatGPTSignedIn: false, rehearsing: false),
            .directEphemeralCredential
        )
        XCTAssertNil(
            VoiceEntryRoute.resolve(usesChatGPTSubscription: false, directAccount: nil, hasDirectKey: false, hasBridge: false, canDictate: true, microphone: false, chatProvider: .chatgpt, chatGPTSignedIn: true, rehearsing: false)
        )
    }

    func testTimingMetadataStaysOutOfToolReceiptAndPrompts() async throws {
        let rawOutput = "Settings is open"
        let h = await startMutedSession(phoneTool: { _, _ in (rawOutput, false, nil) })
        defer { h.voice.stop() }
        h.voice.say(pcm24k: Data(repeating: 0, count: 1_200))
        h.link.playToolCall("c1", "do", arguments: #"{"actions":[{"tap":1}]}"#, responseID: "r1")
        await h.time.settle()

        let sentOutput = try XCTUnwrap(h.link.toolOutput(forCallID: "c1"))
        let parts = sentOutput.components(separatedBy: "\n")
        XCTAssertEqual(parts.first, rawOutput)
        XCTAssertEqual(parts.count, 2)
        XCTAssertNotNil(parts.last?.range(of: #"^result: goal=\S+ status=\w+ evidence=\S+$"#, options: .regularExpression))
        let realtimePrompt = try XCTUnwrap(VoiceDirect.session(in: storage.storage)["instructions"] as? String)
        for prompt in [realtimePrompt, VoiceDirect.codexFrontendInstructions, VoiceDirect.codexBackendInstructions] {
            for forbidden in ["voice_host", "action_host", "observation_source", "first_effective_action", "target_confirmed"] {
                XCTAssertFalse(prompt.contains(forbidden), "prompt must not contain \(forbidden)")
            }
        }
    }
}

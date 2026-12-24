import Foundation
import XCTest
@testable import Poki

final class ChatContinuationTests: XCTestCase {
    private var savedModelSettings: [String: Any?] = [:]
    private static let modelSettingKeys = [
        "chat.provider",
        "chat.customURL",
        "chat.customModel",
        "custom.providers",
        "chat.customProvider",
        "chat.model.custom",
    ]

    override func setUp() async throws {
        for key in Self.modelSettingKeys {
            savedModelSettings[key] = UserDefaults.standard.object(forKey: key)
        }
    }

    override func tearDown() async throws {
        for key in Self.modelSettingKeys {
            UserDefaults.standard.set(savedModelSettings[key] ?? nil, forKey: key)
        }
    }

    private func makeSession(
        id: String,
        task: String,
        outcome: SavedSession.Outcome,
        updatedOffset: TimeInterval = 0,
        extraEntries: [ChatEntry] = []
    ) -> SavedSession {
        let time = Date(timeIntervalSinceReferenceDate: 800_000_000 + updatedOffset)
        let entries = [ChatEntry(.you(task, delivered: true))] + extraEntries
        return SavedSession(
            id: id,
            kind: .poki,
            client: nil,
            title: task,
            started: time,
            updated: time,
            live: false,
            outcome: outcome,
            entries: entries,
            calls: []
        )
    }

    func testCompleteInstructionsStartingWithContinuationPrefixesResolveAsNewTaskAndStayResumable() {
        let currentDone = makeSession(
            id: "current-done",
            task: "整理 iPhone 桌面，打开 Launcher 创建样板",
            outcome: .done,
            updatedOffset: 400
        )
        let currentStopped = makeSession(
            id: "current-stopped",
            task: "整理 iPhone 桌面，打开 Launcher 创建样板",
            outcome: .stopped,
            updatedOffset: 300
        )
        let unrelatedDining = makeSession(
            id: "unrelated-dining",
            task: "帮我点一份午餐",
            outcome: .stopped,
            updatedOffset: 200
        )
        let shortWeChat = makeSession(
            id: "old-wechat",
            task: "打开微信",
            outcome: .stopped,
            updatedOffset: 100
        )
        let shortLauncher = makeSession(
            id: "old-launcher",
            task: "打开 Launcher",
            outcome: .stopped,
            updatedOffset: 50
        )
        let sessions = [currentDone, currentStopped, unrelatedDining, shortWeChat, shortLauncher]

        let completeInstructions = [
            "继续执行尚未完成的 V2 桌面整理。这是实际操作请求。打开 Launcher，复用已有的超大号样板，将 ChatGPT 添加到第 1 行第 1 列并保存，然后处理剩余入口。",
            "继续执行桌面整理。打开 Launcher，添加 ChatGPT 并保存",
            "接着在当前页面添加下一个 App……",
            "继续执行：打开微信给 XX 发消息",
            "继续执行: 打开微信给 XX 发消息",
            "繼續執行：打開微信給媽媽發訊息",
            "继续，打开微信给张三发消息",
            "继续执行，先打开设置再关闭蓝牙",
            "继续执行\n打开 Launcher 并添加 ChatGPT",
            "继续把刚才那个文件导出到桌面…",
            "继续把刚才那个任务里的照片发给妈妈",
            "继续往下翻 20 条消息",
            "恢复网络设置，打开设置重置网络",
            "Continue organizing the home screen. Open Launcher and add ChatGPT.",
            "continue doing the home screen cleanup",
            "continue doing the photo export in Files and save it to Desktop",
            "Continue: open Settings and turn off Bluetooth",
            "continue to open Safari and search flights",
            "resume editing the draft in Mail and send it to Alice",
            "keep going down the inbox and archive unread newsletters",
            "go on and tap Confirm in Safari",
            "carry on adding the remaining apps to the folder",
            "pick up the coffee order in Starbucks and pay",
            "Continue this morning's task: open Launcher and add ChatGPT.",
        ]

        let contexts: [(label: String, current: String, choices: [String]?)] = [
            ("active-done", currentDone.id, nil),
            ("active-stopped", currentStopped.id, nil),
            ("new-conversation", "brand-new", nil),
            ("after-clarify-choices", "brand-new", [unrelatedDining.id, shortWeChat.id]),
        ]

        for instruction in completeInstructions {
            XCTAssertFalse(
                ChatContinuation.isRequest(instruction),
                "Complete instruction must not be classified as a bare continuation request: \(instruction)"
            )
            let saved = makeSession(id: "saved", task: instruction, outcome: .interrupted)
            XCTAssertEqual(
                saved.continuationTask,
                instruction,
                "Complete instruction starting with a continuation prefix must stay resumable as continuationTask: \(instruction)"
            )
            for context in contexts {
                let resolution = ChatContinuation.resolve(
                    instruction,
                    current: context.current,
                    choices: context.choices,
                    sessions: sessions
                )
                guard case .newTask = resolution else {
                    XCTFail("Expected .newTask for [\(context.label)] \(instruction), got \(resolution)")
                    continue
                }
            }
        }
    }

    func testBareAndUnderspecifiedContinuationsKeepResumeAndClarificationRouting() {
        let safari = makeSession(
            id: "safari",
            task: "Inspect Safari preferences",
            outcome: .stopped,
            updatedOffset: 200
        )
        let taskB = makeSession(
            id: "task-b",
            task: "Task B",
            outcome: .interrupted,
            updatedOffset: 100
        )
        let finished = makeSession(
            id: "finished",
            task: "Check battery level",
            outcome: .done,
            updatedOffset: 300
        )
        let singleStopped = [finished, safari]
        let multipleStopped = [finished, safari, taskB]

        let bareContinuations = [
            "继续",
            "继续！",
            "繼續",
            "继续执行",
            "继续执行。",
            "继续执行...",
            "继续执行…",
            "繼續執行",
            "接着做",
            "接著做",
            "继续任务",
            "繼續任務",
            "继续刚才的任务",
            "繼續剛才的任務",
            "继续上次的任务",
            "continue",
            "Continue!",
            "resume",
            "resume...",
            "carry on",
            "go on",
            "keep going",
            "pick up",
            "continue the task",
            "resume the task",
        ]

        for phrase in bareContinuations {
            XCTAssertTrue(ChatContinuation.isRequest(phrase), "Expected continuation request: \(phrase)")

            guard case .resume(let currentResumed) = ChatContinuation.resolve(
                phrase, current: safari.id, choices: nil, sessions: multipleStopped
            ) else {
                XCTFail("Expected current stopped session to resume for: \(phrase)")
                continue
            }
            XCTAssertEqual(currentResumed.id, safari.id, phrase)

            guard case .newTask = ChatContinuation.resolve(
                phrase, current: finished.id, choices: nil, sessions: multipleStopped
            ) else {
                XCTFail("Expected non-stopped current conversation to continue in place for: \(phrase)")
                continue
            }

            guard case .resume(let soleResumed) = ChatContinuation.resolve(
                phrase, current: "brand-new", choices: nil, sessions: singleStopped
            ) else {
                XCTFail("Expected sole stopped session to resume from a new conversation for: \(phrase)")
                continue
            }
            XCTAssertEqual(soleResumed.id, safari.id, phrase)

            guard case .clarify(let candidates) = ChatContinuation.resolve(
                phrase, current: "brand-new", choices: nil, sessions: multipleStopped
            ) else {
                XCTFail("Expected clarification with multiple stopped tasks for: \(phrase)")
                continue
            }
            XCTAssertEqual(candidates.map(\.id), [safari.id, taskB.id], phrase)
        }

        let underspecifiedReferences = [
            "继续早晨的任务",
            "继续早上的任务",
            "繼續早上的任務",
            "continue this morning’s task",
            "继续那个没有记录的任务",
            "继续昨天的任务",
            "继续执行早上的任务",
            "resume yesterday's task",
            "continue that earlier task",
            "resume the unrecorded task",
        ]

        for phrase in underspecifiedReferences {
            XCTAssertTrue(ChatContinuation.isRequest(phrase), "Expected prior-task reference: \(phrase)")
            for current in [safari.id, "brand-new"] {
                guard case .clarify(let candidates) = ChatContinuation.resolve(
                    phrase, current: current, choices: nil, sessions: singleStopped
                ) else {
                    XCTFail("Expected .clarify for underspecified reference \(phrase) in current=\(current)")
                    continue
                }
                XCTAssertEqual(candidates.map(\.id), [safari.id], phrase)
            }
        }

        let namedSelections: [(String, String, [String]?, String)] = [
            ("继续 Inspect Safari preferences", "brand-new", nil, safari.id),
            ("resume Task B", "brand-new", nil, taskB.id),
            ("1", "brand-new", [safari.id, taskB.id], safari.id),
            ("第一个", "brand-new", [safari.id, taskB.id], safari.id),
            ("the first one", "brand-new", [safari.id, taskB.id], safari.id),
            ("2", "brand-new", [safari.id, taskB.id], taskB.id),
            ("第二个", "brand-new", [safari.id, taskB.id], taskB.id),
            ("the second one", "brand-new", [safari.id, taskB.id], taskB.id),
            ("Inspect Safari preferences", "brand-new", [safari.id, taskB.id], safari.id),
        ]

        for (input, current, choices, expectedID) in namedSelections {
            guard case .resume(let selected) = ChatContinuation.resolve(
                input, current: current, choices: choices, sessions: multipleStopped
            ) else {
                XCTFail("Expected .resume(\(expectedID)) for: \(input)")
                continue
            }
            XCTAssertEqual(selected.id, expectedID, input)
        }

        let withBareFollowUps = makeSession(
            id: "with-followups",
            task: "Inspect Safari preferences",
            outcome: .stopped,
            extraEntries: [
                ChatEntry(.you("继续", delivered: true)),
                ChatEntry(.you("继续执行", delivered: true)),
                ChatEntry(.you("继续早上的任务", delivered: true)),
                ChatEntry(.you("resume", delivered: true)),
            ]
        )
        XCTAssertEqual(withBareFollowUps.continuationTask, "Inspect Safari preferences")
    }

    @MainActor
    func testChatModelExecutesCompleteContinuationPrefixedInstructionsWithoutClarifying() async throws {
        let isolated = try IsolatedTestStorage(prefix: "continuation-intent")
        defer { try? isolated.tearDown() }

        let folder = isolated.storage.codexHome.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        isolated.storage.defaults.set(true, forKey: SessionStore.archivedEarlierKey)

        let currentDesktop = makeSession(
            id: "current-desktop",
            task: "整理 iPhone 桌面，打开 Launcher 创建样板",
            outcome: .done,
            updatedOffset: 300,
            extraEntries: [ChatEntry(.poki("已创建超大号样板。"))]
        )
        let unrelatedDining = makeSession(
            id: "unrelated-dining",
            task: "帮我点一份午餐",
            outcome: .stopped,
            updatedOffset: 200,
            extraEntries: [ChatEntry(.poki("Stopped."))]
        )
        let shortWeChat = makeSession(
            id: "old-wechat",
            task: "打开微信",
            outcome: .stopped,
            updatedOffset: 100,
            extraEntries: [ChatEntry(.poki("Stopped."))]
        )
        let encoder = JSONEncoder()
        for session in [currentDesktop, unrelatedDining, shortWeChat] {
            try encoder.encode(session).write(to: folder.appendingPathComponent("\(session.id).json"))
        }

        let store = SessionStore(folder: folder, defaults: isolated.storage.defaults)
        let server = try FakeCompletions(replies: [
            FakeCompletions.text("Desktop step executed."),
            FakeCompletions.text("WeChat message executed."),
            FakeCompletions.text("English instruction executed."),
        ])
        ModelKeys.customURL = "http://127.0.0.1:\(server.port)/v1"
        ModelKeys.customModel = "fake-model"
        ModelKeys.selectedProvider = .custom

        let app = AppModel(
            launcher: FakeLauncher(),
            pairer: FakePairing(),
            automation: FakeAutomation(),
            requiresDiskImageCheck: false,
            storage: isolated.storage
        )
        let chat = ChatModel(app: app, store: store)
        defer {
            chat.stop()
            store.flush()
        }

        func waitForIdle(_ label: String) async {
            let idle = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !chat.running }, object: nil)
            idle.expectationDescription = label
            await fulfillment(of: [idle], timeout: 10)
        }

        func requestPayload(at index: Int) throws -> String {
            let request = try XCTUnwrap(server.requests.dropFirst(index).first)
            let data = try JSONSerialization.data(withJSONObject: request)
            return String(decoding: data, as: UTF8.self)
        }

        // 1. Original conversation: complete instruction starting with "继续执行" executes directly.
        chat.restore(try XCTUnwrap(store.session(currentDesktop.id)))
        let issuePrompt = "继续执行尚未完成的 V2 桌面整理。这是实际操作请求。打开 Launcher，复用已有的超大号样板，将 ChatGPT 添加到第 1 行第 1 列并保存，然后处理剩余入口。"
        chat.send(issuePrompt)
        await waitForIdle("original conversation complete instruction finishes")

        XCTAssertEqual(chat.sessionID, currentDesktop.id, "Must stay in the active conversation")
        XCTAssertEqual(server.requests.count, 1, "Complete instruction must reach the model without clarifying")
        XCTAssertFalse(
            chat.entries.contains { if case .poki(let text) = $0.kind { text.contains("Which task") } else { false } },
            "Complete instruction must not trigger the historical task picker"
        )
        XCTAssertTrue(try requestPayload(at: 0).contains("打开 Launcher"))

        // 2. New conversation with an unrelated short stopped task ("打开微信"): must not clarify or hijack.
        chat.newConversation()
        let freshID = chat.sessionID
        let weChatPrompt = "继续执行：打开微信给妈妈发消息说今晚回家吃饭"
        chat.send(weChatPrompt)
        await waitForIdle("new conversation complete instruction finishes")

        XCTAssertEqual(chat.sessionID, freshID, "Must not hijack to the unrelated old WeChat session")
        XCTAssertEqual(server.requests.count, 2, "New-conversation complete instruction must reach the model")
        XCTAssertTrue(try requestPayload(at: 1).contains("打开微信给妈妈发消息说今晚回家吃饭"))

        // 3. Bare "继续执行" still clarifies with multiple stopped tasks, and a following complete English instruction runs directly.
        chat.newConversation()
        let clarifyID = chat.sessionID
        chat.send("继续执行")
        XCTAssertFalse(chat.running, "Bare continuation with multiple stopped tasks must ask before calling the model")
        XCTAssertEqual(server.requests.count, 2, "Clarification must not invoke the model")
        XCTAssertEqual(chat.entries.last?.continuationChoices, [unrelatedDining.id, shortWeChat.id])

        let englishPrompt = "Continue organizing the home screen. Open Launcher and add ChatGPT."
        chat.send(englishPrompt)
        await waitForIdle("post-clarify complete instruction finishes")

        XCTAssertEqual(chat.sessionID, clarifyID, "Post-clarify complete instruction must stay in the active conversation")
        XCTAssertEqual(server.requests.count, 3, "Complete instruction after a task picker must reach the model")
        XCTAssertTrue(try requestPayload(at: 2).contains("Open Launcher and add ChatGPT"))
    }
}

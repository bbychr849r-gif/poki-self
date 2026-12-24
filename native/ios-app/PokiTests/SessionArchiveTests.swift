import XCTest
@testable import Poki

/// Archiving conversations: the first launch of the version that archives puts every conversation saved
/// before it in the archive, once, and archiving keeps every line.
@MainActor
final class SessionArchiveTests: XCTestCase {
    private var env: IsolatedDefaultsSuite!
    private var folder: URL { env.folder! }
    private var defaults: UserDefaults { env.defaults }

    override func setUp() async throws {
        env = try IsolatedDefaultsSuite(prefix: "SessionArchiveTests", withFolder: true)
    }

    override func tearDown() async throws {
        env?.tearDown()
        env = nil
    }

    /// A session as an earlier version wrote it: no archived field.
    private func saveEarlier(_ id: String, lines: [String]) throws -> SavedSession {
        let session = try save(id, lines: lines, updated: Date(timeIntervalSinceReferenceDate: 800_000_000))
        XCTAssertFalse(String(decoding: try Data(contentsOf: folder.appendingPathComponent("\(id).json")), as: UTF8.self).contains("archived"))
        return session
    }

    @discardableResult
    private func save(_ id: String, lines: [String], updated: Date, archived: Date? = nil) throws -> SavedSession {
        var session = SavedSession(id: id, kind: .poki, client: nil, title: lines.first ?? "", started: updated, updated: updated, live: false, outcome: .done,
                                   entries: lines.enumerated().map { ChatEntry($0.offset.isMultiple(of: 2) ? .you($0.element, delivered: true) : .poki($0.element)) },
                                   calls: [])
        session.archived = archived
        try TestJSON.writeEncoded(session, to: folder.appendingPathComponent("\(id).json"))
        return session
    }

    private func launch() -> SessionStore { SessionStore(folder: folder, defaults: defaults) }

    func testLateStopInvalidatesSearchWithoutChangingConversationOrder() throws {
        defaults.set(true, forKey: SessionStore.archivedEarlierKey)
        let saved = try save("stopped-search", lines: ["Find the museum", "Stopping…"],
                             updated: Date(timeIntervalSinceReferenceDate: 800_000_000))
        let store = launch()
        let entry = try XCTUnwrap(saved.entries.last)
        let before = store.searchRevision
        let oldSnapshot = ConversationSearchIndex.snapshot(in: store.ordered)
        XCTAssertEqual(ConversationSearchIndex.search(oldSnapshot, query: "Stopping").first?.entryID, entry.id)

        store.finishStopping(entry.id, in: saved.id, text: "Stopped.")
        XCTAssertNotEqual(store.searchRevision, before)
        let current = try XCTUnwrap(store.session(saved.id))
        XCTAssertEqual(current.updated, saved.updated, "Finishing an old stop must not move the conversation")
        XCTAssertEqual(current.entries.map(\.id), saved.entries.map(\.id))
        let newSnapshot = ConversationSearchIndex.snapshot(in: store.ordered)
        XCTAssertTrue(ConversationSearchIndex.search(newSnapshot, query: "Stopping").isEmpty)
        XCTAssertEqual(ConversationSearchIndex.search(newSnapshot, query: "Stopped").first?.entryID, entry.id)
        store.flush()
    }

    func testVoiceSearchTargetSurvivesTranscriptSaveAndReload() throws {
        defaults.set(true, forKey: SessionStore.archivedEarlierKey)
        let store = launch()
        let started = Date()
        let first = VoiceLine(role: .you, text: "Find the lighthouse")
        let second = VoiceLine(role: .poki, text: "I'll look for it.")
        store.save(voice: "voice-search", started: started, lines: [first], live: true)
        let initial = try XCTUnwrap(store.session("voice-search"))
        let hits = ConversationSearchIndex.search(ConversationSearchIndex.snapshot(in: [initial]), query: "lighthouse")
        let target = try XCTUnwrap(hits.first(where: { $0.entryID != nil })?.entryID)
        XCTAssertEqual(target, first.id)

        store.save(voice: "voice-search", started: started, lines: [first, second], live: false)
        let updated = try XCTUnwrap(store.session("voice-search"))
        XCTAssertEqual(Array(updated.entries.dropFirst().map(\.id)), [first.id, second.id])
        XCTAssertEqual(ConversationSearchIndex.resolve(hits, in: [updated]).first(where: { $0.entryID != nil })?.entryID, target)
        store.flush()
        let reopened = try XCTUnwrap(launch().session("voice-search"))
        XCTAssertEqual(Array(reopened.entries.dropFirst().map(\.id)), [first.id, second.id])
    }

    func testUpgradeArchivesEveryEarlierConversationOnce() throws {
        let first = try saveEarlier("old-1", lines: ["Add oat milk to my list", "Added."])
        let second = try saveEarlier("old-2", lines: ["What iOS version is this?", "iOS 27.3."])

        let upgraded = launch()
        XCTAssertEqual(upgraded.listed.map(\.id), [], "the list starts empty after the upgrade")
        XCTAssertEqual(Set(upgraded.archivedSessions.map(\.id)), ["old-1", "old-2"])
        XCTAssertEqual(upgraded.session("old-1")?.entries, first.entries)
        XCTAssertEqual(upgraded.session("old-2")?.entries, second.entries)

        let later = try saveEarlier("after-upgrade", lines: ["Order my usual coffee"])
        let relaunched = launch()
        XCTAssertEqual(relaunched.listed.map(\.id), [later.id], "a conversation saved after the upgrade is not archived on the next launch")
        XCTAssertEqual(Set(relaunched.archivedSessions.map(\.id)), ["old-1", "old-2"], "the archive is kept on disk")
    }

    func testArchiveMigrationRetriesAfterWriteFailure() async throws {
        for deferred in [false, true] {
            let id = deferred ? "deferred" : "immediate"
            _ = try saveEarlier(id, lines: ["Keep this conversation"])
            defaults.removeObject(forKey: SessionStore.archivedEarlierKey)
            let failed = SessionStore(folder: folder, defaults: defaults, deferLoad: deferred,
                                      archiveWrite: { _, _ in throw CocoaError(.fileWriteNoPermission) })
            await failed.waitUntilLoaded()
            XCTAssertFalse(defaults.bool(forKey: SessionStore.archivedEarlierKey))
            XCTAssertEqual(launch().archivedSessions.first { $0.id == id }?.entries.count, 1)
            XCTAssertTrue(defaults.bool(forKey: SessionStore.archivedEarlierKey))
        }
    }

    func testRetryDoesNotArchiveConversationsCreatedAfterFailedMigration() async throws {
        _ = try saveEarlier("old", lines: ["Before upgrade"])
        let failed = SessionStore(folder: folder, defaults: defaults,
                                  archiveWrite: { _, _ in throw CocoaError(.fileWriteNoPermission) })
        await failed.waitUntilLoaded()
        XCTAssertFalse(defaults.bool(forKey: SessionStore.archivedEarlierKey))
        _ = try saveEarlier("new", lines: ["Created after upgrade"])
        let retried = launch()
        XCTAssertTrue(retried.archivedSessions.contains { $0.id == "old" })
        XCTAssertTrue(retried.listed.contains { $0.id == "new" }, "A later conversation is not part of the upgrade migration")
    }

    func testExplicitUnarchiveAfterFailedMigrationSurvivesRetry() async throws {
        _ = try saveEarlier("old", lines: ["Before upgrade"])
        let failed = SessionStore(folder: folder, defaults: defaults,
                                  archiveWrite: { _, _ in throw CocoaError(.fileWriteNoPermission) })
        await failed.waitUntilLoaded()
        failed.unarchive("old")
        failed.flush()
        let retried = launch()
        XCTAssertTrue(retried.listed.contains { $0.id == "old" })
        XCTAssertFalse(retried.archivedSessions.contains { $0.id == "old" })
    }

    func testUnreadableOldFileDoesNotAddLaterConversationToMigration() throws {
        let oldFile = folder.appendingPathComponent("old.json")
        try FileManager.default.createDirectory(at: oldFile, withIntermediateDirectories: false)
        let first = launch()
        XCTAssertFalse(defaults.bool(forKey: SessionStore.archivedEarlierKey))
        XCTAssertTrue(first.listed.isEmpty)
        _ = try saveEarlier("new", lines: ["After upgrade"])
        try FileManager.default.removeItem(at: oldFile)
        _ = try saveEarlier("old", lines: ["Before upgrade"])
        let retried = launch()
        XCTAssertTrue(retried.listed.contains { $0.id == "new" })
        XCTAssertTrue(retried.archivedSessions.contains { $0.id == "old" })
    }

    func testSessionCreatedWhileDirectoryUnavailableIsNotMigrated() throws {
        try FileManager.default.removeItem(at: folder)
        try Data("unavailable".utf8).write(to: folder)
        let first = launch()
        first.save(voice: "new", started: Date(), lines: [
            VoiceLine(role: .you, text: "New"),
            VoiceLine(role: .poki, text: "Reply")
        ], live: false)
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        first.flush()
        _ = try saveEarlier("old", lines: ["Before upgrade"])
        let retried = launch()
        XCTAssertTrue(retried.listed.contains { $0.id == "new" })
        XCTAssertTrue(retried.archivedSessions.contains { $0.id == "old" })
    }

    func testMalformedOldFileDoesNotCompleteMigrationOrArchiveLaterSession() throws {
        try Data("{".utf8).write(to: folder.appendingPathComponent("old.json"))
        _ = launch()
        XCTAssertFalse(defaults.bool(forKey: SessionStore.archivedEarlierKey))
        _ = try saveEarlier("new", lines: ["After upgrade"])
        _ = try saveEarlier("old", lines: ["Before upgrade"])
        let retried = launch()
        XCTAssertTrue(retried.listed.contains { $0.id == "new" })
        XCTAssertTrue(retried.archivedSessions.contains { $0.id == "old" })
    }

    func testFlushRetriesFailedSaveWithoutResurrectingDeletedConversation() throws {
        defaults.set(true, forKey: SessionStore.archivedEarlierKey)
        for id in ["keep", "delete"] { _ = try saveEarlier(id, lines: ["Conversation"]) }
        let store = launch()
        for id in ["keep", "delete"] {
            let file = folder.appendingPathComponent(id + ".json")
            try FileManager.default.removeItem(at: file)
            try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
            store.archive(id)
        }
        store.flush()
        for id in ["keep", "delete"] {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(id + ".json"))
        }
        store.delete("delete")
        store.flush()
        XCTAssertEqual(launch().archivedSessions.map(\.id), ["keep"])
    }

    func testScopedFlushRetriesOnlyRequestedFailedSave() throws {
        defaults.set(true, forKey: SessionStore.archivedEarlierKey)
        let ids = ["requested", "other"]
        for id in ids { _ = try saveEarlier(id, lines: ["Conversation " + id]) }
        let store = launch()
        for id in ids {
            let file = folder.appendingPathComponent(id + ".json")
            try FileManager.default.removeItem(at: file)
            try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
            store.archive(id)
        }
        // Both writes fail and leave the pending batch, but retain retry state.
        store.flush()
        for id in ids {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(id + ".json"))
        }

        store.flush(sessionID: "requested")
        XCTAssertEqual(launch().archivedSessions.map(\.id), ["requested"],
                       "An explicit scoped flush must retry an earlier failed write")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("other.json").path),
                       "A scoped flush must not write another conversation")

        store.flush()
        XCTAssertEqual(Set(launch().archivedSessions.map(\.id)), Set(ids),
                       "A scoped retry must not discard the other failed write")
    }

    func testScopedFlushRetriesItsOwnFailedWrite() throws {
        defaults.set(true, forKey: SessionStore.archivedEarlierKey)
        let saved = try saveEarlier("chat", lines: ["Keep this message"])
        let store = launch()
        let file = folder.appendingPathComponent("chat.json")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        store.rename("chat", to: "Recovered conversation")

        store.flush(sessionID: "chat")
        try FileManager.default.removeItem(at: file)
        store.flush(sessionID: "chat")

        let recovered = try XCTUnwrap(launch().session("chat"))
        XCTAssertEqual(recovered.name, "Recovered conversation")
        XCTAssertEqual(recovered.entries, saved.entries)
    }

    func testScopedFlushKeepsLatestEditAndDoesNotResurrectDeletedSession() throws {
        defaults.set(true, forKey: SessionStore.archivedEarlierKey)
        for id in ["keep", "gone"] { _ = try saveEarlier(id, lines: ["Conversation " + id]) }
        let store = launch()
        for id in ["keep", "gone"] {
            let file = folder.appendingPathComponent(id + ".json")
            try FileManager.default.removeItem(at: file)
            try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
            store.rename(id, to: "Earlier failed edit")
        }
        store.flush()
        for id in ["keep", "gone"] {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(id + ".json"))
        }

        store.rename("keep", to: "Latest edit")
        store.flush(sessionID: "keep")
        store.delete("gone")
        store.flush(sessionID: "gone")
        store.flush()

        let reloaded = launch()
        XCTAssertEqual(reloaded.session("keep")?.name, "Latest edit")
        XCTAssertNil(reloaded.session("gone"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("gone.json").path))
    }

    func testRestoredModelContextIsBoundedAndRetainsNewestEvidence() {
        let old = String(repeating: "old transcript filler ", count: 280)
        let entries = (0..<60).map { index in
            ChatEntry(.poki("earlier \(index): \(old)"))
        } + [
            ChatEntry(.you("Inspect the current Settings page before proceeding", delivered: true)),
            ChatEntry(.step("The final read failed; delivery remains unknown", ok: false))
        ]
        let oversized = String(repeating: "old provider response ", count: 20_000)
        let calls = (0..<11).map { index in
            CallRecord(name: "look", arguments: #"{"screen":"Settings"}"#,
                       answer: oversized, ms: 120, ok: true)
        } + [
            CallRecord(name: "look", arguments: #"{"screen":"Settings"}"#,
                       answer: "Important recent output: FAILED_READ, no confirmation",
                       ms: 200, ok: false)
        ]
        let saved = SavedSession(id: "bounded", kind: .poki, client: nil, title: "Settings work",
                                 started: Date(), updated: Date(), live: false, outcome: .stopped,
                                 entries: entries, calls: calls)
        let context = saved.modelContext
        XCTAssertLessThan(context.count, 28_000, "restoring historical records must not inflate the model request")
        XCTAssertTrue(context.contains("Inspect the current Settings page"))
        XCTAssertTrue(context.contains("The final read failed; delivery remains unknown"))
        XCTAssertTrue(context.contains("Important recent output: FAILED_READ, no confirmation"))
        XCTAssertTrue(context.contains("[older tool output abbreviated]"), "imported oversized results must be shortened")
        XCTAssertTrue(context.contains("Last outcome: stopped"))
        XCTAssertFalse(context.contains("earlier 0:"), "oldest transcript rows should yield to recent ones")
        XCTAssertTrue(context.contains("an omitted result is unknown, not success"))
    }

    func testRestoredModelContextWithholdsScreenHistoryResults() {
        let prior = SensesUse.shared.agentAsks
        defer { SensesUse.shared.agentAsks = prior }
        let calls = [
            CallRecord(name: "screen_history", arguments: "{}", answer: "RAW_HISTORY_CANARY", ms: 1, ok: true),
            CallRecord(name: SensesContext.name, arguments: "{}", answer: "SUMMARY_CANARY", ms: 1, ok: true),
            CallRecord(name: "look", arguments: "{}", answer: "Current app: Safari", ms: 1, ok: true),
        ]
        let saved = SavedSession(id: "history", kind: .poki, client: nil, title: "History",
                                 started: Date(), updated: Date(), live: false, outcome: .stopped,
                                 entries: [ChatEntry(.you("Hi", delivered: true))], calls: calls)
        SensesUse.shared.agentAsks = true
        let wasEnabled = HistoryCapture.shared.enabled
        defer { HistoryCapture.shared.enabled = wasEnabled }
        HistoryCapture.shared.enabled = true
        let on = saved.modelContext
        XCTAssertFalse(on.contains("RAW_HISTORY_CANARY"), "raw Screen History never re-enters a prompt")
        XCTAssertTrue(on.contains("SUMMARY_CANARY"))
        XCTAssertTrue(on.contains("Current app: Safari"))
        SensesUse.shared.agentAsks = false
        let off = saved.modelContext
        XCTAssertFalse(off.contains("RAW_HISTORY_CANARY"))
        XCTAssertFalse(off.contains("SUMMARY_CANARY"), "a summary is withheld once the owner stops Poki asking")
        XCTAssertTrue(off.contains("Current app: Safari"))
    }

    func testRestoredModelContextDoesNotDropOrdinaryShortHistory() {
        let entries = [
            ChatEntry(.you("Open Safari", delivered: true)),
            ChatEntry(.step("Safari opened", ok: true))
        ]
        let calls = [CallRecord(name: "look", arguments: "{}", answer: "Current app: Safari",
                                ms: 12, ok: true)]
        let saved = SavedSession(id: "short", kind: .poki, client: nil, title: "Safari",
                                 started: Date(), updated: Date(), live: false, outcome: .stopped,
                                 entries: entries, calls: calls)
        let context = saved.modelContext
        XCTAssertTrue(context.contains("Owner: Open Safari"))
        XCTAssertTrue(context.contains("Step (succeeded): Safari opened"))
        XCTAssertTrue(context.contains("Result (ok): Current app: Safari"))
    }

    func testFreshInstallArchivesNothing() throws {
        let installed = launch()
        XCTAssertTrue(installed.sessions.isEmpty)
        let later = try saveEarlier("first-chat", lines: ["Hi"])
        XCTAssertEqual(launch().listed.map(\.id), [later.id])
    }

    func testUnarchivedConversationStaysListedAfterRelaunch() throws {
        _ = try saveEarlier("old-1", lines: ["Add oat milk to my list", "Added."])
        _ = try saveEarlier("old-2", lines: ["What iOS version is this?", "iOS 27.3."])
        let upgraded = launch()
        upgraded.unarchive("old-1")
        upgraded.flush()

        for _ in 0..<2 {
            let relaunched = launch()
            XCTAssertEqual(relaunched.listed.map(\.id), ["old-1"], "brought back stays back")
            XCTAssertEqual(relaunched.archivedSessions.map(\.id), ["old-2"])
        }
    }

    func testArchivingKeepsEveryLine() throws {
        defaults.set(true, forKey: SessionStore.archivedEarlierKey)
        let saved = try saveEarlier("chat", lines: ["Send “On my way” to Mom", "Sent.", "Thanks", "Any time."])
        let store = launch()
        XCTAssertEqual(store.listed.map(\.id), ["chat"])
        store.archive("chat")
        store.flush()

        let relaunched = launch()
        XCTAssertEqual(relaunched.listed.map(\.id), [])
        XCTAssertEqual(relaunched.session("chat")?.entries, saved.entries)
        XCTAssertEqual(relaunched.session("chat")?.name, saved.name)
        relaunched.unarchive("chat")
        relaunched.flush()
        XCTAssertEqual(launch().session("chat")?.entries, saved.entries)
    }

    /// Archiving and deleting say which conversation left the list, each time, so the screen showing it leaves it.
    func testArchiveAndDeleteSayWhichConversationLeft() throws {
        defaults.set(true, forKey: SessionStore.archivedEarlierKey)
        _ = try saveEarlier("one", lines: ["Open Maps", "Opened."])
        _ = try saveEarlier("two", lines: ["Open Notes", "Opened."])
        let store = launch()
        XCTAssertNil(store.removed)
        store.archive("one")
        XCTAssertEqual(store.removed?.id, "one")
        let first = store.removed
        store.delete("two")
        XCTAssertEqual(store.removed?.id, "two")
        store.unarchive("one")
        store.archive("one")
        XCTAssertEqual(store.removed?.id, "one")
        XCTAssertNotEqual(store.removed, first, "the same conversation leaving again is a new change")
    }

    /// The limit is on the conversations list only: past it, the oldest listed conversation goes, and an
    /// archived one, older than all of them, stays with every line.
    func testTheLimitNeverTakesAnArchivedConversation() throws {
        defaults.set(true, forKey: SessionStore.archivedEarlierKey)
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let archived = try (0..<5).map { try save("archived-\($0)", lines: ["Old task \($0)", "Done."], updated: start.addingTimeInterval(Double($0)), archived: start) }
        for i in 0...SessionStore.limit { try save("listed-\(i)", lines: ["Task \(i)"], updated: start.addingTimeInterval(1000 + Double(i))) }

        let store = launch()
        XCTAssertEqual(store.listed.count, SessionStore.limit)
        XCTAssertNil(store.session("listed-0"), "the oldest listed conversation is the one over the limit")
        // The in-memory row is removed immediately; file deletion runs on the serial write queue.
        store.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("listed-0.json").path))
        XCTAssertEqual(Set(store.archivedSessions.map(\.id)), Set(archived.map(\.id)), "no archived conversation is taken")
        let relaunched = launch()
        XCTAssertNil(relaunched.session("listed-0"), "the evicted conversation must not return after reload")
        for session in archived { XCTAssertEqual(relaunched.session(session.id)?.entries, session.entries) }
    }

    /// A conversation brought back from the archive counts as new from that moment for the limit: a full
    /// list does not drop it at once for its old date.
    func testAConversationJustUnarchivedIsNotTheOldestForTheLimit() throws {
        defaults.set(true, forKey: SessionStore.archivedEarlierKey)
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let old = try save("old", lines: ["Book a table", "Booked."], updated: start, archived: start)
        for i in 0..<SessionStore.limit { try save("listed-\(i)", lines: ["Task \(i)"], updated: start.addingTimeInterval(1000 + Double(i))) }

        let store = launch()
        store.unarchive("old")
        store.flush()

        let relaunched = launch()
        XCTAssertEqual(relaunched.listed.count, SessionStore.limit)
        XCTAssertEqual(relaunched.session("old")?.entries, old.entries, "the conversation just brought back stays")
        XCTAssertNil(relaunched.session("listed-0"), "the oldest of the others goes instead")
    }
}

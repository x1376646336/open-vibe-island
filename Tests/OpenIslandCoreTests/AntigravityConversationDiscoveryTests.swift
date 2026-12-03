import Foundation
import SQLite3
import Testing
@testable import OpenIslandCore

struct AntigravityConversationDiscoveryTests {
    @Test
    func parsesAntigravitySummaryTimestamps() {
        let parsed = AntigravityConversationDiscovery.parseTimestamp("2026-12-03 08:01:51.456504+00:00")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: parsed ?? .distantPast)
        #expect(components.year == 2026)
        #expect(components.month == 12)
        #expect(components.day == 3)
        #expect(components.hour == 8)
        #expect(components.minute == 1)
        #expect(components.second == 51)
    }

    @Test
    func discoveryKeepsRecentTopLevelChatsAndSkipsKilledNestedAndOldRows() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("antigravity-discovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let databaseURL = root.appendingPathComponent("conversation_summaries.db")
        try createSummaryDatabase(at: databaseURL)

        let now = AntigravityConversationDiscovery.parseTimestamp("2026-12-03 08:10:00+00:00")!
        let sessions = AntigravityConversationDiscovery(databaseURL: databaseURL)
            .discoverRecentSessions(within: 86_400, now: now)

        #expect(sessions.map(\.id) == ["conv-running", "conv-idle"])
        let running = try #require(sessions.first { $0.id == "conv-running" })
        #expect(running.tool == .antigravity)
        #expect(running.phase == .running)
        #expect(running.isHookManaged)
        #expect(running.isProcessAlive)
        #expect(running.title == "Antigravity · open-vibe-island")
        #expect(running.jumpTarget?.terminalApp == "Antigravity")
        #expect(running.jumpTarget?.workingDirectory == "/tmp/open-vibe-island")
        #expect(running.summary == "Still working")

        let idle = try #require(sessions.first { $0.id == "conv-idle" })
        #expect(idle.phase == .completed)
        #expect(idle.summary == "数字孪生")
    }

    @Test
    func statusTreatsRunningAndBusyAsActive() {
        #expect(AntigravityConversationDiscovery.statusIsActive("CASCADE_RUN_STATUS_RUNNING"))
        #expect(AntigravityConversationDiscovery.statusIsActive("CASCADE_RUN_STATUS_BUSY"))
        #expect(!AntigravityConversationDiscovery.statusIsActive("CASCADE_RUN_STATUS_IDLE"))
    }

    @Test
    func recentConversationWriteCountsAsRunningWhileSummaryStaysIdle() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("antigravity-live-write-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let databaseURL = root.appendingPathComponent("conversation_summaries.db")
        try createSummaryDatabase(at: databaseURL)

        let conversations = root.appendingPathComponent("conversations", isDirectory: true)
        try FileManager.default.createDirectory(at: conversations, withIntermediateDirectories: true)
        let conversationFile = conversations.appendingPathComponent("conv-idle.db")
        try Data("live".utf8).write(to: conversationFile)

        let now = AntigravityConversationDiscovery.parseTimestamp("2026-12-03 08:10:00+00:00")!
        let liveWrite = now.addingTimeInterval(-2)
        try FileManager.default.setAttributes(
            [.modificationDate: liveWrite],
            ofItemAtPath: conversationFile.path
        )

        let sessions = AntigravityConversationDiscovery(
            databaseURL: databaseURL,
            conversationsDirectory: conversations
        ).discoverRecentSessions(within: 86_400, now: now)

        let live = try #require(sessions.first { $0.id == "conv-idle" })
        #expect(live.phase == .running)
        #expect(abs(live.updatedAt.timeIntervalSince(liveWrite)) < 1)

        let staleWrite = now.addingTimeInterval(-(AntigravityConversationDiscovery.activeWriteWindow + 5))
        #expect(
            !AntigravityConversationDiscovery.isLiveConversationWrite(
                summaryUpdatedAt: now.addingTimeInterval(-3_600),
                conversationModifiedAt: staleWrite,
                now: now
            )
        )
    }

    @Test
    func userInputTimestampAndNonEmptyWalMarkSessionRunningEvenWhenSummaryModifiedTimeLags() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("antigravity-wal-input-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let databaseURL = root.appendingPathComponent("conversation_summaries.db")
        try createSummaryDatabaseWithUserInputColumn(at: databaseURL)

        let conversations = root.appendingPathComponent("conversations", isDirectory: true)
        try FileManager.default.createDirectory(at: conversations, withIntermediateDirectories: true)

        let now = AntigravityConversationDiscovery.parseTimestamp("2026-12-03 08:10:00+00:00")!
        let staleDbDate = now.addingTimeInterval(-1_800)
        let recentDate = now.addingTimeInterval(-2)

        for id in ["conv-wal-live", "conv-wal-empty"] {
            let dbFile = conversations.appendingPathComponent("\(id).db")
            try Data("base".utf8).write(to: dbFile)
            try FileManager.default.setAttributes([.modificationDate: staleDbDate], ofItemAtPath: dbFile.path)
        }

        let liveWal = conversations.appendingPathComponent("conv-wal-live.db-wal")
        try Data("wal-frame".utf8).write(to: liveWal)
        try FileManager.default.setAttributes([.modificationDate: recentDate], ofItemAtPath: liveWal.path)

        let emptyWal = conversations.appendingPathComponent("conv-wal-empty.db-wal")
        try Data().write(to: emptyWal)
        try FileManager.default.setAttributes([.modificationDate: recentDate], ofItemAtPath: emptyWal.path)

        let sessions = AntigravityConversationDiscovery(
            databaseURL: databaseURL,
            conversationsDirectory: conversations
        ).discoverRecentSessions(within: 86_400, now: now)

        let prompted = try #require(sessions.first { $0.id == "conv-prompted" })
        let expectedPromptDate = AntigravityConversationDiscovery.parseTimestamp("2026-12-03 08:09:30+00:00")!
        #expect(prompted.phase == .running)
        #expect(abs(prompted.updatedAt.timeIntervalSince(expectedPromptDate)) < 1)

        let walLive = try #require(sessions.first { $0.id == "conv-wal-live" })
        #expect(walLive.phase == .running)
        #expect(abs(walLive.updatedAt.timeIntervalSince(recentDate)) < 1)

        let walEmpty = try #require(sessions.first { $0.id == "conv-wal-empty" })
        #expect(walEmpty.phase == .completed)
    }

    @Test
    func transcriptCompletionOverridesLaggingRunningSummaryAndDbCheckpoint() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ag-discovery-transcript-\(UUID().uuidString)", isDirectory: true)
        let conversations = root.appendingPathComponent("conversations", isDirectory: true)
        let brain = root.appendingPathComponent("brain", isDirectory: true)
        try FileManager.default.createDirectory(at: conversations, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let databaseURL = root.appendingPathComponent("conversation_summaries.db")
        try createSummaryDatabaseWithTranscriptCases(at: databaseURL)

        let now = AntigravityConversationDiscovery.parseTimestamp("2026-12-03 08:10:00+00:00")!
        let checkpointDate = now.addingTimeInterval(-2)

        for id in ["conv-finished-lagging", "conv-same-second", "conv-active-steps"] {
            let dbFile = conversations.appendingPathComponent("\(id).db")
            try Data("sqlite".utf8).write(to: dbFile)
            try FileManager.default.setAttributes([.modificationDate: checkpointDate], ofItemAtPath: dbFile.path)

            let logDir = brain
                .appendingPathComponent(id, isDirectory: true)
                .appendingPathComponent(".system_generated", isDirectory: true)
                .appendingPathComponent("logs", isDirectory: true)
            try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        }

        let finishedLines = [
            #"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-03T08:05:00Z","content":"Prompt"}"#,
            #"{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-03T08:08:40Z","content":"All checks passed."}"#,
        ]
        try finishedLines.joined(separator: "\n").write(
            to: brain.appendingPathComponent("conv-finished-lagging/.system_generated/logs/transcript.jsonl"),
            atomically: true,
            encoding: .utf8
        )

        let sameSecondLines = [
            #"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-03T08:08:40Z","content":"Quick"}"#,
            #"{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-03T08:08:40Z","content":"Done quickly."}"#,
        ]
        try sameSecondLines.joined(separator: "\n").write(
            to: brain.appendingPathComponent("conv-same-second/.system_generated/logs/transcript.jsonl"),
            atomically: true,
            encoding: .utf8
        )

        let activeLines = [
            #"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-03T08:09:30Z","content":"Work"}"#,
            #"{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-03T08:09:35Z","content":""}"#,
        ]
        try activeLines.joined(separator: "\n").write(
            to: brain.appendingPathComponent("conv-active-steps/.system_generated/logs/transcript.jsonl"),
            atomically: true,
            encoding: .utf8
        )

        let sessions = AntigravityConversationDiscovery(
            databaseURL: databaseURL,
            conversationsDirectory: conversations,
            brainDirectory: brain
        ).discoverRecentSessions(within: 86_400, now: now)

        let finished = try #require(sessions.first { $0.id == "conv-finished-lagging" })
        #expect(finished.phase == .completed)
        #expect(finished.summary == "All checks passed.")
        #expect(finished.antigravityMetadata?.lastAssistantMessage == "All checks passed.")
        #expect(finished.updatedAt == AntigravityConversationDiscovery.parseTimestamp("2026-12-03T08:08:40Z"))

        let sameSecond = try #require(sessions.first { $0.id == "conv-same-second" })
        #expect(sameSecond.phase == .completed)
        #expect(sameSecond.summary == "Done quickly.")

        let active = try #require(sessions.first { $0.id == "conv-active-steps" })
        #expect(active.phase == .running)
        #expect(active.antigravityMetadata?.lastAssistantMessage == nil)
    }

    private func createSummaryDatabaseWithTranscriptCases(at url: URL) throws {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else {
            throw NSError(domain: "AntigravityDiscoveryFixture", code: 1)
        }
        defer { sqlite3_close(db) }

        let schema = """
        CREATE TABLE conversation_summaries (
            conversation_id text PRIMARY KEY,
            title text NOT NULL DEFAULT '',
            preview text NOT NULL DEFAULT '',
            last_modified_time text NOT NULL,
            last_user_input_time text NOT NULL DEFAULT '',
            workspace_uris text NOT NULL DEFAULT '',
            status text NOT NULL DEFAULT '',
            killed integer NOT NULL DEFAULT 0,
            nesting_depth integer NOT NULL DEFAULT 0,
            not_fully_idle integer NOT NULL DEFAULT 0
        );
        """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "AntigravityDiscoveryFixture", code: 2)
        }

        let rows = [
            "('conv-finished-lagging', 'Chat', '', '2026-12-03 08:09:10+00:00', '2026-12-03 08:05:00+00:00', '[]', 'CASCADE_RUN_STATUS_RUNNING', 0, 0, 1)",
            "('conv-same-second', 'Fast', '', '2026-12-03 08:09:10+00:00', '2026-12-03 08:08:40.300000+00:00', '[]', 'CASCADE_RUN_STATUS_RUNNING', 0, 0, 1)",
            "('conv-active-steps', 'Busy', '', '2026-12-03 08:09:40+00:00', '2026-12-03 08:09:30+00:00', '[]', 'CASCADE_RUN_STATUS_RUNNING', 0, 0, 1)",
        ]
        for row in rows {
            let sql = "INSERT INTO conversation_summaries (conversation_id, title, preview, last_modified_time, last_user_input_time, workspace_uris, status, killed, nesting_depth, not_fully_idle) VALUES \(row);"
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
                throw NSError(domain: "AntigravityDiscoveryFixture", code: 3)
            }
        }
    }

    private func createSummaryDatabaseWithUserInputColumn(at url: URL) throws {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else {
            throw NSError(domain: "AntigravityDiscoveryFixture", code: 1)
        }
        defer { sqlite3_close(db) }

        let schema = """
        CREATE TABLE conversation_summaries (
            conversation_id text PRIMARY KEY,
            title text NOT NULL DEFAULT '',
            preview text NOT NULL DEFAULT '',
            last_modified_time text NOT NULL,
            last_user_input_time text NOT NULL DEFAULT '',
            workspace_uris text NOT NULL DEFAULT '',
            status text NOT NULL DEFAULT '',
            killed integer NOT NULL DEFAULT 0,
            nesting_depth integer NOT NULL DEFAULT 0,
            not_fully_idle integer NOT NULL DEFAULT 0
        );
        """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "AntigravityDiscoveryFixture", code: 2)
        }

        let rows = [
            "('conv-prompted', 'Chat', 'Thinking', '2026-12-03 08:01:00+00:00', '2026-12-03 08:09:30+00:00', '[]', 'CASCADE_RUN_STATUS_RUNNING', 0, 0, 1)",
            "('conv-wal-live', 'Live WAL', '', '2026-12-03 08:00:00+00:00', '0001-01-01 00:00:00+00:00', '[]', 'CASCADE_RUN_STATUS_IDLE', 0, 0, 0)",
            "('conv-wal-empty', 'Empty WAL', '', '2026-12-03 08:00:00+00:00', '0001-01-01 00:00:00+00:00', '[]', 'CASCADE_RUN_STATUS_IDLE', 0, 0, 0)",
        ]
        for row in rows {
            let sql = "INSERT INTO conversation_summaries (conversation_id, title, preview, last_modified_time, last_user_input_time, workspace_uris, status, killed, nesting_depth, not_fully_idle) VALUES \(row);"
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
                throw NSError(domain: "AntigravityDiscoveryFixture", code: 3)
            }
        }
    }

    private func createSummaryDatabase(at url: URL) throws {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else {
            throw NSError(domain: "AntigravityDiscoveryFixture", code: 1)
        }
        defer { sqlite3_close(db) }

        let schema = """
        CREATE TABLE conversation_summaries (
            conversation_id text PRIMARY KEY,
            title text NOT NULL DEFAULT '',
            preview text NOT NULL DEFAULT '',
            last_modified_time text NOT NULL,
            workspace_uris text NOT NULL DEFAULT '',
            status text NOT NULL DEFAULT '',
            killed integer NOT NULL DEFAULT 0,
            nesting_depth integer NOT NULL DEFAULT 0,
            not_fully_idle integer NOT NULL DEFAULT 0
        );
        """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "AntigravityDiscoveryFixture", code: 2)
        }

        let rows = [
            "('conv-running', '', 'Still working', '2026-12-03 08:01:51.456504+00:00', '[\"file:///tmp/open-vibe-island\"]', 'CASCADE_RUN_STATUS_RUNNING', 0, 0, 1)",
            "('conv-idle', '数字孪生', '', '2026-12-03 02:00:52+00:00', '[]', 'CASCADE_RUN_STATUS_IDLE', 0, 0, 0)",
            "('conv-killed', 'Gone', 'nope', '2026-12-03 07:00:00+00:00', '[]', 'CASCADE_RUN_STATUS_IDLE', 1, 0, 0)",
            "('conv-nested', 'Child', 'child', '2026-12-03 07:30:00+00:00', '[]', 'CASCADE_RUN_STATUS_IDLE', 0, 1, 0)",
            "('conv-old', 'Old', 'old', '2026-12-01 08:00:00+00:00', '[]', 'CASCADE_RUN_STATUS_IDLE', 0, 0, 0)",
        ]
        for row in rows {
            let sql = "INSERT INTO conversation_summaries (conversation_id, title, preview, last_modified_time, workspace_uris, status, killed, nesting_depth, not_fully_idle) VALUES \(row);"
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
                throw NSError(domain: "AntigravityDiscoveryFixture", code: 3)
            }
        }
    }
}

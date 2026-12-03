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

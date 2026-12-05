import Foundation
import SQLite3

/// Reads Antigravity's local conversation index so open desktop chats can
/// appear without waiting for the next hook.
///
/// Antigravity does not emit `SessionEnd`, and an already-running cascade may
/// not replay `SessionStart`. The summary database is the same source the
/// desktop app uses for its conversation list.
public struct AntigravityConversationDiscovery: Sendable {
    public static let defaultCutoffInterval: TimeInterval = 86_400
    public static let defaultResultLimit = 40
    /// A conversation database that is still being written means the cascade is
    /// active, even when `conversation_summaries.status` has not flipped yet.
    public static let activeWriteWindow: TimeInterval = 12

    public static var defaultDatabaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/conversation_summaries.db")
    }

    public static var defaultConversationsDirectory: URL {
        defaultDatabaseURL
            .deletingLastPathComponent()
            .appendingPathComponent("conversations", isDirectory: true)
    }

    public static var defaultBrainDirectory: URL {
        defaultDatabaseURL
            .deletingLastPathComponent()
            .appendingPathComponent("brain", isDirectory: true)
    }

    private final class TranscriptCache: @unchecked Sendable {
        private struct Entry {
            var modificationDate: Date?
            var fileSize: Int?
            var snapshot: AntigravityTranscriptReader.TurnSnapshot?
        }

        private let lock = NSLock()
        private var entries: [String: Entry] = [:]

        func snapshot(
            for url: URL,
            modificationDate: Date?,
            fileSize: Int?
        ) -> AntigravityTranscriptReader.TurnSnapshot? {
            let path = url.path
            let cached: (hit: Bool, snapshot: AntigravityTranscriptReader.TurnSnapshot?) = lock.withLock {
                if let entry = entries[path],
                   entry.modificationDate == modificationDate,
                   entry.fileSize == fileSize {
                    return (true, entry.snapshot)
                }
                return (false, nil)
            }
            if cached.hit {
                return cached.snapshot
            }

            let parsed = AntigravityTranscriptReader.turnSnapshot(at: path)
            lock.withLock {
                if entries.count > 128 {
                    entries.removeAll(keepingCapacity: true)
                }
                entries[path] = Entry(
                    modificationDate: modificationDate,
                    fileSize: fileSize,
                    snapshot: parsed
                )
            }
            return parsed
        }
    }

    private final class SharedTimestampParser: @unchecked Sendable {
        static let shared = SharedTimestampParser()

        private let lock = NSLock()
        private let fractional: ISO8601DateFormatter
        private let plain: ISO8601DateFormatter

        private init() {
            let frac = ISO8601DateFormatter()
            frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            self.fractional = frac

            let simple = ISO8601DateFormatter()
            simple.formatOptions = [.withInternetDateTime]
            self.plain = simple
        }

        func parse(_ normalized: String) -> Date? {
            lock.lock()
            defer { lock.unlock() }

            if let date = fractional.date(from: normalized) {
                return date
            }
            if let date = plain.date(from: normalized) {
                return date
            }
            guard let dot = normalized.firstIndex(of: ".") else {
                return nil
            }
            let suffix = normalized[dot...]
            guard let zoneIndex = suffix.firstIndex(where: { $0 == "+" || $0 == "-" || $0 == "Z" }) else {
                return plain.date(from: String(normalized[..<dot]))
            }
            return plain.date(from: String(normalized[..<dot]) + String(normalized[zoneIndex...]))
        }
    }

    public let databaseURL: URL
    public let conversationsDirectory: URL
    public let brainDirectory: URL
    private let transcriptCache = TranscriptCache()

    public init(
        databaseURL: URL = AntigravityConversationDiscovery.defaultDatabaseURL,
        conversationsDirectory: URL = AntigravityConversationDiscovery.defaultConversationsDirectory,
        brainDirectory: URL = AntigravityConversationDiscovery.defaultBrainDirectory
    ) {
        self.databaseURL = databaseURL
        self.conversationsDirectory = conversationsDirectory
        self.brainDirectory = brainDirectory
    }

    public func discoverRecentSessions(
        within cutoffInterval: TimeInterval = AntigravityConversationDiscovery.defaultCutoffInterval,
        limit: Int = AntigravityConversationDiscovery.defaultResultLimit,
        now: Date = .now
    ) -> [AgentSession] {
        guard limit > 0 else { return [] }
        let cutoff = now.addingTimeInterval(-cutoffInterval)
        return readSummaries(limit: limit).compactMap { row in
            guard let modifiedAt = Self.parseTimestamp(row.lastModified) else {
                return nil
            }
            let userInputAt = row.lastUserInputTime.flatMap(Self.parseTimestamp)
            let updatedAt = max(modifiedAt, userInputAt ?? .distantPast)
            guard updatedAt >= cutoff else {
                return nil
            }
            let transcript = transcriptDetails(for: row.conversationID)
            if transcript?.snapshot.isSubagentTranscript == true {
                return nil
            }
            return Self.session(
                from: row,
                updatedAt: updatedAt,
                userInputAt: userInputAt,
                conversationModifiedAt: conversationModifiedAt(for: row.conversationID),
                transcriptPath: transcript?.path,
                transcriptSnapshot: transcript?.snapshot,
                now: now
            )
        }
    }

    /// True when the per-conversation database was written after the summary
    /// row and is still inside the live window. Antigravity can keep
    /// `CASCADE_RUN_STATUS_IDLE` until its own window is interacted with.
    public static func isLiveConversationWrite(
        summaryUpdatedAt: Date,
        conversationModifiedAt: Date?,
        now: Date,
        window: TimeInterval = AntigravityConversationDiscovery.activeWriteWindow
    ) -> Bool {
        guard let conversationModifiedAt else { return false }
        guard now.timeIntervalSince(conversationModifiedAt) <= window else { return false }
        return conversationModifiedAt > summaryUpdatedAt.addingTimeInterval(1)
    }

    public static func statusIsActive(_ status: String) -> Bool {
        let normalized = status.uppercased()
        return normalized.contains("RUNNING") || normalized.contains("BUSY")
    }

    static func parseTimestamp(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed.replacingOccurrences(of: " ", with: "T")
        return SharedTimestampParser.shared.parse(normalized)
    }

    private struct SummaryRow {
        var conversationID: String
        var title: String
        var preview: String
        var status: String
        var lastModified: String
        var lastUserInputTime: String?
        var workspaceURIs: String
        var notFullyIdle: Bool
    }

    private func readSummaries(limit: Int) -> [SummaryRow] {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(databaseURL.path, &db, flags, nil) == SQLITE_OK, let db else {
            if db != nil { sqlite3_close(db) }
            return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)

        let hasUserInputColumn = Self.tableHasColumn("last_user_input_time", in: db)
        let userInputSelect = hasUserInputColumn ? "last_user_input_time" : "''"
        let orderByExpr = hasUserInputColumn ? "MAX(last_modified_time, last_user_input_time)" : "last_modified_time"
        let sql = """
        SELECT conversation_id, title, preview, status, last_modified_time, \(userInputSelect), workspace_uris, not_fully_idle
        FROM conversation_summaries
        WHERE killed = 0 AND nesting_depth = 0
        ORDER BY \(orderByExpr) DESC
        LIMIT ?;
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return []
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int(statement, 1, Int32(limit))

        var rows: [SummaryRow] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let conversationID = Self.columnText(statement, 0), !conversationID.isEmpty else {
                continue
            }
            rows.append(
                SummaryRow(
                    conversationID: conversationID,
                    title: Self.columnText(statement, 1) ?? "",
                    preview: Self.columnText(statement, 2) ?? "",
                    status: Self.columnText(statement, 3) ?? "",
                    lastModified: Self.columnText(statement, 4) ?? "",
                    lastUserInputTime: Self.columnText(statement, 5),
                    workspaceURIs: Self.columnText(statement, 6) ?? "",
                    notFullyIdle: sqlite3_column_int(statement, 7) != 0
                )
            )
        }
        return rows
    }

    private static func tableHasColumn(_ columnName: String, in db: OpaquePointer) -> Bool {
        let pragma = "PRAGMA table_info(conversation_summaries);"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, pragma, -1, &statement, nil) == SQLITE_OK, let statement else {
            return false
        }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            if Self.columnText(statement, 1) == columnName {
                return true
            }
        }
        return false
    }

    private func conversationModifiedAt(for conversationID: String) -> Date? {
        let baseURL = conversationsDirectory.appendingPathComponent("\(conversationID).db")
        let walURL = conversationsDirectory.appendingPathComponent("\(conversationID).db-wal")
        let dbDate = Self.contentModificationDate(at: baseURL, requireNonEmpty: false)
        let walDate = Self.contentModificationDate(at: walURL, requireNonEmpty: true)
        switch (dbDate, walDate) {
        case let (a?, b?):
            return max(a, b)
        case let (a?, nil):
            return a
        case let (nil, b?):
            return b
        case (nil, nil):
            return nil
        }
    }

    private func transcriptDetails(
        for conversationID: String
    ) -> (path: String, snapshot: AntigravityTranscriptReader.TurnSnapshot)? {
        let url = brainDirectory
            .appendingPathComponent(conversationID, isDirectory: true)
            .appendingPathComponent(".system_generated", isDirectory: true)
            .appendingPathComponent("logs", isDirectory: true)
            .appendingPathComponent("transcript.jsonl")
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let snapshot = transcriptCache.snapshot(
                  for: url,
                  modificationDate: values.contentModificationDate,
                  fileSize: values.fileSize
              ) else {
            return nil
        }
        return (url.path, snapshot)
    }

    private static func contentModificationDate(at url: URL, requireNonEmpty: Bool) -> Date? {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        if requireNonEmpty, (values?.fileSize ?? 0) <= 0 {
            return nil
        }
        return values?.contentModificationDate
    }

    private static func session(
        from row: SummaryRow,
        updatedAt: Date,
        userInputAt: Date?,
        conversationModifiedAt: Date?,
        transcriptPath: String?,
        transcriptSnapshot: AntigravityTranscriptReader.TurnSnapshot?,
        now: Date
    ) -> AgentSession {
        let workspacePath = firstWorkspacePath(from: row.workspaceURIs)
        let workspaceName = workspacePath.map(WorkspaceNameResolver.workspaceName(for:)) ?? "Workspace"
        let summarySaysRunning = row.notFullyIdle || statusIsActive(row.status)
        let fileSaysRunning = isLiveConversationWrite(
            summaryUpdatedAt: updatedAt,
            conversationModifiedAt: conversationModifiedAt,
            now: now
        )
        let replyAt = transcriptSnapshot?.latestReplyAt
        // Antigravity's transcript `created_at` has whole-second precision while `last_user_input_time`
        // stores microseconds, so require >1s separation before treating SQLite's prompt timestamp as newer.
        let hasNewerInputAfterReply: Bool = {
            guard let userInputAt, let replyAt else { return false }
            return userInputAt > replyAt.addingTimeInterval(1.0)
        }()
        let transcriptProvesCompleted = (transcriptSnapshot?.isTurnComplete == true) && !hasNewerInputAfterReply
        let isRunning = !transcriptProvesCompleted && (summarySaysRunning || fileSaysRunning)
        let effectiveUpdatedAt: Date = {
            if isRunning {
                return fileSaysRunning
                    ? max(updatedAt, conversationModifiedAt ?? updatedAt)
                    : updatedAt
            }
            if transcriptProvesCompleted, let replyAt {
                return max(replyAt, userInputAt ?? .distantPast)
            }
            return updatedAt
        }()

        let completedReply = isRunning ? nil : transcriptSnapshot?.latestReply
        let preview = clipped(row.preview)
        let conversationTitle = clipped(row.title)
        let summary = AntigravityTranscriptReader.collapsedPreview(completedReply)
            ?? preview
            ?? conversationTitle
            ?? (isRunning
                ? "Antigravity is thinking in \(workspaceName)."
                : "Antigravity session in \(workspaceName).")
        let lastTurnStartedAt = [userInputAt, transcriptSnapshot?.lastTurnStartAt]
            .compactMap { $0 }
            .max()

        var session = AgentSession(
            id: row.conversationID,
            title: "Antigravity · \(workspaceName)",
            tool: .antigravity,
            origin: .live,
            phase: isRunning ? .running : .completed,
            summary: summary,
            updatedAt: effectiveUpdatedAt,
            jumpTarget: JumpTarget(
                terminalApp: "Antigravity",
                workspaceName: workspaceName,
                paneTitle: "Antigravity \(row.conversationID.prefix(8))",
                workingDirectory: workspacePath
            )
        )
        session.isHookManaged = true
        session.isProcessAlive = true
        let metadata = AntigravitySessionMetadata(
            transcriptPath: transcriptPath,
            lastAssistantMessage: AntigravityTranscriptReader.collapsedPreview(completedReply),
            lastAssistantMessageBody: completedReply,
            lastTurnStartedAt: lastTurnStartedAt
        )
        if !metadata.isEmpty {
            session.antigravityMetadata = metadata
        }
        return session
    }

    private static func firstWorkspacePath(from raw: String) -> String? {
        guard let data = raw.data(using: .utf8),
              let values = try? JSONDecoder().decode([String].self, from: data) else {
            return nil
        }
        for value in values {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let url = URL(string: trimmed), url.isFileURL {
                let path = url.path
                if !path.isEmpty { return path }
            }
            if trimmed.hasPrefix("/") { return trimmed }
        }
        return nil
    }

    private static func columnText(_ statement: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL,
              let cString = sqlite3_column_text(statement, index) else {
            return nil
        }
        let text = String(cString: cString).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private static func clipped(_ raw: String?, limit: Int = 180) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        guard trimmed.count > limit else { return trimmed }
        return "\(trimmed.prefix(max(1, limit - 1)))…"
    }
}

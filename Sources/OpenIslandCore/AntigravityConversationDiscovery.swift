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

    public static var defaultDatabaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/conversation_summaries.db")
    }

    public let databaseURL: URL

    public init(databaseURL: URL = AntigravityConversationDiscovery.defaultDatabaseURL) {
        self.databaseURL = databaseURL
    }

    public func discoverRecentSessions(
        within cutoffInterval: TimeInterval = AntigravityConversationDiscovery.defaultCutoffInterval,
        limit: Int = AntigravityConversationDiscovery.defaultResultLimit,
        now: Date = .now
    ) -> [AgentSession] {
        guard limit > 0 else { return [] }
        let cutoff = now.addingTimeInterval(-cutoffInterval)
        return readSummaries(limit: limit).compactMap { row in
            guard let updatedAt = Self.parseTimestamp(row.lastModified), updatedAt >= cutoff else {
                return nil
            }
            return Self.session(from: row, updatedAt: updatedAt)
        }
    }

    static func parseTimestamp(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed.replacingOccurrences(of: " ", with: "T")

        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: normalized) {
            return date
        }

        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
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

    private struct SummaryRow {
        var conversationID: String
        var title: String
        var preview: String
        var status: String
        var lastModified: String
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

        let sql = """
        SELECT conversation_id, title, preview, status, last_modified_time, workspace_uris, not_fully_idle
        FROM conversation_summaries
        WHERE killed = 0 AND nesting_depth = 0
        ORDER BY last_modified_time DESC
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
                    workspaceURIs: Self.columnText(statement, 5) ?? "",
                    notFullyIdle: sqlite3_column_int(statement, 6) != 0
                )
            )
        }
        return rows
    }

    private static func session(from row: SummaryRow, updatedAt: Date) -> AgentSession {
        let workspacePath = firstWorkspacePath(from: row.workspaceURIs)
        let workspaceName = workspacePath.map(WorkspaceNameResolver.workspaceName(for:)) ?? "Workspace"
        let isRunning = row.notFullyIdle || row.status.uppercased().contains("RUNNING")
        let preview = clipped(row.preview)
        let conversationTitle = clipped(row.title)
        let summary = preview
            ?? conversationTitle
            ?? (isRunning
                ? "Antigravity is thinking in \(workspaceName)."
                : "Antigravity session in \(workspaceName).")

        var session = AgentSession(
            id: row.conversationID,
            title: "Antigravity · \(workspaceName)",
            tool: .antigravity,
            origin: .live,
            phase: isRunning ? .running : .completed,
            summary: summary,
            updatedAt: updatedAt,
            jumpTarget: JumpTarget(
                terminalApp: "Antigravity",
                workspaceName: workspaceName,
                paneTitle: "Antigravity \(row.conversationID.prefix(8))",
                workingDirectory: workspacePath
            )
        )
        session.isHookManaged = true
        session.isProcessAlive = true
        if let preview {
            session.antigravityMetadata = AntigravitySessionMetadata(
                lastAssistantMessage: preview
            )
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

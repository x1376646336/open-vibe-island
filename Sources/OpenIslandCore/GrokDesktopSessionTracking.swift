import Darwin
import Dispatch
import Foundation

public struct GrokSessionMetadata: Equatable, Codable, Sendable {
    public var transcriptPath: String?
    public var initialUserPrompt: String?
    public var lastUserPrompt: String?
    public var lastAssistantMessage: String?
    public var currentTool: String?
    public var model: String?
    public var worktreeBranch: String?

    public init(
        transcriptPath: String? = nil,
        initialUserPrompt: String? = nil,
        lastUserPrompt: String? = nil,
        lastAssistantMessage: String? = nil,
        currentTool: String? = nil,
        model: String? = nil,
        worktreeBranch: String? = nil
    ) {
        self.transcriptPath = transcriptPath
        self.initialUserPrompt = initialUserPrompt
        self.lastUserPrompt = lastUserPrompt
        self.lastAssistantMessage = lastAssistantMessage
        self.currentTool = currentTool
        self.model = model
        self.worktreeBranch = worktreeBranch
    }

    public var isEmpty: Bool {
        transcriptPath == nil
            && initialUserPrompt == nil
            && lastUserPrompt == nil
            && lastAssistantMessage == nil
            && currentTool == nil
            && model == nil
            && worktreeBranch == nil
    }
}

public struct GrokDesktopEventSnapshot: Equatable, Sendable {
    public var phase: SessionPhase
    public var currentTool: String?
    public var pendingPermissionTool: String?
    public var pendingPermissionCount: Int
    public var lastTurnOutcome: String?
    public var model: String?
    public var lastActivityAt: Date?
    public var turnCount: Int
    public var completedTurnCount: Int

    public init(
        phase: SessionPhase = .completed,
        currentTool: String? = nil,
        pendingPermissionTool: String? = nil,
        pendingPermissionCount: Int = 0,
        lastTurnOutcome: String? = nil,
        model: String? = nil,
        lastActivityAt: Date? = nil,
        turnCount: Int = 0,
        completedTurnCount: Int = 0
    ) {
        self.phase = phase
        self.currentTool = currentTool
        self.pendingPermissionTool = pendingPermissionTool
        self.pendingPermissionCount = pendingPermissionCount
        self.lastTurnOutcome = lastTurnOutcome
        self.model = model
        self.lastActivityAt = lastActivityAt
        self.turnCount = turnCount
        self.completedTurnCount = completedTurnCount
    }

    public var effectivePhase: SessionPhase {
        pendingPermissionCount > 0 ? .waitingForApproval : phase
    }
}

public struct GrokDesktopWatchTarget: Equatable, Sendable {
    public var sessionID: String
    public var eventsPath: String
    public var summaryPath: String
    public var workspaceDirectoryPath: String
    public var workingDirectory: String
    public var workspaceName: String
    public var initialSnapshot: GrokDesktopEventSnapshot
    public var initialOffset: UInt64?

    public init(
        sessionID: String,
        eventsPath: String,
        summaryPath: String,
        workspaceDirectoryPath: String,
        workingDirectory: String,
        workspaceName: String,
        initialSnapshot: GrokDesktopEventSnapshot = GrokDesktopEventSnapshot(),
        initialOffset: UInt64? = nil
    ) {
        self.sessionID = sessionID
        self.eventsPath = eventsPath
        self.summaryPath = summaryPath
        self.workspaceDirectoryPath = workspaceDirectoryPath
        self.workingDirectory = workingDirectory
        self.workspaceName = workspaceName
        self.initialSnapshot = initialSnapshot
        self.initialOffset = initialOffset
    }
}

public enum GrokDesktopEventReducer {
    public static func snapshot(for lines: [String]) -> GrokDesktopEventSnapshot {
        var snapshot = GrokDesktopEventSnapshot()
        apply(lines: lines, to: &snapshot)
        return snapshot
    }

    public static func apply(lines: [String], to snapshot: inout GrokDesktopEventSnapshot) {
        for line in lines {
            apply(line: line, to: &snapshot)
        }
    }

    public static func apply(line: String, to snapshot: inout GrokDesktopEventSnapshot) {
        guard let object = grokDesktopJSONObject(for: line),
              let type = object["type"] as? String else {
            return
        }

        if let timestamp = grokDesktopParseTimestamp(object["ts"] as? String) {
            if let existing = snapshot.lastActivityAt {
                if timestamp > existing {
                    snapshot.lastActivityAt = timestamp
                }
            } else {
                snapshot.lastActivityAt = timestamp
            }
        }

        switch type {
        case "turn_started":
            snapshot.phase = .running
            snapshot.currentTool = nil
            snapshot.pendingPermissionTool = nil
            snapshot.pendingPermissionCount = 0
            snapshot.lastTurnOutcome = nil
            if let modelID = nonEmptyString(object["model_id"] as? String) {
                snapshot.model = modelID
            }
            snapshot.turnCount += 1

        case "tool_started":
            snapshot.phase = .running
            if let toolName = nonEmptyString(object["tool_name"] as? String) {
                snapshot.currentTool = toolName
            }

        case "tool_completed":
            let completedTool = nonEmptyString(object["tool_name"] as? String)
            if completedTool == nil || completedTool == snapshot.currentTool {
                snapshot.currentTool = nil
            }

        case "permission_requested":
            snapshot.pendingPermissionCount += 1
            if let toolName = nonEmptyString(object["tool_name"] as? String) {
                snapshot.pendingPermissionTool = toolName
            }

        case "permission_resolved":
            snapshot.pendingPermissionCount = max(0, snapshot.pendingPermissionCount - 1)
            if snapshot.pendingPermissionCount == 0 {
                snapshot.pendingPermissionTool = nil
            }

        case "phase_changed":
            let phaseName = nonEmptyString(object["phase"] as? String)
            if phaseName == "streaming_text"
                || phaseName == "streaming_reasoning"
                || phaseName == "tool_execution"
                || phaseName == "waiting_for_model" {
                snapshot.phase = .running
            }

        case "turn_ended":
            snapshot.phase = .completed
            snapshot.currentTool = nil
            snapshot.pendingPermissionTool = nil
            snapshot.pendingPermissionCount = 0
            snapshot.lastTurnOutcome = nonEmptyString(object["outcome"] as? String)
            snapshot.completedTurnCount += 1

        default:
            break
        }
    }

    public static func events(
        from oldSnapshot: GrokDesktopEventSnapshot,
        to newSnapshot: GrokDesktopEventSnapshot,
        sessionID: String,
        workingDirectory: String,
        workspaceName: String,
        metadata: GrokSessionMetadata?
    ) -> [AgentEvent] {
        var events: [AgentEvent] = []
        let timestamp = newSnapshot.lastActivityAt ?? .now

        if let metadata, !metadata.isEmpty {
            events.append(
                .grokSessionMetadataUpdated(
                    GrokSessionMetadataUpdated(
                        sessionID: sessionID,
                        grokMetadata: metadata,
                        timestamp: timestamp
                    )
                )
            )
        }

        let oldPhase = oldSnapshot.effectivePhase
        let newPhase = newSnapshot.effectivePhase

        if newPhase == .waitingForApproval {
            if oldPhase != .waitingForApproval
                || oldSnapshot.pendingPermissionTool != newSnapshot.pendingPermissionTool {
                let tool = newSnapshot.pendingPermissionTool ?? newSnapshot.currentTool
                let readableTool = tool.map(readableToolName) ?? "a tool"
                events.append(
                    .permissionRequested(
                        PermissionRequested(
                            sessionID: sessionID,
                            request: PermissionRequest(
                                title: "Approve \(readableTool)",
                                summary: "Grok wants to run \(readableTool) in \(workspaceName).",
                                affectedPath: workingDirectory,
                                toolName: tool,
                                requiresTerminalApproval: true
                            ),
                            timestamp: timestamp
                        )
                    )
                )
            }
            return events
        }

        if oldPhase == .waitingForApproval && newPhase == .running {
            events.append(
                .actionableStateResolved(
                    ActionableStateResolved(
                        sessionID: sessionID,
                        summary: activitySummary(for: newSnapshot, workspaceName: workspaceName),
                        timestamp: timestamp
                    )
                )
            )
            return events
        }

        if newPhase == .completed &&
            (oldSnapshot.completedTurnCount != newSnapshot.completedTurnCount || oldPhase != .completed) {
            let outcome = newSnapshot.lastTurnOutcome
            let isInterrupt = outcome == "cancelled"
            let summary = completionSummary(
                outcome: outcome,
                lastAssistantMessage: metadata?.lastAssistantMessage,
                workspaceName: workspaceName
            )
            events.append(
                .sessionCompleted(
                    SessionCompleted(
                        sessionID: sessionID,
                        summary: summary,
                        timestamp: timestamp,
                        isInterrupt: isInterrupt
                    )
                )
            )
            return events
        }

        if newPhase == .running &&
            (oldPhase != .running
                || oldSnapshot.turnCount != newSnapshot.turnCount
                || oldSnapshot.currentTool != newSnapshot.currentTool) {
            events.append(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: sessionID,
                        summary: activitySummary(for: newSnapshot, workspaceName: workspaceName),
                        phase: .running,
                        timestamp: timestamp
                    )
                )
            )
        }

        return events
    }

    static func activitySummary(
        for snapshot: GrokDesktopEventSnapshot,
        workspaceName: String
    ) -> String {
        if let tool = snapshot.currentTool {
            return "Grok is running \(readableToolName(tool)) in \(workspaceName)."
        }
        return "Grok is working in \(workspaceName)."
    }

    static func completionSummary(
        outcome: String?,
        lastAssistantMessage: String?,
        workspaceName: String
    ) -> String {
        if let reply = clipped(lastAssistantMessage), !reply.isEmpty {
            return reply
        }

        switch outcome {
        case "cancelled":
            return "Grok turn cancelled in \(workspaceName)."
        case "error":
            return "Grok failed to finish a turn in \(workspaceName)."
        default:
            return "Grok completed a turn in \(workspaceName)."
        }
    }

    static func readableToolName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = String(trimmed.drop(while: { $0 == "_" }))
        let replaced = stripped.replacingOccurrences(of: "_", with: " ")
        return replaced.isEmpty ? trimmed : replaced
    }

    static func clipped(_ value: String?, limit: Int = 110) -> String? {
        guard let value else { return nil }
        let collapsed = value
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        guard collapsed.count > limit else { return collapsed }
        let endIndex = collapsed.index(collapsed.startIndex, offsetBy: limit - 1)
        return "\(collapsed[..<endIndex])…"
    }

    static func sanitizedUserPrompt(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return nil
        }

        if let start = text.range(of: "<user_query>") {
            text = String(text[start.upperBound...])
            if let end = text.range(of: "</user_query>") {
                text = String(text[..<end.lowerBound])
            }
        }

        if text.contains("<user_info>") && !text.contains("<user_query>") {
            return nil
        }

        let cleanedLines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("@/") }

        return clipped(cleanedLines.joined(separator: " "))
    }
}

public struct GrokDesktopDiscoveryResult: Equatable, Sendable {
    public var sessions: [AgentSession]
    public var snapshotsBySessionID: [String: GrokDesktopEventSnapshot]
    public var watchTargets: [GrokDesktopWatchTarget]
    public var archivedSessionIDs: Set<String>

    public init(
        sessions: [AgentSession] = [],
        snapshotsBySessionID: [String: GrokDesktopEventSnapshot] = [:],
        watchTargets: [GrokDesktopWatchTarget] = [],
        archivedSessionIDs: Set<String> = []
    ) {
        self.sessions = sessions
        self.snapshotsBySessionID = snapshotsBySessionID
        self.watchTargets = watchTargets
        self.archivedSessionIDs = archivedSessionIDs
    }
}

public final class GrokDesktopDiscovery: @unchecked Sendable {
    public static let desktopTerminalAppName = "Grok.app"
    public static let defaultOrphanRunningStaleThreshold: TimeInterval = 1_800

    private struct CachedSessionEntry {
        var summaryMtime: Date?
        var eventsMtime: Date?
        var promptHistoryMtime: Date?
        var indexTitle: String?
        var indexBranch: String?
        var session: AgentSession
        var snapshot: GrokDesktopEventSnapshot
        var watchTarget: GrokDesktopWatchTarget
    }

    public static var defaultApplicationSupportRootURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.grokapp.grok-app", isDirectory: true)
    }

    public let applicationSupportRootURL: URL
    private let fileManager: FileManager
    private let cacheLock = NSLock()
    private var cachedEntriesByDirPath: [String: CachedSessionEntry] = [:]

    public init(
        applicationSupportRootURL: URL = GrokDesktopDiscovery.defaultApplicationSupportRootURL,
        fileManager: FileManager = .default
    ) {
        self.applicationSupportRootURL = applicationSupportRootURL
        self.fileManager = fileManager
    }

    public var sessionsRootURL: URL {
        applicationSupportRootURL
            .appendingPathComponent("agent-home", isDirectory: true)
            .appendingPathComponent("sessions", isDirectory: true)
    }

    public var sessionsIndexURL: URL {
        applicationSupportRootURL.appendingPathComponent("sessions_index.json")
    }

    public func archivedSessionIDs() -> Set<String> {
        loadIndex().archivedSessionIDs
    }

    public func discoverRecentSessions(
        within cutoffInterval: TimeInterval = 86_400,
        orphanRunningStaleThreshold: TimeInterval = GrokDesktopDiscovery.defaultOrphanRunningStaleThreshold,
        now: Date = .now
    ) -> GrokDesktopDiscoveryResult {
        let rootURL = sessionsRootURL
        guard fileManager.fileExists(atPath: rootURL.path) else {
            return GrokDesktopDiscoveryResult()
        }

        let cutoffDate = now.addingTimeInterval(-cutoffInterval)
        let indexData = loadIndex()
        let resourceKeys: Set<URLResourceKey> = [.isDirectoryKey, .contentModificationDateKey]

        guard let workspaceDirs = try? fileManager.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        ) else {
            return GrokDesktopDiscoveryResult(archivedSessionIDs: indexData.archivedSessionIDs)
        }

        var sessions: [AgentSession] = []
        var snapshotsByID: [String: GrokDesktopEventSnapshot] = [:]
        var watchTargets: [GrokDesktopWatchTarget] = []

        for workspaceDir in workspaceDirs {
            guard (try? workspaceDir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                continue
            }

            let sessionDirs = (try? fileManager.contentsOfDirectory(
                at: workspaceDir,
                includingPropertiesForKeys: Array(resourceKeys),
                options: [.skipsHiddenFiles]
            )) ?? []

            for sessionDir in sessionDirs {
                guard (try? sessionDir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                    continue
                }

                let summaryURL = sessionDir.appendingPathComponent("summary.json")
                let eventsURL = sessionDir.appendingPathComponent("events.jsonl")
                guard fileManager.fileExists(atPath: summaryURL.path),
                      fileManager.fileExists(atPath: eventsURL.path) else {
                    continue
                }

                let summaryMtime = modificationDate(of: summaryURL)
                let eventsMeta = fileMetadata(of: eventsURL)
                let eventsMtime = eventsMeta.mtime
                let eventsSize = eventsMeta.size
                // Grok.app maintenance sweeps rewrite `summary.json` (and its
                // `updated_at` / `last_active_at` fields) for weeks-old chats
                // without appending to `events.jsonl`. Ignore summary-only touches
                // once a session has recorded events.
                let activityFileDate: Date = eventsSize > 0
                    ? (eventsMtime ?? summaryMtime ?? .distantPast)
                    : max(summaryMtime ?? .distantPast, eventsMtime ?? .distantPast)
                guard activityFileDate >= cutoffDate else {
                    continue
                }

                let promptHistoryURL = workspaceDir.appendingPathComponent("prompt_history.jsonl")
                let promptHistoryMtime = modificationDate(of: promptHistoryURL)

                let cachedEntry = cacheLock.withLock { cachedEntriesByDirPath[sessionDir.path] }
                if let cached = cachedEntry {
                    if indexData.archivedSessionIDs.contains(cached.session.id) {
                        continue
                    }
                    let cachedIndexEntry = indexData.entriesBySessionID[cached.session.id]
                    let canReuseCache = cached.summaryMtime == summaryMtime
                        && cached.eventsMtime == eventsMtime
                        && cached.promptHistoryMtime == promptHistoryMtime
                        && cached.indexTitle == cachedIndexEntry?.title
                        && cached.indexBranch == cachedIndexEntry?.worktreeBranch
                        && (cached.snapshot.effectivePhase == .completed
                            || now.timeIntervalSince(cached.session.updatedAt) <= orphanRunningStaleThreshold)
                    if canReuseCache {
                        sessions.append(cached.session)
                        snapshotsByID[cached.session.id] = cached.snapshot
                        watchTargets.append(cached.watchTarget)
                        continue
                    }
                }

                guard let summary = Self.readSummary(at: summaryURL) else {
                    continue
                }

                let sessionID = summary.id
                if indexData.archivedSessionIDs.contains(sessionID) {
                    continue
                }

                let indexEntry = indexData.entriesBySessionID[sessionID]
                let eventsTail = Self.readTailLinesWithFileSize(at: eventsURL, maxBytes: 128 * 1_024)
                var snapshot = GrokDesktopEventReducer.snapshot(for: eventsTail.lines)
                if snapshot.model == nil {
                    snapshot.model = summary.currentModelID
                }

                let effectiveUpdatedAt: Date = {
                    if let eventActivityAt = snapshot.lastActivityAt {
                        return eventActivityAt
                    }
                    if eventsSize > 0, let eventsMtime {
                        return eventsMtime
                    }
                    return max(
                        summary.lastActiveAt ?? summary.updatedAt ?? .distantPast,
                        activityFileDate
                    )
                }()
                guard effectiveUpdatedAt >= cutoffDate else {
                    continue
                }
                if snapshot.effectivePhase != .completed,
                   now.timeIntervalSince(effectiveUpdatedAt) > orphanRunningStaleThreshold {
                    snapshot.phase = .completed
                    snapshot.pendingPermissionCount = 0
                    snapshot.pendingPermissionTool = nil
                    snapshot.currentTool = nil
                }

                let workingDirectory = summary.cwd.isEmpty ? workspaceDir.path : summary.cwd
                let workspaceName = WorkspaceNameResolver.workspaceName(for: workingDirectory)
                let chatHistoryURL = sessionDir.appendingPathComponent("chat_history.jsonl")
                let prompts = Self.readPrompts(
                    sessionID: sessionID,
                    promptHistoryURL: promptHistoryURL,
                    chatHistoryURL: chatHistoryURL
                )
                let lastAssistantMessage = GrokDesktopEventReducer.clipped(summary.lastTurnSummary)
                    ?? Self.readLastAssistantMessage(at: chatHistoryURL)

                let branch = nonEmptyString(summary.headBranch) ?? nonEmptyString(indexEntry?.worktreeBranch)
                let effectivePhase = snapshot.effectivePhase
                let sessionSummaryText: String
                switch effectivePhase {
                case .running:
                    sessionSummaryText = GrokDesktopEventReducer.activitySummary(
                        for: snapshot,
                        workspaceName: workspaceName
                    )
                case .waitingForApproval:
                    let tool = snapshot.pendingPermissionTool ?? snapshot.currentTool
                    let readableTool = tool.map(GrokDesktopEventReducer.readableToolName) ?? "a tool"
                    sessionSummaryText = "Grok wants to run \(readableTool) in \(workspaceName)."
                case .waitingForAnswer:
                    sessionSummaryText = "Grok is waiting for your input in \(workspaceName)."
                case .completed:
                    sessionSummaryText = GrokDesktopEventReducer.completionSummary(
                        outcome: snapshot.lastTurnOutcome,
                        lastAssistantMessage: lastAssistantMessage,
                        workspaceName: workspaceName
                    )
                }

                let metadata = GrokSessionMetadata(
                    transcriptPath: eventsURL.path,
                    initialUserPrompt: prompts.initial ?? prompts.latest ?? GrokDesktopEventReducer.clipped(indexEntry?.title ?? summary.generatedTitle ?? summary.sessionSummary),
                    lastUserPrompt: prompts.latest,
                    lastAssistantMessage: lastAssistantMessage,
                    currentTool: effectivePhase == .running ? snapshot.currentTool : nil,
                    model: snapshot.model,
                    worktreeBranch: branch
                )

                let paneTitle = nonEmptyString(indexEntry?.title)
                    ?? nonEmptyString(summary.generatedTitle)
                    ?? nonEmptyString(summary.sessionSummary)
                    ?? "Grok \(sessionID.prefix(8))"

                let permissionRequest: PermissionRequest? = effectivePhase == .waitingForApproval
                    ? PermissionRequest(
                        title: "Approve \(snapshot.pendingPermissionTool.map(GrokDesktopEventReducer.readableToolName) ?? "tool")",
                        summary: sessionSummaryText,
                        affectedPath: workingDirectory,
                        toolName: snapshot.pendingPermissionTool,
                        requiresTerminalApproval: true
                    )
                    : nil

                var session = AgentSession(
                    id: sessionID,
                    title: "Grok · \(workspaceName)",
                    tool: .grokBuild,
                    origin: .live,
                    attachmentState: .attached,
                    phase: effectivePhase,
                    summary: sessionSummaryText,
                    updatedAt: effectiveUpdatedAt,
                    firstSeenAt: summary.createdAt ?? effectiveUpdatedAt,
                    permissionRequest: permissionRequest,
                    jumpTarget: JumpTarget(
                        terminalApp: Self.desktopTerminalAppName,
                        workspaceName: workspaceName,
                        paneTitle: paneTitle,
                        workingDirectory: workingDirectory
                    ),
                    grokMetadata: metadata.isEmpty ? nil : metadata
                )
                session.isGrokAppSession = true
                session.isHookManaged = false

                let watchTarget = GrokDesktopWatchTarget(
                    sessionID: sessionID,
                    eventsPath: eventsURL.path,
                    summaryPath: summaryURL.path,
                    workspaceDirectoryPath: workspaceDir.path,
                    workingDirectory: workingDirectory,
                    workspaceName: workspaceName,
                    initialSnapshot: snapshot,
                    initialOffset: eventsTail.fileSize
                )

                cacheLock.withLock {
                    cachedEntriesByDirPath[sessionDir.path] = CachedSessionEntry(
                        summaryMtime: summaryMtime,
                        eventsMtime: eventsMtime,
                        promptHistoryMtime: promptHistoryMtime,
                        indexTitle: indexEntry?.title,
                        indexBranch: indexEntry?.worktreeBranch,
                        session: session,
                        snapshot: snapshot,
                        watchTarget: watchTarget
                    )
                }

                sessions.append(session)
                snapshotsByID[sessionID] = snapshot
                watchTargets.append(watchTarget)
            }
        }

        sessions.sort { $0.updatedAt > $1.updatedAt }
        return GrokDesktopDiscoveryResult(
            sessions: sessions,
            snapshotsBySessionID: snapshotsByID,
            watchTargets: watchTargets,
            archivedSessionIDs: indexData.archivedSessionIDs
        )
    }

    static func readMetadata(
        for target: GrokDesktopWatchTarget,
        snapshot: GrokDesktopEventSnapshot
    ) -> GrokSessionMetadata {
        let summaryURL = URL(fileURLWithPath: target.summaryPath)
        let summary = Self.readSummary(at: summaryURL)
        let sessionDir = URL(fileURLWithPath: target.eventsPath).deletingLastPathComponent()
        let workspaceDir = URL(fileURLWithPath: target.workspaceDirectoryPath)
        let promptHistoryURL = workspaceDir.appendingPathComponent("prompt_history.jsonl")
        let chatHistoryURL = sessionDir.appendingPathComponent("chat_history.jsonl")

        let prompts = Self.readPrompts(
            sessionID: target.sessionID,
            promptHistoryURL: promptHistoryURL,
            chatHistoryURL: chatHistoryURL
        )

        let effectivePhase = snapshot.effectivePhase
        let lastAssistantMessage = effectivePhase == .completed
            ? (GrokDesktopEventReducer.clipped(summary?.lastTurnSummary)
                ?? Self.readLastAssistantMessage(at: chatHistoryURL))
            : nil

        return GrokSessionMetadata(
            transcriptPath: target.eventsPath,
            initialUserPrompt: prompts.initial ?? prompts.latest ?? GrokDesktopEventReducer.clipped(summary?.generatedTitle ?? summary?.sessionSummary),
            lastUserPrompt: prompts.latest,
            lastAssistantMessage: lastAssistantMessage,
            currentTool: effectivePhase == .running ? snapshot.currentTool : nil,
            model: snapshot.model ?? summary?.currentModelID,
            worktreeBranch: nonEmptyString(summary?.headBranch)
        )
    }

    // MARK: - Private helpers

    private struct IndexEntry {
        var agentSessionID: String
        var title: String?
        var worktreeBranch: String?
        var archived: Bool
    }

    private struct IndexLoadResult {
        var entriesBySessionID: [String: IndexEntry] = [:]
        var archivedSessionIDs: Set<String> = []
    }

    private struct SummaryRecord {
        var id: String
        var cwd: String
        var generatedTitle: String?
        var sessionSummary: String?
        var lastTurnSummary: String?
        var headBranch: String?
        var currentModelID: String?
        var createdAt: Date?
        var updatedAt: Date?
        var lastActiveAt: Date?
    }

    private func loadIndex() -> IndexLoadResult {
        guard fileManager.fileExists(atPath: sessionsIndexURL.path),
              let data = try? Data(contentsOf: sessionsIndexURL),
              let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return IndexLoadResult()
        }

        var result = IndexLoadResult()
        for item in items {
            guard let agentSessionID = nonEmptyString(item["agentSessionId"] as? String) else {
                continue
            }
            let archived = (item["archived"] as? Bool) ?? false
            if archived {
                result.archivedSessionIDs.insert(agentSessionID)
            }
            result.entriesBySessionID[agentSessionID] = IndexEntry(
                agentSessionID: agentSessionID,
                title: nonEmptyString(item["title"] as? String),
                worktreeBranch: nonEmptyString(item["worktreeBranch"] as? String),
                archived: archived
            )
        }
        return result
    }

    private func modificationDate(of url: URL) -> Date? {
        fileMetadata(of: url).mtime
    }

    private func fileMetadata(of url: URL) -> (mtime: Date?, size: UInt64) {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let size = UInt64(max(0, values?.fileSize ?? 0))
        return (values?.contentModificationDate, size)
    }

    private static func readSummary(at url: URL) -> SummaryRecord? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let info = object["info"] as? [String: Any],
              let id = nonEmptyString(info["id"] as? String) else {
            return nil
        }

        return SummaryRecord(
            id: id,
            cwd: (info["cwd"] as? String) ?? "",
            generatedTitle: nonEmptyString(object["generated_title"] as? String),
            sessionSummary: nonEmptyString(object["session_summary"] as? String),
            lastTurnSummary: nonEmptyString(object["last_turn_summary"] as? String),
            headBranch: nonEmptyString(object["head_branch"] as? String),
            currentModelID: nonEmptyString(object["current_model_id"] as? String),
            createdAt: grokDesktopParseTimestamp(object["created_at"] as? String),
            updatedAt: grokDesktopParseTimestamp(object["updated_at"] as? String),
            lastActiveAt: grokDesktopParseTimestamp(object["last_active_at"] as? String)
        )
    }

    private static func readTailLines(at url: URL, maxBytes: UInt64) -> [String] {
        readTailLinesWithFileSize(at: url, maxBytes: maxBytes).lines
    }

    private static func readTailLinesWithFileSize(at url: URL, maxBytes: UInt64) -> (lines: [String], fileSize: UInt64) {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return ([], 0)
        }
        defer { try? handle.close() }

        let size = (try? handle.seekToEnd()) ?? 0
        guard size > 0 else { return ([], 0) }

        let startOffset = size > maxBytes ? size - maxBytes : 0
        do {
            try handle.seek(toOffset: startOffset)
            guard var data = try handle.readToEnd(), !data.isEmpty else {
                return ([], size)
            }
            if startOffset > 0 {
                if let firstNewline = data.firstIndex(of: UInt8(ascii: "\n")) {
                    data.removeSubrange(...firstNewline)
                } else {
                    return ([], size)
                }
            }
            let text = String(decoding: data, as: UTF8.self)
            return (text.components(separatedBy: .newlines).filter { !$0.isEmpty }, size)
        } catch {
            return ([], size)
        }
    }

    private static func readPrompts(
        sessionID: String,
        promptHistoryURL: URL,
        chatHistoryURL: URL
    ) -> (initial: String?, latest: String?) {
        let lines = readTailLines(at: promptHistoryURL, maxBytes: 128 * 1_024)
        var initialPrompt: String?
        var latestPrompt: String?

        for line in lines {
            guard let object = grokDesktopJSONObject(for: line),
                  (object["session_id"] as? String) == sessionID,
                  let prompt = GrokDesktopEventReducer.sanitizedUserPrompt(object["prompt"] as? String) else {
                continue
            }
            if initialPrompt == nil {
                initialPrompt = prompt
            }
            latestPrompt = prompt
        }

        if latestPrompt != nil {
            return (initialPrompt, latestPrompt)
        }

        let chatLines = readTailLines(at: chatHistoryURL, maxBytes: 128 * 1_024)
        for line in chatLines {
            guard let object = grokDesktopJSONObject(for: line),
                  (object["type"] as? String) == "user",
                  object["synthetic_reason"] == nil else {
                continue
            }
            let rawText = extractedMessageText(from: object["content"])
            guard let prompt = GrokDesktopEventReducer.sanitizedUserPrompt(rawText) else {
                continue
            }
            if initialPrompt == nil {
                initialPrompt = prompt
            }
            latestPrompt = prompt
        }
        return (initialPrompt, latestPrompt)
    }

    private static func readLastAssistantMessage(at chatHistoryURL: URL) -> String? {
        let lines = readTailLines(at: chatHistoryURL, maxBytes: 64 * 1_024)
        for line in lines.reversed() {
            guard let object = grokDesktopJSONObject(for: line),
                  (object["type"] as? String) == "assistant" else {
                continue
            }
            if let text = GrokDesktopEventReducer.clipped(extractedMessageText(from: object["content"])) {
                return text
            }
        }
        return nil
    }

    private static func extractedMessageText(from content: Any?) -> String? {
        if let text = content as? String {
            return nonEmptyString(text)
        }
        guard let blocks = content as? [[String: Any]] else {
            return nil
        }
        let parts = blocks.compactMap { block -> String? in
            guard (block["type"] as? String) == "text" else { return nil }
            return nonEmptyString(block["text"] as? String)
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " ")
    }
}

public enum GrokDesktopSessionReconciler {
    public static func reconciliationEvents(
        for sessions: [AgentSession],
        archivedSessionIDs: Set<String>
    ) -> [AgentEvent] {
        sessions.compactMap { session in
            guard session.isGrokAppSession,
                  !session.isSessionEnded,
                  archivedSessionIDs.contains(session.id) else {
                return nil
            }
            return .sessionCompleted(
                SessionCompleted(
                    sessionID: session.id,
                    summary: "Grok session was archived in Grok.app.",
                    timestamp: .now,
                    isInterrupt: true,
                    isSessionEnd: true
                )
            )
        }
    }
}

public final class GrokDesktopWatcher: @unchecked Sendable {
    private struct Observation {
        var target: GrokDesktopWatchTarget
        var offset: UInt64 = 0
        var pendingBuffer = Data()
        var snapshot: GrokDesktopEventSnapshot
    }

    public var eventHandler: (@Sendable (AgentEvent) -> Void)?

    private let pollInterval: TimeInterval
    private let queue = DispatchQueue(label: "app.openisland.grok.desktop-watcher")
    private var timer: DispatchSourceTimer?
    private var observations: [String: Observation] = [:]
    private var fileWatchers: [String: DispatchSourceFileSystemObject] = [:]

    public init(pollInterval: TimeInterval = 1.0) {
        self.pollInterval = pollInterval
    }

    deinit {
        stop()
    }

    public func sync(targets: [GrokDesktopWatchTarget]) {
        queue.sync {
            syncLocked(targets: targets)
        }
    }

    public func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
            for watcher in fileWatchers.values {
                watcher.cancel()
            }
            fileWatchers.removeAll()
            observations.removeAll()
        }
    }

    private func syncLocked(targets: [GrokDesktopWatchTarget]) {
        let targetMap = Dictionary(uniqueKeysWithValues: targets.map { ($0.sessionID, $0) })

        for (sessionID, existing) in observations {
            guard let updatedTarget = targetMap[sessionID] else {
                removeFileWatcherLocked(for: sessionID)
                continue
            }
            if existing.target.eventsPath != updatedTarget.eventsPath {
                removeFileWatcherLocked(for: sessionID)
            }
        }

        observations = observations.reduce(into: [:]) { partialResult, pair in
            guard let updatedTarget = targetMap[pair.key] else {
                return
            }

            if pair.value.target.eventsPath == updatedTarget.eventsPath {
                var preserved = pair.value
                preserved.target = updatedTarget
                partialResult[pair.key] = preserved
            } else {
                partialResult[pair.key] = makeObservation(for: updatedTarget)
            }
        }

        for target in targets where observations[target.sessionID] == nil {
            observations[target.sessionID] = makeObservation(for: target)
        }

        if observations.isEmpty {
            timer?.cancel()
            timer = nil
            for watcher in fileWatchers.values {
                watcher.cancel()
            }
            fileWatchers.removeAll()
            return
        }

        for target in targets where fileWatchers[target.sessionID] == nil {
            installFileWatcherLocked(for: target)
        }

        if timer == nil {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + pollInterval, repeating: pollInterval)
            timer.setEventHandler { [weak self] in
                self?.pollLocked()
            }
            self.timer = timer
            timer.resume()
        }

        pollLocked()
    }

    private func installFileWatcherLocked(for target: GrokDesktopWatchTarget) {
        let fd = Darwin.open(target.eventsPath, O_EVTONLY)
        guard fd >= 0 else { return }
        let sessionID = target.sessionID
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .rename, .delete],
            queue: queue
        )
        source.setEventHandler { [weak self, weak source] in
            guard let self else { return }
            let flags = source?.data ?? []
            if flags.contains(.delete) || flags.contains(.rename) {
                self.removeFileWatcherLocked(for: sessionID)
            }
            self.pollSessionLocked(sessionID)
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        fileWatchers[sessionID] = source
        source.resume()
    }

    private func removeFileWatcherLocked(for sessionID: String) {
        if let watcher = fileWatchers.removeValue(forKey: sessionID) {
            watcher.cancel()
        }
    }

    private func pollLocked() {
        let sessionIDs = Array(observations.keys)
        for sessionID in sessionIDs {
            pollSessionLocked(sessionID)
            if fileWatchers[sessionID] == nil, let target = observations[sessionID]?.target {
                installFileWatcherLocked(for: target)
            }
        }
    }

    private func pollSessionLocked(_ sessionID: String) {
        guard var observation = observations[sessionID] else {
            return
        }

        let events = refresh(observation: &observation)
        observations[sessionID] = observation
        events.forEach { eventHandler?($0) }
    }

    private func makeObservation(for target: GrokDesktopWatchTarget) -> Observation {
        let fileURL = URL(fileURLWithPath: target.eventsPath)
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let handle = try? FileHandle(forReadingFrom: fileURL) else {
            return Observation(target: target, snapshot: target.initialSnapshot)
        }
        defer { try? handle.close() }

        let fileSize = (try? handle.seekToEnd()) ?? 0
        let initialOffset = target.initialOffset.map { min($0, fileSize) } ?? fileSize
        return Observation(
            target: target,
            offset: initialOffset,
            pendingBuffer: Data(),
            snapshot: target.initialSnapshot
        )
    }

    private func refresh(observation: inout Observation) -> [AgentEvent] {
        let fileURL = URL(fileURLWithPath: observation.target.eventsPath)
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let fileHandle = try? FileHandle(forReadingFrom: fileURL) else {
            return []
        }
        defer { try? fileHandle.close() }

        let fileSize = (try? fileHandle.seekToEnd()) ?? 0
        if fileSize < observation.offset {
            observation.offset = 0
            observation.pendingBuffer.removeAll(keepingCapacity: false)
            observation.snapshot = GrokDesktopEventSnapshot()
        }

        do {
            try fileHandle.seek(toOffset: observation.offset)
            let data = try fileHandle.readToEnd() ?? Data()
            guard !data.isEmpty else {
                return []
            }

            observation.offset += UInt64(data.count)
            observation.pendingBuffer.append(data)

            let lines = completeLines(from: &observation.pendingBuffer)
            guard !lines.isEmpty else {
                return []
            }

            let oldSnapshot = observation.snapshot
            GrokDesktopEventReducer.apply(lines: lines, to: &observation.snapshot)

            let shouldReadSummary = oldSnapshot.completedTurnCount != observation.snapshot.completedTurnCount
                || oldSnapshot.turnCount != observation.snapshot.turnCount
                || oldSnapshot.effectivePhase != observation.snapshot.effectivePhase
            let metadata: GrokSessionMetadata? = shouldReadSummary
                ? GrokDesktopDiscovery.readMetadata(for: observation.target, snapshot: observation.snapshot)
                : (observation.snapshot.currentTool != oldSnapshot.currentTool
                    ? GrokSessionMetadata(
                        transcriptPath: observation.target.eventsPath,
                        currentTool: observation.snapshot.currentTool,
                        model: observation.snapshot.model
                    )
                    : nil)

            return GrokDesktopEventReducer.events(
                from: oldSnapshot,
                to: observation.snapshot,
                sessionID: observation.target.sessionID,
                workingDirectory: observation.target.workingDirectory,
                workspaceName: observation.target.workspaceName,
                metadata: metadata
            )
        } catch {
            return []
        }
    }

    private func completeLines(from buffer: inout Data) -> [String] {
        let newline = UInt8(ascii: "\n")
        var lines: [String] = []

        while let newlineIndex = buffer.firstIndex(of: newline) {
            let lineData = buffer.prefix(upTo: newlineIndex)
            buffer.removeSubrange(...newlineIndex)

            guard !lineData.isEmpty else {
                continue
            }

            lines.append(String(decoding: lineData, as: UTF8.self))
        }

        return lines
    }
}

private func nonEmptyString(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
          !trimmed.isEmpty else {
        return nil
    }
    return trimmed
}

private func grokDesktopJSONObject(for line: String) -> [String: Any]? {
    guard let data = line.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data),
          let dict = object as? [String: Any] else {
        return nil
    }
    return dict
}

private func grokDesktopParseTimestamp(_ string: String?) -> Date? {
    guard let string = nonEmptyString(string) else {
        return nil
    }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let parsed = formatter.date(from: string) {
        return parsed
    }
    let fallbackFormatter = ISO8601DateFormatter()
    fallbackFormatter.formatOptions = [.withInternetDateTime]
    return fallbackFormatter.date(from: string)
}

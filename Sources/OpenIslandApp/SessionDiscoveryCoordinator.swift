import Foundation
import Observation
import OpenIslandCore

@MainActor
@Observable
final class SessionDiscoveryCoordinator {

    /// Raw I/O results collected off the main thread during startup.
    struct StartupDiscoveryPayload: Sendable {
        var codexRecords: [CodexTrackedSessionRecord]
        var codexRecordsNeedPrune: Bool
        var claudeRecords: [ClaudeTrackedSessionRecord]
        var claudeRecordsNeedPrune: Bool
        var openCodeRecords: [OpenCodeTrackedSessionRecord]
        var openCodeRecordsNeedPrune: Bool
        var cursorRecords: [CursorTrackedSessionRecord]
        var cursorRecordsNeedPrune: Bool
        var piRecords: [PiTrackedSessionRecord]
        var piRecordsNeedPrune: Bool
        var discoveredCodexRecords: [CodexTrackedSessionRecord]
        var discoveredClaudeSessions: [AgentSession]
        var discoveredGrokDesktopResult: GrokDesktopDiscoveryResult
        var discoveredAntigravitySessions: [AgentSession]
        var hooksBinaryURL: URL?
    }

    @ObservationIgnored
    var syntheticClaudeSessionPrefix = ""

    @ObservationIgnored
    var onStatusMessage: ((String) -> Void)?

    @ObservationIgnored
    var stateAccessor: (() -> SessionState)?

    @ObservationIgnored
    var stateUpdater: ((SessionState) -> Void)?

    @ObservationIgnored
    var onStateChanged: (() -> Void)?

    @ObservationIgnored
    var onAgentEvent: ((AgentEvent) -> Void)?

    @ObservationIgnored
    var onGrokDesktopEvent: ((AgentEvent) -> Void)?

    @ObservationIgnored
    private let codexSessionStore = CodexSessionStore()

    @ObservationIgnored
    private let claudeSessionRegistry = ClaudeSessionRegistry()

    @ObservationIgnored
    private let openCodeSessionRegistry = OpenCodeSessionRegistry()

    @ObservationIgnored
    private let cursorSessionRegistry = CursorSessionRegistry()

    @ObservationIgnored
    private let piSessionRegistry = PiSessionRegistry()

    @ObservationIgnored
    let codexRolloutWatcher = CodexRolloutWatcher()

    @ObservationIgnored
    private let codexRolloutDiscovery = CodexRolloutDiscovery()

    @ObservationIgnored
    private let claudeTranscriptDiscovery = ClaudeTranscriptDiscovery()

    @ObservationIgnored
    let grokDesktopWatcher = GrokDesktopWatcher()

    @ObservationIgnored
    private let grokDesktopDiscovery = GrokDesktopDiscovery()

    @ObservationIgnored
    private let antigravityConversationDiscovery = AntigravityConversationDiscovery()

    @ObservationIgnored
    private var antigravityStatusMonitor: AntigravityStatusMonitor?

    @ObservationIgnored
    private var grokWatchTargetsByID: [String: GrokDesktopWatchTarget] = [:]

    private struct KnownGrokDesktopState: Equatable {
        var snapshot: GrokDesktopEventSnapshot?
        var phase: SessionPhase
        var updatedAt: Date
        var handledCompletedTurns: Int
        var handledPermissionCount: Int
    }

    @ObservationIgnored
    private var knownGrokDesktopStates: [String: KnownGrokDesktopState] = [:]

    @ObservationIgnored
    private var isEmittingGrokDiscoveryNotifications = false

    @ObservationIgnored
    var idleSessionCleanupCutoffProvider: (() -> Date?)?

    @ObservationIgnored
    private var expiredIdleUpdatedAtByID: [String: Date] = [:]

    @ObservationIgnored
    private let coordinatorStartDate = Date.now

    @ObservationIgnored
    private var codexSessionPersistenceTask: Task<Void, Never>?

    @ObservationIgnored
    private var claudeSessionPersistenceTask: Task<Void, Never>?

    @ObservationIgnored
    private var openCodeSessionPersistenceTask: Task<Void, Never>?

    @ObservationIgnored
    private var cursorSessionPersistenceTask: Task<Void, Never>?

    @ObservationIgnored
    private var piSessionPersistenceTask: Task<Void, Never>?

    private var state: SessionState {
        get { stateAccessor?() ?? SessionState() }
        set {
            stateUpdater?(newValue)
            onStateChanged?()
        }
    }

    // MARK: - Startup discovery

    /// Performs all startup file I/O off the main thread and returns the raw results.
    nonisolated func loadStartupDiscoveryPayload() -> StartupDiscoveryPayload {
        let cutoff = Date.now.addingTimeInterval(-86_400)

        let allCodex = (try? codexSessionStore.load()) ?? []
        let codexRecords = allCodex.filter { $0.updatedAt >= cutoff && $0.shouldRestoreToLiveState }

        let allClaude = (try? claudeSessionRegistry.load()) ?? []
        let claudeRecords = allClaude.filter { $0.updatedAt >= cutoff && $0.shouldRestoreToLiveState }

        let allOpenCode = (try? openCodeSessionRegistry.load()) ?? []
        let openCodeRecords = allOpenCode.filter { $0.updatedAt >= cutoff }

        let allCursor = (try? cursorSessionRegistry.load()) ?? []
        let cursorRecords = allCursor.filter { $0.updatedAt >= cutoff && $0.shouldRestoreToLiveState }

        let allPi = (try? piSessionRegistry.load()) ?? []
        let piRecords = allPi.filter {
            $0.updatedAt >= cutoff && ($0.tool == .pi || $0.tool == .ohMyPi)
        }

        let discoveredCodex = codexRolloutDiscovery.discoverRecentSessions()
        let discoveredClaude = claudeTranscriptDiscovery.discoverRecentSessions()
        let discoveredGrokDesktop = grokDesktopDiscovery.discoverRecentSessions()
        let discoveredAntigravity = antigravityConversationDiscovery.discoverRecentSessions()

        return StartupDiscoveryPayload(
            codexRecords: codexRecords,
            codexRecordsNeedPrune: codexRecords != allCodex,
            claudeRecords: claudeRecords,
            claudeRecordsNeedPrune: claudeRecords != allClaude,
            openCodeRecords: openCodeRecords,
            openCodeRecordsNeedPrune: openCodeRecords != allOpenCode,
            cursorRecords: cursorRecords,
            cursorRecordsNeedPrune: cursorRecords != allCursor,
            piRecords: piRecords,
            piRecordsNeedPrune: piRecords != allPi,
            discoveredCodexRecords: discoveredCodex,
            discoveredClaudeSessions: discoveredClaude,
            discoveredGrokDesktopResult: discoveredGrokDesktop,
            discoveredAntigravitySessions: discoveredAntigravity,
            hooksBinaryURL: HooksBinaryLocator.locate(
                executableDirectory: Bundle.main.executableURL?.deletingLastPathComponent()
            )
        )
    }

    /// Applies startup discovery results on the main thread after background I/O completes.
    /// Returns the hooksBinaryURL found during startup.
    func applyStartupDiscoveryPayload(_ payload: StartupDiscoveryPayload) {
        // Prune stale records if needed.
        if payload.codexRecordsNeedPrune {
            try? codexSessionStore.save(payload.codexRecords)
        }
        if payload.claudeRecordsNeedPrune {
            try? claudeSessionRegistry.save(payload.claudeRecords)
        }
        if payload.openCodeRecordsNeedPrune {
            try? openCodeSessionRegistry.save(payload.openCodeRecords)
        }
        if payload.cursorRecordsNeedPrune {
            try? cursorSessionRegistry.save(payload.cursorRecords)
        }
        if payload.piRecordsNeedPrune {
            try? piSessionRegistry.save(payload.piRecords)
        }

        // Restore persisted Codex sessions.
        let restoredCodex = payload.codexRecords
            .map(\.restorableSession)
            .filter { !shouldSuppressIdleDiscoveredSession($0) }
        if !restoredCodex.isEmpty {
            state = SessionState(sessions: restoredCodex)
            onStatusMessage?("Restored \(restoredCodex.count) recent Codex session(s) from local cache.")
        }

        // Restore persisted Claude sessions.
        let restoredClaude = payload.claudeRecords
            .map(\.restorableSession)
            .filter { !shouldSuppressIdleDiscoveredSession($0) }
        if !restoredClaude.isEmpty {
            state = SessionState(sessions: mergeDiscoveredSessions(restoredClaude))
            onStatusMessage?("Restored \(restoredClaude.count) recent Claude session(s) from local registry.")
        }

        // Restore persisted OpenCode sessions.
        let restoredOpenCode = payload.openCodeRecords
            .map(\.restorableSession)
            .filter { !shouldSuppressIdleDiscoveredSession($0) }
        if !restoredOpenCode.isEmpty {
            state = SessionState(sessions: mergeDiscoveredSessions(restoredOpenCode))
            onStatusMessage?("Restored \(restoredOpenCode.count) recent OpenCode session(s) from local registry.")
        }

        // Restore persisted Cursor sessions.
        let restoredCursor = payload.cursorRecords
            .map(\.restorableSession)
            .filter { !shouldSuppressIdleDiscoveredSession($0) }
        if !restoredCursor.isEmpty {
            state = SessionState(sessions: mergeDiscoveredSessions(restoredCursor))
            onStatusMessage?("Restored \(restoredCursor.count) recent Cursor session(s) from local registry.")
        }

        let restoredAt = Date.now
        let restoredPi = payload.piRecords
            .map { $0.restorableSession(at: restoredAt) }
            .filter { !shouldSuppressIdleDiscoveredSession($0) }
        if !restoredPi.isEmpty {
            state = SessionState(sessions: mergeDiscoveredSessions(restoredPi))
            onStatusMessage?("Restored \(restoredPi.count) recent Pi session(s) from local registry.")
        }

        // Merge discovered Codex sessions.
        let discoveredCodex = payload.discoveredCodexRecords
            .map(\.session)
            .filter { !shouldSuppressIdleDiscoveredSession($0) }
        if !discoveredCodex.isEmpty {
            let mergedSessions = mergeDiscoveredSessions(discoveredCodex)
            state = SessionState(sessions: mergedSessions)
            scheduleCodexSessionPersistence()
            onStatusMessage?("Discovered \(discoveredCodex.count) recent Codex session(s) from local rollouts.")
        }

        // Merge discovered Claude sessions.
        let discoveredClaude = payload.discoveredClaudeSessions
            .filter { !shouldSuppressIdleDiscoveredSession($0) }
        if !discoveredClaude.isEmpty {
            let mergedSessions = mergeDiscoveredSessions(discoveredClaude)
            state = SessionState(sessions: mergedSessions)
            scheduleClaudeSessionPersistence()
            onStatusMessage?("Discovered \(discoveredClaude.count) recent Claude session(s) from local transcripts.")
        }

        // Merge discovered Grok.app sessions.
        applyGrokDesktopDiscovery(payload.discoveredGrokDesktopResult, emitLiveNotifications: false)
        applyAntigravityDiscovery(payload.discoveredAntigravitySessions)

        // Sync rollout and Grok.app tracking with current sessions.
        refreshCodexRolloutTracking()
        refreshGrokDesktopTracking()
    }

    // MARK: - Merge & discovery

    func mergeDiscoveredSessions(_ discoveredSessions: [AgentSession]) -> [AgentSession] {
        var mergedByID = Dictionary(uniqueKeysWithValues: state.sessions.map { ($0.id, $0) })

        for discovered in discoveredSessions {
            if let existing = mergedByID[discovered.id] {
                mergedByID[discovered.id] = merge(discovered: discovered, into: existing)
            } else if let existingID = existingSessionID(matchingTranscriptOf: discovered, in: mergedByID) {
                mergedByID[existingID] = merge(discovered: discovered, into: mergedByID[existingID]!)
            } else {
                mergedByID[discovered.id] = discovered
            }
        }

        return Array(mergedByID.values)
    }

    private func existingSessionID(
        matchingTranscriptOf discovered: AgentSession,
        in sessions: [String: AgentSession]
    ) -> String? {
        guard let discoveredPath = discovered.claudeMetadata?.transcriptPath,
              !discoveredPath.isEmpty else {
            return nil
        }

        return sessions.first(where: {
            $0.value.claudeMetadata?.transcriptPath == discoveredPath
        })?.key
    }

    private func merge(discovered: AgentSession, into existing: AgentSession) -> AgentSession {
        var merged = existing
        // Guard against Antigravity's lagging summary/checkpoint writes reopening a completed turn.
        let isStaleAntigravityReopen = existing.tool == .antigravity
            && existing.phase == .completed
            && discovered.phase == .running
            && discovered.antigravityMetadata?.lastTurnStartedAt.map { $0 <= existing.updatedAt } == true
        let discoveredIsNewer = !isStaleAntigravityReopen && discovered.updatedAt >= existing.updatedAt

        if discoveredIsNewer {
            merged.title = discovered.title
            merged.updatedAt = discovered.updatedAt
            let preservesDesktopRequest = (
                discovered.isCodexAppSession
                    || discovered.isGrokAppSession
                    || (discovered.tool == .antigravity && discovered.phase == .running)
            ) && (
                (existing.phase == .waitingForApproval && existing.permissionRequest != nil && discovered.permissionRequest == nil)
                    || (existing.phase == .waitingForAnswer && existing.questionPrompt != nil && discovered.questionPrompt == nil)
            )
            // Rollouts do not carry the hook bridge's actionable requests.
            // Only the request lifecycle should dismiss those controls.
            if !preservesDesktopRequest {
                merged.phase = discovered.phase
                merged.summary = discovered.summary
                merged.permissionRequest = discovered.permissionRequest
                merged.questionPrompt = discovered.questionPrompt
            }
        }

        merged.origin = existing.origin ?? discovered.origin
        merged.attachmentState = mergeAttachmentState(existing.attachmentState, discovered.attachmentState)
        if existing.tool == .codex,
           existing.jumpTarget?.terminalApp.caseInsensitiveCompare("Unknown") == .orderedSame,
           discovered.jumpTarget?.terminalApp == "Codex.app" {
            merged.jumpTarget = discovered.jumpTarget
        } else {
            merged.jumpTarget = existing.jumpTarget ?? discovered.jumpTarget
        }
        merged.codexMetadata = mergeCodexMetadata(existing.codexMetadata, discovered.codexMetadata)
        merged.claudeMetadata = mergeClaudeMetadata(existing.claudeMetadata, discovered.claudeMetadata)
        merged.openCodeMetadata = mergeOpenCodeMetadata(existing.openCodeMetadata, discovered.openCodeMetadata)
        merged.cursorMetadata = mergeCursorMetadata(existing.cursorMetadata, discovered.cursorMetadata)
        merged.piMetadata = mergePiMetadata(existing.piMetadata, discovered.piMetadata)
        merged.antigravityMetadata = mergeAntigravityMetadata(
            existing.antigravityMetadata,
            discovered.antigravityMetadata,
            resultingPhase: merged.phase,
            allowDiscoveredReply: discoveredIsNewer && discovered.phase == .completed
        )
        merged.grokMetadata = mergeGrokMetadata(existing.grokMetadata, discovered.grokMetadata)
        // Once a session is identified as a Codex.app or Grok.app session by
        // any source, preserve that flag so liveness uses the app-level check
        // instead of subprocess polling.
        merged.isCodexAppSession = existing.isCodexAppSession || discovered.isCodexAppSession
        merged.isGrokAppSession = existing.isGrokAppSession || discovered.isGrokAppSession
        // Preserve the monitor's liveness decision. Re-reading an unchanged
        // rollout must not override a confirmed app quit or an ended thread.
        // The next monitoring pass applies app-level liveness.

        return merged
    }

    private func mergeOpenCodeMetadata(
        _ existing: OpenCodeSessionMetadata?,
        _ discovered: OpenCodeSessionMetadata?
    ) -> OpenCodeSessionMetadata? {
        guard let existing else {
            return discovered?.isEmpty == true ? nil : discovered
        }

        guard let discovered else {
            return existing.isEmpty ? nil : existing
        }

        let merged = OpenCodeSessionMetadata(
            initialUserPrompt: existing.initialUserPrompt ?? discovered.initialUserPrompt ?? discovered.lastUserPrompt,
            lastUserPrompt: discovered.lastUserPrompt ?? existing.lastUserPrompt,
            lastAssistantMessage: discovered.lastAssistantMessage ?? existing.lastAssistantMessage,
            currentTool: discovered.currentTool ?? existing.currentTool,
            currentToolInputPreview: discovered.currentToolInputPreview ?? existing.currentToolInputPreview,
            model: discovered.model ?? existing.model
        )
        return merged.isEmpty ? nil : merged
    }

    private func mergePiMetadata(
        _ existing: PiSessionMetadata?,
        _ discovered: PiSessionMetadata?
    ) -> PiSessionMetadata? {
        guard let existing else {
            return discovered?.isEmpty == true ? nil : discovered
        }
        guard let discovered else {
            return existing.isEmpty ? nil : existing
        }
        let merged = PiSessionMetadata.merged(existing: existing, update: discovered)
        return merged.isEmpty ? nil : merged
    }

    private func mergeAntigravityMetadata(
        _ existing: AntigravitySessionMetadata?,
        _ discovered: AntigravitySessionMetadata?,
        resultingPhase: SessionPhase,
        allowDiscoveredReply: Bool
    ) -> AntigravitySessionMetadata? {
        guard let existing else {
            return discovered?.isEmpty == true ? nil : discovered
        }
        guard let discovered else {
            return existing.isEmpty ? nil : existing
        }

        let isCompleted = resultingPhase == .completed
        let replyMessage = isCompleted && allowDiscoveredReply
            ? (discovered.lastAssistantMessage ?? existing.lastAssistantMessage)
            : existing.lastAssistantMessage
        let replyBody = isCompleted && allowDiscoveredReply
            ? (discovered.lastAssistantMessageBody ?? existing.lastAssistantMessageBody)
            : existing.lastAssistantMessageBody

        let mergedUserPrompt = existing.lastUserPrompt ?? discovered.lastUserPrompt
        let mergedParentID: String? = mergedUserPrompt != nil
            ? nil
            : (discovered.parentConversationID ?? existing.parentConversationID)

        let merged = AntigravitySessionMetadata(
            transcriptPath: existing.transcriptPath ?? discovered.transcriptPath,
            artifactDirectoryPath: existing.artifactDirectoryPath ?? discovered.artifactDirectoryPath,
            modelName: existing.modelName ?? discovered.modelName,
            initialUserPrompt: existing.initialUserPrompt ?? discovered.initialUserPrompt ?? discovered.lastUserPrompt,
            lastUserPrompt: mergedUserPrompt,
            lastAssistantMessage: replyMessage,
            lastAssistantMessageBody: replyBody,
            currentTool: isCompleted ? nil : (existing.currentTool ?? discovered.currentTool),
            currentToolInputPreview: isCompleted ? nil : (existing.currentToolInputPreview ?? discovered.currentToolInputPreview),
            lastTurnStartedAt: [existing.lastTurnStartedAt, discovered.lastTurnStartedAt].compactMap { $0 }.max(),
            parentConversationID: mergedParentID
        )
        return merged.isEmpty ? nil : merged
    }

    private func mergeGrokMetadata(
        _ existing: GrokSessionMetadata?,
        _ discovered: GrokSessionMetadata?
    ) -> GrokSessionMetadata? {
        guard let existing else {
            return discovered?.isEmpty == true ? nil : discovered
        }
        guard let discovered else {
            return existing.isEmpty ? nil : existing
        }

        let merged = GrokSessionMetadata(
            transcriptPath: discovered.transcriptPath ?? existing.transcriptPath,
            initialUserPrompt: existing.initialUserPrompt ?? discovered.initialUserPrompt ?? discovered.lastUserPrompt,
            lastUserPrompt: discovered.lastUserPrompt ?? existing.lastUserPrompt,
            lastAssistantMessage: discovered.lastAssistantMessage ?? existing.lastAssistantMessage,
            currentTool: discovered.currentTool ?? existing.currentTool,
            model: discovered.model ?? existing.model,
            worktreeBranch: discovered.worktreeBranch ?? existing.worktreeBranch
        )
        return merged.isEmpty ? nil : merged
    }

    private func mergeCursorMetadata(
        _ existing: CursorSessionMetadata?,
        _ discovered: CursorSessionMetadata?
    ) -> CursorSessionMetadata? {
        guard let existing else {
            return discovered?.isEmpty == true ? nil : discovered
        }

        guard let discovered else {
            return existing.isEmpty ? nil : existing
        }

        let merged = CursorSessionMetadata(
            conversationId: discovered.conversationId ?? existing.conversationId,
            generationId: discovered.generationId ?? existing.generationId,
            workspaceRoots: discovered.workspaceRoots ?? existing.workspaceRoots,
            initialUserPrompt: existing.initialUserPrompt ?? discovered.initialUserPrompt ?? discovered.lastUserPrompt,
            lastUserPrompt: discovered.lastUserPrompt ?? existing.lastUserPrompt,
            lastAssistantMessage: discovered.lastAssistantMessage ?? existing.lastAssistantMessage,
            currentTool: discovered.currentTool ?? existing.currentTool,
            currentToolInputPreview: discovered.currentToolInputPreview ?? existing.currentToolInputPreview,
            currentCommandPreview: discovered.currentCommandPreview ?? existing.currentCommandPreview,
            model: discovered.model ?? existing.model,
            transcriptPath: discovered.transcriptPath ?? existing.transcriptPath
        )
        return merged.isEmpty ? nil : merged
    }

    private func mergeAttachmentState(
        _ existing: SessionAttachmentState,
        _ discovered: SessionAttachmentState
    ) -> SessionAttachmentState {
        switch (existing, discovered) {
        case (.attached, _), (_, .attached):
            .attached
        case (.stale, _), (_, .stale):
            .stale
        case (.detached, .detached):
            .detached
        }
    }

    private func mergeCodexMetadata(
        _ existing: CodexSessionMetadata?,
        _ discovered: CodexSessionMetadata?
    ) -> CodexSessionMetadata? {
        let existing = existing?.sanitizedPrompts
        let discovered = discovered?.sanitizedPrompts
        guard let existing else {
            return discovered?.isEmpty == true ? nil : discovered
        }

        guard let discovered else {
            return existing.isEmpty ? nil : existing
        }

        let initialUserPrompt = existing.initialUserPrompt ?? discovered.initialUserPrompt ?? discovered.lastUserPrompt

        let merged = CodexSessionMetadata(
            transcriptPath: discovered.transcriptPath ?? existing.transcriptPath,
            initialUserPrompt: initialUserPrompt,
            lastUserPrompt: discovered.lastUserPrompt ?? existing.lastUserPrompt,
            lastAssistantMessage: discovered.lastAssistantMessage ?? existing.lastAssistantMessage,
            currentTool: discovered.currentTool ?? existing.currentTool,
            currentCommandPreview: discovered.currentCommandPreview ?? existing.currentCommandPreview
        )
        return merged.isEmpty ? nil : merged
    }

    private func mergeClaudeMetadata(
        _ existing: ClaudeSessionMetadata?,
        _ discovered: ClaudeSessionMetadata?
    ) -> ClaudeSessionMetadata? {
        guard let existing else {
            return discovered?.isEmpty == true ? nil : discovered
        }

        guard let discovered else {
            return existing.isEmpty ? nil : existing
        }

        let merged = ClaudeSessionMetadata(
            transcriptPath: discovered.transcriptPath ?? existing.transcriptPath,
            initialUserPrompt: existing.initialUserPrompt ?? discovered.initialUserPrompt ?? discovered.lastUserPrompt,
            lastUserPrompt: discovered.lastUserPrompt ?? existing.lastUserPrompt,
            lastAssistantMessage: discovered.lastAssistantMessage ?? existing.lastAssistantMessage,
            currentTool: discovered.currentTool ?? existing.currentTool,
            currentToolInputPreview: discovered.currentToolInputPreview ?? existing.currentToolInputPreview,
            model: discovered.model ?? existing.model,
            startupSource: discovered.startupSource ?? existing.startupSource,
            permissionMode: discovered.permissionMode ?? existing.permissionMode,
            agentID: discovered.agentID ?? existing.agentID,
            agentType: discovered.agentType ?? existing.agentType,
            worktreeBranch: discovered.worktreeBranch ?? existing.worktreeBranch,
            activeSubagents: existing.activeSubagents.isEmpty ? discovered.activeSubagents : existing.activeSubagents
        )
        return merged.isEmpty ? nil : merged
    }

    @ObservationIgnored
    private var lastCodexAppRescanDate: Date = .distantPast

    @ObservationIgnored
    private var lastCodexAppReconcileDate: Date = .distantPast

    @ObservationIgnored
    private var lastGrokAppMaintenanceDate: Date = .distantPast

    @ObservationIgnored
    private var lastAntigravityMaintenanceDate: Date = .distantPast

    private static let grokDesktopRescanInterval: TimeInterval = 2.0
    private static let antigravityRescanInterval: TimeInterval = 3.0

    // MARK: - Rollout tracking

    /// Periodic Codex.app maintenance: reconcile archived/stalled sessions and
    /// re-scan rollouts. Throttled internally; safe to call from the 2s monitor loop.
    func maintainCodexAppSessionsIfNeeded() {
        reconcileStalledCodexAppSessionsIfNeeded()
        rediscoverCodexAppSessionsIfNeeded()
    }

    func refreshCodexRolloutTracking() {
        reconcileStalledCodexAppSessionsIfNeeded()

        let targets = state.sessions.compactMap { session -> CodexRolloutWatchTarget? in
            guard session.tool == .codex,
                  !session.isSessionEnded,
                  let transcriptPath = session.codexMetadata?.transcriptPath,
                  !transcriptPath.isEmpty else {
                return nil
            }

            return CodexRolloutWatchTarget(
                sessionID: session.id,
                transcriptPath: transcriptPath
            )
        }

        codexRolloutWatcher.sync(targets: targets)
    }

    private func reconcileStalledCodexAppSessionsIfNeeded() {
        let now = Date.now
        guard now.timeIntervalSince(lastCodexAppReconcileDate) >= 15 else { return }
        lastCodexAppReconcileDate = now

        let archivedSessionIDs = CodexArchivedSessionIndex.archivedSessionIDs()
        for event in CodexAppSessionReconciler.reconciliationEvents(
            for: state.sessions,
            archivedSessionIDs: archivedSessionIDs,
            now: now
        ) {
            onAgentEvent?(event)
        }
    }

    // MARK: - Codex.app periodic re-discovery

    /// Re-scan `~/.codex/sessions/` for rollout files not yet tracked.
    /// Called periodically when Codex.app is running as a fallback when
    /// the app-server connection is unavailable.  Throttled to at most
    /// once per 3 seconds (rollout discovery caches unchanged files by mtime/size).
    func rediscoverCodexAppSessionsIfNeeded() {
        let now = Date.now
        guard now.timeIntervalSince(lastCodexAppRescanDate) >= 3 else { return }
        lastCodexAppRescanDate = now

        let discovery = codexRolloutDiscovery
        Task.detached(priority: .utility) { [weak self] in
            let discovered = discovery.discoverRecentSessions()
            guard !discovered.isEmpty else { return }
            await MainActor.run { [weak self] in
                self?.applyCodexAppRediscovery(discovered)
            }
        }
    }

    func recordExpiredIdleSessions(_ sessions: [AgentSession]) {
        for session in sessions {
            if let existing = expiredIdleUpdatedAtByID[session.id], existing >= session.updatedAt {
                continue
            }
            expiredIdleUpdatedAtByID[session.id] = session.updatedAt
        }
    }

    func clearExpiredIdleSessions() {
        expiredIdleUpdatedAtByID.removeAll()
    }

    func isIdleThreadSuppressed(id: String, updatedAt: Date) -> Bool {
        guard let cutoff = idleSessionCleanupCutoffProvider?() else {
            expiredIdleUpdatedAtByID.removeValue(forKey: id)
            return false
        }
        if updatedAt < cutoff {
            return true
        }
        if let expiredAt = expiredIdleUpdatedAtByID[id], updatedAt <= expiredAt {
            return true
        }
        expiredIdleUpdatedAtByID.removeValue(forKey: id)
        return false
    }

    func shouldSuppressIdleDiscoveredSession(_ session: AgentSession) -> Bool {
        guard let cutoff = idleSessionCleanupCutoffProvider?() else {
            expiredIdleUpdatedAtByID.removeValue(forKey: session.id)
            return false
        }
        if SessionState.isIdleExpiredCandidate(session, olderThan: cutoff) {
            return true
        }
        if !session.phase.requiresAttention,
           session.phase == .completed,
           let expiredAt = expiredIdleUpdatedAtByID[session.id],
           session.updatedAt <= expiredAt {
            return true
        }
        expiredIdleUpdatedAtByID.removeValue(forKey: session.id)
        return false
    }

    func applyCodexAppRediscovery(_ records: [CodexTrackedSessionRecord]) {
        let existingCodexSessions = state.sessions.filter { $0.tool == .codex }
        let existingByID = Dictionary(uniqueKeysWithValues: existingCodexSessions.map { ($0.id, $0) })
        let existingIDs = Set(existingByID.keys)
        let recordsToMerge = codexAppRediscoveryRecords(
            from: records,
            existingSessions: state.sessions
        )
        guard !recordsToMerge.isEmpty else { return }

        let discoveredSessions = recordsToMerge.compactMap { record -> AgentSession? in
            var session = record.session
            if session.isCodexAppSession {
                session.isProcessAlive = true
            }
            return shouldSuppressIdleDiscoveredSession(session) ? nil : session
        }
        guard !discoveredSessions.isEmpty else { return }

        // Emit `.sessionCompleted` before merging when a live tracked Codex session
        // finishes on disk so `mergeDiscoveredSessions` doesn't flip `phase` silently
        // and cause `wasAlreadyCompleted` to drop the rollout completion banner.
        for discovered in discoveredSessions where discovered.phase == .completed {
            guard let existing = existingByID[discovered.id], existing.phase != .completed else {
                continue
            }
            if existing.phase.requiresAttention,
               existing.permissionRequest?.requiresTerminalApproval == true {
                onAgentEvent?(
                    .actionableStateResolved(
                        ActionableStateResolved(
                            sessionID: discovered.id,
                            summary: discovered.summary,
                            timestamp: discovered.updatedAt
                        )
                    )
                )
            }
            onAgentEvent?(
                .sessionCompleted(
                    SessionCompleted(
                        sessionID: discovered.id,
                        summary: discovered.summary,
                        timestamp: discovered.updatedAt
                    )
                )
            )
        }

        let merged = mergeDiscoveredSessions(discoveredSessions)
        guard !sessionsHaveSameContent(merged, state.sessions) else {
            return
        }
        state = SessionState(sessions: merged)
        refreshCodexRolloutTracking()
        scheduleCodexSessionPersistence()
        let newCount = discoveredSessions.count { !existingIDs.contains($0.id) }
        let upgradedCount = discoveredSessions.count - newCount
        if newCount > 0 {
            onStatusMessage?("Discovered \(newCount) new Codex session(s) via rollout re-scan.")
        } else if upgradedCount > 0 {
            onStatusMessage?("Identified \(upgradedCount) Codex.app session(s) via rollout re-scan.")
        }
    }

    func codexAppRediscoveryRecords(
        from records: [CodexTrackedSessionRecord],
        existingSessions: [AgentSession]
    ) -> [CodexTrackedSessionRecord] {
        let existingCodexIDs = Set(existingSessions.lazy.filter { $0.tool == .codex }.map(\.id))
        let existingPaths = Set(existingSessions.compactMap(\.codexMetadata?.transcriptPath))

        return records.filter { record in
            guard record.jumpTarget?.terminalApp == "Codex.app" else { return false }
            if existingCodexIDs.contains(record.sessionID) {
                return true
            }
            return (record.codexMetadata?.transcriptPath).map { !existingPaths.contains($0) } ?? true
        }
    }

    // MARK: - Grok.app desktop tracking

    private enum GrokDiscoveryAction {
        case skip
        case merge
        case notify(isAlreadyTracked: Bool)
    }

    /// Periodic Grok.app maintenance: discover newly opened desktop chats,
    /// retire archived ones, and keep `grokDesktopWatcher` in sync.
    func maintainGrokAppSessionsIfNeeded() {
        let now = Date.now
        guard now.timeIntervalSince(lastGrokAppMaintenanceDate) >= Self.grokDesktopRescanInterval else {
            return
        }
        lastGrokAppMaintenanceDate = now

        let discovery = grokDesktopDiscovery
        Task.detached(priority: .utility) { [weak self] in
            let result = discovery.discoverRecentSessions()
            await MainActor.run { [weak self] in
                self?.applyGrokDesktopDiscovery(result, emitLiveNotifications: true)
            }
        }
    }

    /// Keeps a latency-critical watcher alive while Antigravity is open, and
    /// stops it after the app quits so the activity token is released.
    func syncAntigravityStatusMonitor(isAppRunning: Bool) {
        if isAppRunning {
            guard antigravityStatusMonitor == nil else { return }
            let monitor = AntigravityStatusMonitor(discovery: antigravityConversationDiscovery)
            monitor.onSessions = { [weak self] sessions in
                Task { @MainActor [weak self] in
                    self?.applyAntigravityDiscovery(sessions)
                }
            }
            monitor.start()
            antigravityStatusMonitor = monitor
        } else if antigravityStatusMonitor != nil {
            antigravityStatusMonitor?.stop()
            antigravityStatusMonitor = nil
        }
    }

    /// Periodic Antigravity maintenance: surface recent desktop chats from the
    /// local summary database while the app is open. Hooks still own live
    /// notifications; this scan only merges rows. Live phase updates also come
    /// from `AntigravityStatusMonitor`, which is not tied to the coalesced
    /// process-monitor sleep.
    func maintainAntigravitySessionsIfNeeded() {
        let now = Date.now
        guard now.timeIntervalSince(lastAntigravityMaintenanceDate) >= Self.antigravityRescanInterval else {
            return
        }
        lastAntigravityMaintenanceDate = now

        let discovery = antigravityConversationDiscovery
        Task.detached(priority: .utility) { [weak self] in
            let sessions = discovery.discoverRecentSessions()
            await MainActor.run { [weak self] in
                self?.applyAntigravityDiscovery(sessions)
            }
        }
    }

    func applyAntigravityDiscovery(
        _ discoveredSessions: [AgentSession],
        isAntigravityAppRunning: Bool? = nil
    ) {
        let isRunning = isAntigravityAppRunning ?? ProcessMonitoringCoordinator.isAntigravityAppRunning()
        guard isRunning, !discoveredSessions.isEmpty else {
            return
        }

        let activeDiscovered = discoveredSessions.filter { !shouldSuppressIdleDiscoveredSession($0) }
        guard !activeDiscovered.isEmpty else {
            return
        }

        let existingByID = Dictionary(uniqueKeysWithValues: state.sessions.map { ($0.id, $0) })
        // Emit `.sessionCompleted` before merging when a live tracked Antigravity session
        // settles via transcript discovery so notifications still fire if `Stop` did not arrive first.
        for discovered in activeDiscovered where discovered.phase == .completed {
            guard discovered.antigravityMetadata?.parentConversationID == nil else {
                continue
            }
            guard let existing = existingByID[discovered.id],
                  existing.phase != .completed else {
                continue
            }
            if let mergedMeta = mergeAntigravityMetadata(
                existing.antigravityMetadata,
                discovered.antigravityMetadata,
                resultingPhase: .completed,
                allowDiscoveredReply: true
            ), mergedMeta != existing.antigravityMetadata {
                onAgentEvent?(
                    .antigravitySessionMetadataUpdated(
                        AntigravitySessionMetadataUpdated(
                            sessionID: discovered.id,
                            antigravityMetadata: mergedMeta,
                            timestamp: discovered.updatedAt
                        )
                    )
                )
            }
            if existing.phase.requiresAttention,
               existing.permissionRequest?.requiresTerminalApproval == true {
                onAgentEvent?(
                    .actionableStateResolved(
                        ActionableStateResolved(
                            sessionID: discovered.id,
                            summary: discovered.summary,
                            timestamp: discovered.updatedAt
                        )
                    )
                )
            }
            onAgentEvent?(
                .sessionCompleted(
                    SessionCompleted(
                        sessionID: discovered.id,
                        summary: discovered.summary,
                        timestamp: discovered.updatedAt
                    )
                )
            )
        }

        let merged = mergeDiscoveredSessions(activeDiscovered)
        guard !sessionsHaveSameContent(merged, state.sessions) else {
            return
        }
        let existingIDs = Set(state.sessions.map(\.id))
        state = SessionState(sessions: merged)
        let discoveredNewCount = activeDiscovered.filter { !existingIDs.contains($0.id) }.count
        if discoveredNewCount > 0 {
            onStatusMessage?("Discovered \(discoveredNewCount) recent Antigravity session(s).")
        }
    }

    private func sessionsHaveSameContent(_ lhs: [AgentSession], _ rhs: [AgentSession]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        let right = Dictionary(uniqueKeysWithValues: rhs.map { ($0.id, $0) })
        return lhs.allSatisfy { right[$0.id] == $0 }
    }

    /// Records live `GrokDesktopWatcher` transitions in the persistent discovery ledger so
    /// rediscovery never re-notifies a finished turn.
    func noteGrokDesktopTrackedEvent(_ event: AgentEvent) {
        guard !isEmittingGrokDiscoveryNotifications else {
            return
        }

        switch event {
        case .sessionStarted(let started):
            if let existing = knownGrokDesktopStates[started.sessionID],
               started.timestamp <= existing.updatedAt,
               existing.phase != .running {
                return
            }
            var known = knownGrokDesktopStates[started.sessionID] ?? KnownGrokDesktopState(
                snapshot: nil,
                phase: started.initialPhase,
                updatedAt: started.timestamp,
                handledCompletedTurns: 0,
                handledPermissionCount: 0
            )
            known.phase = started.initialPhase
            known.updatedAt = max(known.updatedAt, started.timestamp)
            if var snapshot = known.snapshot {
                snapshot.phase = started.initialPhase
                if started.initialPhase == .running {
                    snapshot.pendingPermissionCount = 0
                    snapshot.pendingPermissionTool = nil
                    snapshot.turnCount = max(snapshot.turnCount, known.handledCompletedTurns + 1)
                }
                snapshot.lastActivityAt = max(snapshot.lastActivityAt ?? .distantPast, started.timestamp)
                known.snapshot = snapshot
            }
            knownGrokDesktopStates[started.sessionID] = known

        case .activityUpdated(let updated):
            var known = knownGrokDesktopStates[updated.sessionID] ?? KnownGrokDesktopState(
                snapshot: nil,
                phase: updated.phase,
                updatedAt: updated.timestamp,
                handledCompletedTurns: 0,
                handledPermissionCount: 0
            )
            known.phase = updated.phase
            known.updatedAt = max(known.updatedAt, updated.timestamp)
            if var snapshot = known.snapshot {
                snapshot.phase = updated.phase
                if updated.phase == .running {
                    snapshot.turnCount = max(snapshot.turnCount, known.handledCompletedTurns + 1)
                }
                snapshot.lastActivityAt = max(snapshot.lastActivityAt ?? .distantPast, updated.timestamp)
                known.snapshot = snapshot
            }
            knownGrokDesktopStates[updated.sessionID] = known

        case .permissionRequested(let requested):
            var known = knownGrokDesktopStates[requested.sessionID] ?? KnownGrokDesktopState(
                snapshot: nil,
                phase: .waitingForApproval,
                updatedAt: requested.timestamp,
                handledCompletedTurns: 0,
                handledPermissionCount: 0
            )
            known.phase = .waitingForApproval
            known.updatedAt = max(known.updatedAt, requested.timestamp)
            known.handledPermissionCount = max(
                known.handledPermissionCount + 1,
                known.snapshot?.pendingPermissionCount ?? 0
            )
            if var snapshot = known.snapshot {
                snapshot.phase = .waitingForApproval
                snapshot.pendingPermissionCount = max(snapshot.pendingPermissionCount, known.handledPermissionCount)
                snapshot.lastActivityAt = max(snapshot.lastActivityAt ?? .distantPast, requested.timestamp)
                known.snapshot = snapshot
            }
            knownGrokDesktopStates[requested.sessionID] = known

        case .sessionCompleted(let completed):
            var known = knownGrokDesktopStates[completed.sessionID] ?? KnownGrokDesktopState(
                snapshot: nil,
                phase: .completed,
                updatedAt: completed.timestamp,
                handledCompletedTurns: 0,
                handledPermissionCount: 0
            )
            let isDuplicateCompletion = known.phase == .completed
                && completed.timestamp <= known.updatedAt.addingTimeInterval(1.0)
            if isDuplicateCompletion {
                known.handledCompletedTurns = max(
                    known.handledCompletedTurns,
                    known.snapshot?.completedTurnCount ?? 1,
                    1
                )
            } else {
                known.handledCompletedTurns = max(
                    known.handledCompletedTurns + 1,
                    known.snapshot?.completedTurnCount ?? 0
                )
            }
            known.phase = .completed
            known.updatedAt = max(known.updatedAt, completed.timestamp)
            if var snapshot = known.snapshot {
                snapshot.phase = .completed
                snapshot.currentTool = nil
                snapshot.pendingPermissionCount = 0
                snapshot.pendingPermissionTool = nil
                snapshot.completedTurnCount = max(snapshot.completedTurnCount, known.handledCompletedTurns)
                snapshot.turnCount = max(snapshot.turnCount, snapshot.completedTurnCount)
                snapshot.lastActivityAt = max(snapshot.lastActivityAt ?? .distantPast, completed.timestamp)
                known.snapshot = snapshot
            }
            knownGrokDesktopStates[completed.sessionID] = known

        case .actionableStateResolved(let resolved):
            var known = knownGrokDesktopStates[resolved.sessionID] ?? KnownGrokDesktopState(
                snapshot: nil,
                phase: .running,
                updatedAt: resolved.timestamp,
                handledCompletedTurns: 0,
                handledPermissionCount: 0
            )
            known.phase = .running
            known.updatedAt = max(known.updatedAt, resolved.timestamp)
            if var snapshot = known.snapshot {
                snapshot.phase = .running
                snapshot.pendingPermissionCount = 0
                snapshot.pendingPermissionTool = nil
                snapshot.lastActivityAt = max(snapshot.lastActivityAt ?? .distantPast, resolved.timestamp)
                known.snapshot = snapshot
            }
            knownGrokDesktopStates[resolved.sessionID] = known

        default:
            break
        }
    }

    func refreshGrokDesktopTracking() {
        let targets = state.sessions.compactMap { session -> GrokDesktopWatchTarget? in
            guard session.isGrokAppSession,
                  !session.isSessionEnded,
                  let target = grokWatchTargetsByID[session.id] else {
                return nil
            }
            return target
        }
        grokDesktopWatcher.sync(targets: targets)
    }

    func applyGrokDesktopDiscovery(
        _ result: GrokDesktopDiscoveryResult,
        emitLiveNotifications: Bool,
        isGrokAppRunningOverride: Bool? = nil,
        now: Date = .now,
        coordinatorStartDateOverride: Date? = nil
    ) {
        if !result.archivedSessionIDs.isEmpty {
            for event in GrokDesktopSessionReconciler.reconciliationEvents(
                for: state.sessions,
                archivedSessionIDs: result.archivedSessionIDs
            ) {
                onGrokDesktopEvent?(event)
            }
        }

        for target in result.watchTargets {
            grokWatchTargetsByID[target.sessionID] = target
        }

        guard !result.sessions.isEmpty else {
            return
        }

        let isGrokAppRunning = isGrokAppRunningOverride ?? ProcessMonitoringCoordinator.isGrokDesktopAppRunning()
        let existingByID = Dictionary(uniqueKeysWithValues: state.sessions.map { ($0.id, $0) })
        let startDate = coordinatorStartDateOverride ?? coordinatorStartDate

        var sessionsToMerge: [AgentSession] = []
        var sessionsToNotify: [(session: AgentSession, isAlreadyTracked: Bool)] = []

        for var discovered in result.sessions {
            let snapshot = result.snapshotsBySessionID[discovered.id]
            let previous = knownGrokDesktopStates[discovered.id]
            let trackedSession = existingByID[discovered.id]

            let (action, updatedState) = evaluateGrokDiscoveryAction(
                for: &discovered,
                snapshot: snapshot,
                previous: previous,
                trackedSession: trackedSession,
                isGrokAppRunning: isGrokAppRunning,
                emitLiveNotifications: emitLiveNotifications,
                now: now,
                startDate: startDate
            )
            knownGrokDesktopStates[discovered.id] = updatedState

            switch action {
            case .skip:
                continue
            case let .notify(isAlreadyTracked):
                sessionsToNotify.append((discovered, isAlreadyTracked))
            case .merge:
                if !shouldSuppressIdleDiscoveredSession(discovered) {
                    sessionsToMerge.append(discovered)
                }
            }
        }

        if !sessionsToMerge.isEmpty {
            let merged = mergeDiscoveredSessions(sessionsToMerge)
            if merged != state.sessions {
                state = SessionState(sessions: merged)
            }
        }

        if !sessionsToNotify.isEmpty {
            isEmittingGrokDiscoveryNotifications = true
            defer { isEmittingGrokDiscoveryNotifications = false }
            for entry in sessionsToNotify {
                emitGrokDiscoveryNotifications(for: entry.session, isAlreadyTracked: entry.isAlreadyTracked)
            }
        }

        refreshGrokDesktopTracking()

        let discoveredNewCount = sessionsToMerge.count { existingByID[$0.id] == nil }
            + sessionsToNotify.count { !$0.isAlreadyTracked }
        if discoveredNewCount > 0 {
            onStatusMessage?("Discovered \(discoveredNewCount) recent Grok.app session(s).")
        }
    }

    private func evaluateGrokDiscoveryAction(
        for discovered: inout AgentSession,
        snapshot: GrokDesktopEventSnapshot?,
        previous: KnownGrokDesktopState?,
        trackedSession: AgentSession?,
        isGrokAppRunning: Bool,
        emitLiveNotifications: Bool,
        now _: Date,
        startDate: Date
    ) -> (GrokDiscoveryAction, KnownGrokDesktopState) {
        let isCurrentlyTracked = trackedSession != nil
        let effectivePhase = snapshot?.effectivePhase ?? discovered.phase
        // Grok.app chats stay listed for as long as the app is open, including
        // idle threads older than 10 minutes. Age is not a removal signal;
        // archive handling and app quit are. Notifications still require new activity.
        let shouldSurface = isGrokAppRunning
        discovered.isProcessAlive = shouldSurface

        let completedTurnCount = snapshot?.completedTurnCount ?? (effectivePhase == .completed ? 1 : 0)
        let pendingPermissionCount = snapshot?.pendingPermissionCount
            ?? (effectivePhase == .waitingForApproval ? 1 : 0)
        let hasNewActivity = grokSessionHasNewActivity(
            effectivePhase: effectivePhase,
            discoveredUpdatedAt: discovered.updatedAt,
            snapshot: snapshot,
            completedTurnCount: completedTurnCount,
            pendingPermissionCount: pendingPermissionCount,
            previous: previous
        )

        let updatedHandledCompletedTurns: Int
        if effectivePhase == .completed {
            updatedHandledCompletedTurns = max(
                previous?.handledCompletedTurns ?? 0,
                max(1, completedTurnCount)
            )
        } else {
            updatedHandledCompletedTurns = max(
                previous?.handledCompletedTurns ?? 0,
                snapshot?.completedTurnCount ?? 0
            )
        }

        let updatedHandledPermissionCount: Int
        if effectivePhase == .waitingForApproval {
            updatedHandledPermissionCount = max(
                previous?.handledPermissionCount ?? 0,
                max(1, pendingPermissionCount)
            )
        } else {
            updatedHandledPermissionCount = max(
                previous?.handledPermissionCount ?? 0,
                pendingPermissionCount
            )
        }

        let nextState = KnownGrokDesktopState(
            snapshot: snapshot ?? previous?.snapshot,
            phase: effectivePhase,
            updatedAt: max(previous?.updatedAt ?? .distantPast, discovered.updatedAt),
            handledCompletedTurns: updatedHandledCompletedTurns,
            handledPermissionCount: updatedHandledPermissionCount
        )

        // Do not resurrect an unchanged dismissed session, and never re-emit
        // notifications for an already-handled turn. A first look at an open
        // Grok.app chat still merges so the island can list it.
        guard isCurrentlyTracked || (shouldSurface && hasNewActivity) else {
            return (.skip, nextState)
        }

        if let trackedSession {
            if emitLiveNotifications && shouldSurface {
                if trackedSession.phase != .completed
                    && effectivePhase == .completed
                    && completedTurnCount > (previous?.handledCompletedTurns ?? 0) {
                    return (.notify(isAlreadyTracked: true), nextState)
                }
                if trackedSession.phase != .waitingForApproval
                    && effectivePhase == .waitingForApproval
                    && pendingPermissionCount > (previous?.handledPermissionCount ?? 0)
                    && discovered.permissionRequest != nil {
                    return (.notify(isAlreadyTracked: true), nextState)
                }
            }
            return (.merge, nextState)
        }

        let canNotifyNow = emitLiveNotifications && shouldSurface && hasNewActivity
        let shouldNotifyCompleted: Bool
        if canNotifyNow && effectivePhase == .completed {
            if let previous {
                shouldNotifyCompleted = completedTurnCount > previous.handledCompletedTurns
                    || (previous.phase != .completed && discovered.updatedAt >= startDate.addingTimeInterval(-5))
            } else {
                shouldNotifyCompleted = discovered.updatedAt >= startDate.addingTimeInterval(-5)
            }
        } else {
            shouldNotifyCompleted = false
        }

        let shouldNotifyApproval: Bool
        if canNotifyNow && effectivePhase == .waitingForApproval {
            if let previous {
                shouldNotifyApproval = pendingPermissionCount > previous.handledPermissionCount
                    || previous.phase != .waitingForApproval
            } else {
                shouldNotifyApproval = discovered.updatedAt >= startDate.addingTimeInterval(-5)
            }
        } else {
            shouldNotifyApproval = false
        }

        if shouldNotifyCompleted || shouldNotifyApproval {
            return (.notify(isAlreadyTracked: false), nextState)
        }
        return (.merge, nextState)
    }

    private func grokSessionHasNewActivity(
        effectivePhase: SessionPhase,
        discoveredUpdatedAt: Date,
        snapshot: GrokDesktopEventSnapshot?,
        completedTurnCount: Int,
        pendingPermissionCount: Int,
        previous: KnownGrokDesktopState?
    ) -> Bool {
        guard let previous else {
            return true
        }
        if effectivePhase != previous.phase
            || pendingPermissionCount > previous.handledPermissionCount
            || completedTurnCount > previous.handledCompletedTurns {
            return true
        }
        if let prevSnapshot = previous.snapshot, let snapshot {
            if snapshot.turnCount > prevSnapshot.turnCount {
                return true
            }
            if effectivePhase == .running && snapshot.currentTool != prevSnapshot.currentTool {
                return true
            }
            return false
        }
        // Previous state came only from the watcher stream before any discovery snapshot;
        // ignore static Turn 1 timestamps once that completion is already handled.
        return effectivePhase != .completed && discoveredUpdatedAt > previous.updatedAt.addingTimeInterval(0.5)
    }

    private func emitGrokDiscoveryNotifications(for session: AgentSession, isAlreadyTracked: Bool) {
        if isAlreadyTracked {
            if let grokMetadata = session.grokMetadata, !grokMetadata.isEmpty {
                onGrokDesktopEvent?(
                    .grokSessionMetadataUpdated(
                        GrokSessionMetadataUpdated(
                            sessionID: session.id,
                            grokMetadata: grokMetadata,
                            timestamp: session.updatedAt
                        )
                    )
                )
            }
        } else {
            let startEvent = AgentEvent.sessionStarted(
                SessionStarted(
                    sessionID: session.id,
                    title: session.title,
                    tool: session.tool,
                    origin: session.origin ?? .live,
                    initialPhase: .running,
                    summary: "Grok is working in \(session.jumpTarget?.workspaceName ?? "Workspace").",
                    timestamp: session.firstSeenAt,
                    jumpTarget: session.jumpTarget,
                    grokMetadata: session.grokMetadata
                )
            )
            onGrokDesktopEvent?(startEvent)
        }

        if session.phase == .waitingForApproval, let request = session.permissionRequest {
            onGrokDesktopEvent?(
                .permissionRequested(
                    PermissionRequested(
                        sessionID: session.id,
                        request: request,
                        timestamp: session.updatedAt
                    )
                )
            )
        } else if session.phase == .completed {
            onGrokDesktopEvent?(
                .sessionCompleted(
                    SessionCompleted(
                        sessionID: session.id,
                        summary: session.summary,
                        timestamp: session.updatedAt
                    )
                )
            )
        }
    }

    // MARK: - Persistence scheduling

    private static func persistenceTask(
        operation: @escaping @Sendable () throws -> Void
    ) -> Task<Void, Never> {
        Task.detached(priority: .utility) {
            do {
                try await Task.sleep(for: .milliseconds(250))
                try Task.checkCancellation()
                try operation()
            } catch is CancellationError {
                return
            } catch {
                return
            }
        }
    }

    func scheduleCodexSessionPersistence() {
        codexSessionPersistenceTask?.cancel()

        let records = state.sessions
            .filter { $0.isTrackedLiveCodexSession && $0.updatedAt >= Date.now.addingTimeInterval(-86_400) }
            .map(CodexTrackedSessionRecord.init(session:))
        let store = codexSessionStore

        codexSessionPersistenceTask = Self.persistenceTask {
            try store.save(records)
        }
    }

    func scheduleClaudeSessionPersistence() {
        claudeSessionPersistenceTask?.cancel()

        let prefix = syntheticClaudeSessionPrefix
        let records = state.sessions
            .filter {
                $0.tool == .claudeCode
                    && $0.isTrackedLiveSession
                    && (prefix.isEmpty || !$0.id.hasPrefix(prefix))
                    && $0.updatedAt >= Date.now.addingTimeInterval(-86_400)
                    && ($0.jumpTarget != nil || $0.claudeMetadata?.transcriptPath != nil)
            }
            .map(ClaudeTrackedSessionRecord.init(session:))
        let registry = claudeSessionRegistry

        claudeSessionPersistenceTask = Self.persistenceTask {
            try registry.save(records)
        }
    }

    func scheduleOpenCodeSessionPersistence() {
        openCodeSessionPersistenceTask?.cancel()

        let records = state.sessions
            .filter {
                $0.tool == .openCode
                    && $0.isTrackedLiveSession
                    && $0.updatedAt >= Date.now.addingTimeInterval(-86_400)
            }
            .map(OpenCodeTrackedSessionRecord.init(session:))
        let registry = openCodeSessionRegistry

        openCodeSessionPersistenceTask = Self.persistenceTask {
            try registry.save(records)
        }
    }

    func scheduleCursorSessionPersistence() {
        cursorSessionPersistenceTask?.cancel()

        let records = state.sessions
            .filter {
                $0.tool == .cursor
                    && $0.isTrackedLiveSession
                    && $0.updatedAt >= Date.now.addingTimeInterval(-86_400)
                    && ($0.jumpTarget != nil || $0.cursorMetadata?.conversationId != nil)
            }
            .map(CursorTrackedSessionRecord.init(session:))
        let registry = cursorSessionRegistry

        cursorSessionPersistenceTask = Self.persistenceTask {
            try registry.save(records)
        }
    }

    func schedulePiSessionPersistence() {
        piSessionPersistenceTask?.cancel()
        let records = state.sessions
            .filter {
                ($0.tool == .pi || $0.tool == .ohMyPi)
                    && $0.isTrackedLiveSession
                    && !$0.isSessionEnded
                    && $0.updatedAt >= Date.now.addingTimeInterval(-86_400)
            }
            .map(PiTrackedSessionRecord.init(session:))
        let registry = piSessionRegistry
        piSessionPersistenceTask = Self.persistenceTask {
            try registry.save(records)
        }
    }
}

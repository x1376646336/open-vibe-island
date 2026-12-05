import Foundation
import Testing
@testable import OpenIslandApp
import OpenIslandCore

@MainActor
@Suite(.serialized)
struct IdleCleanupStabilityTests {
    @Test
    func expiredIdleDesktopSessionsDoNotResurrectOrFlickerAcrossRediscovery() {
        let now = Date(timeIntervalSince1970: 100_000)
        let twoHourCutoff = now.addingTimeInterval(-2 * 3_600)
        let staleTime = now.addingTimeInterval(-23 * 3_600)
        let freshTime = now.addingTimeInterval(-15 * 60)

        var state = SessionState(
            sessions: [
                makeDesktopSession(id: "codex-old", tool: .codex, terminalApp: "Codex.app", phase: .completed, updatedAt: staleTime),
                makeDesktopSession(id: "ag-old", tool: .antigravity, terminalApp: "Antigravity", phase: .completed, updatedAt: staleTime),
                makeDesktopSession(id: "ag-fresh", tool: .antigravity, terminalApp: "Antigravity", phase: .completed, updatedAt: freshTime),
            ]
        )

        var statusMessages: [String] = []
        let discovery = SessionDiscoveryCoordinator()
        discovery.stateAccessor = { state }
        discovery.stateUpdater = { state = $0 }
        discovery.idleSessionCleanupCutoffProvider = { twoHourCutoff }
        discovery.onStatusMessage = { statusMessages.append($0) }

        let monitoring = ProcessMonitoringCoordinator()
        monitoring.stateAccessor = { state }
        monitoring.stateUpdater = { state = $0 }
        monitoring.idleSessionCleanupIntervalProvider = { 2 * 3_600 }
        monitoring.onIdleSessionsExpired = { expired in
            discovery.recordExpiredIdleSessions(expired)
        }

        // 1. Monitoring expires idle 23h sessions leaving only the 15m session.
        monitoring.expireConfiguredIdleSessions(now: now)
        #expect(state.sessions.map(\.id) == ["ag-fresh"])

        // 2. Periodic Codex & Antigravity re-scans still see 23h sessions on disk (< 24h),
        //    but MUST NOT re-insert them or emit discovery chatter.
        let codexOldRecord = makeCodexRecord(
            id: "codex-old",
            title: "lts",
            summary: "Old reply",
            phase: .completed,
            updatedAt: staleTime,
            transcriptPath: "/tmp/rollout-old.jsonl",
            workspaceDirectory: "/tmp/lts",
            lastAssistantMessage: "Old reply"
        )
        discovery.applyCodexAppRediscovery([codexOldRecord])
        #expect(state.sessions.map(\.id) == ["ag-fresh"])

        let agOldSession = makeDesktopSession(id: "ag-old", tool: .antigravity, terminalApp: "Antigravity", phase: .completed, updatedAt: staleTime)
        let agFreshSession = makeDesktopSession(id: "ag-fresh", tool: .antigravity, terminalApp: "Antigravity", phase: .completed, updatedAt: freshTime)
        discovery.applyAntigravityDiscovery([agOldSession, agFreshSession], isAntigravityAppRunning: true)
        #expect(state.sessions.map(\.id) == ["ag-fresh"])
        #expect(statusMessages.isEmpty)

        // 3. Repeated Codex rediscovery with identical fresh session must not churn state/status.
        let codexFreshRecord = makeCodexRecord(
            id: "codex-fresh",
            title: "active",
            summary: "Recent reply",
            phase: .completed,
            updatedAt: freshTime,
            transcriptPath: "/tmp/rollout-fresh.jsonl",
            workspaceDirectory: "/tmp/active",
            lastAssistantMessage: "Recent reply"
        )
        discovery.applyCodexAppRediscovery([codexFreshRecord])
        #expect(Set(state.sessions.map(\.id)) == ["ag-fresh", "codex-fresh"])
        let countAfterFirst = statusMessages.count
        discovery.applyCodexAppRediscovery([codexFreshRecord])
        #expect(statusMessages.count == countAfterFirst)

        // 4. If an expired session starts running a new turn, it surfaces again immediately.
        let resumedCodex = makeCodexRecord(
            id: "codex-old",
            title: "lts",
            summary: "Running",
            phase: .running,
            updatedAt: now,
            transcriptPath: "/tmp/rollout-old.jsonl",
            workspaceDirectory: "/tmp/lts",
            lastUserPrompt: "Continue",
            currentTool: "Bash"
        )
        discovery.applyCodexAppRediscovery([resumedCodex, codexFreshRecord])
        #expect(state.session(id: "codex-old")?.phase == .running)
    }

    @Test
    func codexAppServerIdleSuppressionHonorsCleanupCutoff() {
        let now = Date(timeIntervalSince1970: 100_000)
        let discovery = SessionDiscoveryCoordinator()
        discovery.idleSessionCleanupCutoffProvider = { now.addingTimeInterval(-2 * 3_600) }

        #expect(discovery.isIdleThreadSuppressed(id: "t-old", updatedAt: now.addingTimeInterval(-5 * 3_600)))
        #expect(!discovery.isIdleThreadSuppressed(id: "t-fresh", updatedAt: now.addingTimeInterval(-10 * 60)))

        discovery.idleSessionCleanupCutoffProvider = { nil }
        #expect(!discovery.isIdleThreadSuppressed(id: "t-old", updatedAt: now.addingTimeInterval(-5 * 3_600)))
    }

    private func makeCodexRecord(
        id: String,
        title: String,
        summary: String,
        phase: SessionPhase,
        updatedAt: Date,
        transcriptPath: String,
        workspaceDirectory: String,
        lastUserPrompt: String? = nil,
        lastAssistantMessage: String? = nil,
        currentTool: String? = nil
    ) -> CodexTrackedSessionRecord {
        CodexTrackedSessionRecord(
            sessionID: id,
            title: title,
            origin: .live,
            attachmentState: .attached,
            summary: summary,
            phase: phase,
            updatedAt: updatedAt,
            jumpTarget: JumpTarget(
                terminalApp: "Codex.app",
                workspaceName: title,
                paneTitle: "Codex",
                workingDirectory: workspaceDirectory,
                codexThreadID: id
            ),
            codexMetadata: CodexSessionMetadata(
                transcriptPath: transcriptPath,
                lastUserPrompt: lastUserPrompt,
                lastAssistantMessage: lastAssistantMessage,
                currentTool: currentTool
            )
        )
    }

    private static func makeDesktopSession(
        id: String,
        tool: AgentTool,
        terminalApp: String,
        phase: SessionPhase,
        updatedAt: Date
    ) -> AgentSession {
        var session = AgentSession(
            id: id,
            title: id,
            tool: tool,
            origin: .live,
            attachmentState: .attached,
            phase: phase,
            summary: "Summary",
            updatedAt: updatedAt,
            jumpTarget: JumpTarget(
                terminalApp: terminalApp,
                workspaceName: id,
                paneTitle: id,
                workingDirectory: "/tmp/\(id)",
                codexThreadID: tool == .codex ? id : nil
            )
        )
        if tool == .codex {
            session.isCodexAppSession = true
        }
        session.isProcessAlive = true
        return session
    }
}

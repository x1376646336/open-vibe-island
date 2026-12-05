import Foundation
import Testing
@testable import OpenIslandCore

struct SessionCleanupAndInterruptionTests {
    @Test
    func interruptedActionableStatePreservesNoticeUntilCleared() {
        let t0 = Date(timeIntervalSince1970: 2_000)
        var state = SessionState(
            sessions: [
                AgentSession(
                    id: "claude-1",
                    title: "Claude · app",
                    tool: .claudeCode,
                    attachmentState: .attached,
                    phase: .waitingForApproval,
                    summary: "Allow Bash",
                    updatedAt: t0,
                    permissionRequest: PermissionRequest(
                        title: "Allow Bash",
                        summary: "Claude wants to run Bash",
                        affectedPath: "ls -la"
                    )
                )
            ]
        )

        state.apply(
            .actionableStateResolved(
                ActionableStateResolved(
                    sessionID: "claude-1",
                    summary: "Hook process disconnected while waiting for approval.",
                    timestamp: t0.addingTimeInterval(5),
                    wasInterrupted: true
                )
            )
        )

        let interrupted = state.session(id: "claude-1")
        #expect(interrupted?.phase == .completed)
        #expect(interrupted?.permissionRequest == nil)
        #expect(interrupted?.interruptedActionNotice == "Hook process disconnected while waiting for approval.")

        state.dismissInterruptedActionNotice(sessionID: "claude-1")
        #expect(state.session(id: "claude-1")?.interruptedActionNotice == nil)

        // New running activity also clears any leftover notice
        state.apply(
            .actionableStateResolved(
                ActionableStateResolved(
                    sessionID: "claude-1",
                    summary: "ignored",
                    timestamp: t0.addingTimeInterval(6),
                    wasInterrupted: true
                )
            )
        )
        state.apply(
            .permissionRequested(
                PermissionRequested(
                    sessionID: "claude-1",
                    request: PermissionRequest(title: "Retry", summary: "Retry?", affectedPath: "pwd"),
                    timestamp: t0.addingTimeInterval(10)
                )
            )
        )
        #expect(state.session(id: "claude-1")?.interruptedActionNotice == nil)
    }

    @Test
    func expireIdleSessionsCleansDesktopAndDetachedWhilePreservingWaitingAndLiveCLI() {
        let now = Date(timeIntervalSince1970: 10_000)
        let cutoff = now.addingTimeInterval(-3600)

        var oldDesktop = AgentSession(
            id: "antigravity-old",
            title: "Antigravity · old",
            tool: .antigravity,
            origin: .live,
            attachmentState: .attached,
            phase: .completed,
            summary: "Done",
            updatedAt: cutoff.addingTimeInterval(-60)
        )
        oldDesktop.isProcessAlive = true

        var oldWaiting = AgentSession(
            id: "codex-waiting",
            title: "Codex · waiting",
            tool: .codex,
            origin: .live,
            attachmentState: .attached,
            phase: .waitingForApproval,
            summary: "Waiting",
            updatedAt: cutoff.addingTimeInterval(-60),
            permissionRequest: PermissionRequest(title: "Run", summary: "Run?", affectedPath: "echo ok")
        )
        oldWaiting.isProcessAlive = false

        var activeCLI = AgentSession(
            id: "claude-live-cli",
            title: "Claude · live",
            tool: .claudeCode,
            origin: .live,
            attachmentState: .attached,
            phase: .completed,
            summary: "Done recently",
            updatedAt: cutoff.addingTimeInterval(-60)
        )
        activeCLI.isHookManaged = true
        activeCLI.isProcessAlive = true

        var state = SessionState(sessions: [oldDesktop, oldWaiting, activeCLI])
        let expired = state.expireIdleSessions(olderThan: cutoff)

        #expect(expired == ["antigravity-old"])
        #expect(state.session(id: "antigravity-old")?.isSessionEnded == true)
        #expect(state.session(id: "codex-waiting")?.isSessionEnded == false)
        #expect(state.session(id: "claude-live-cli")?.isSessionEnded == false)
    }
}

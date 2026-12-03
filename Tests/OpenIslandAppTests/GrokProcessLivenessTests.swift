import Foundation
import Testing
@testable import OpenIslandApp
@testable import OpenIslandCore

@MainActor
struct GrokProcessLivenessTests {
    @Test
    func anyGrokProcessKeepsUnmatchedNonEndedSessionsAlive() {
        let coordinator = ProcessMonitoringCoordinator()
        var session = AgentSession(
            id: "grok-uuid-1",
            title: "Grok · work",
            tool: .grokBuild,
            phase: .running,
            summary: "Working",
            updatedAt: .now,
            jumpTarget: JumpTarget(
                terminalApp: "Terminal",
                workspaceName: "work",
                paneTitle: "Grok",
                workingDirectory: "/tmp/work",
                terminalTTY: "/dev/ttys099"
            )
        )
        session.isHookManaged = true
        session.isSessionEnded = false

        coordinator.stateAccessor = { SessionState(sessions: [session]) }

        // Process has no sessionID and a different TTY → no unique match.
        let processes = [
            ActiveAgentProcessDiscovery.ProcessSnapshot(
                tool: .grokBuild,
                sessionID: nil,
                workingDirectory: "/tmp/other",
                terminalTTY: "/dev/ttys001"
            ),
        ]

        let alive = coordinator.sessionIDsWithAliveProcesses(
            activeProcesses: processes,
            isCodexAppRunning: false
        )
        #expect(alive.contains("grok-uuid-1"))
    }

    @Test
    func uniqueTTYMatchClaimsSingleGrokSession() {
        let coordinator = ProcessMonitoringCoordinator()
        var session = AgentSession(
            id: "grok-uuid-tty",
            title: "Grok · work",
            tool: .grokBuild,
            phase: .running,
            summary: "Working",
            updatedAt: .now,
            jumpTarget: JumpTarget(
                terminalApp: "Terminal",
                workspaceName: "work",
                paneTitle: "Grok",
                workingDirectory: "/tmp/work",
                terminalTTY: "/dev/ttys042"
            )
        )
        session.isHookManaged = true

        coordinator.stateAccessor = { SessionState(sessions: [session]) }

        let processes = [
            ActiveAgentProcessDiscovery.ProcessSnapshot(
                tool: .grokBuild,
                sessionID: nil,
                workingDirectory: "/tmp/work",
                terminalTTY: "/dev/ttys042"
            ),
        ]

        let alive = coordinator.sessionIDsWithAliveProcesses(
            activeProcesses: processes,
            isCodexAppRunning: false
        )
        #expect(alive == ["grok-uuid-tty"])
    }

    @Test
    func endedGrokSessionIsNotKeptAliveByProcessPresence() {
        let coordinator = ProcessMonitoringCoordinator()
        var session = AgentSession(
            id: "grok-uuid-ended",
            title: "Grok · work",
            tool: .grokBuild,
            phase: .completed,
            summary: "Done",
            updatedAt: .now,
            jumpTarget: JumpTarget(
                terminalApp: "Terminal",
                workspaceName: "work",
                paneTitle: "Grok",
                workingDirectory: "/tmp/work",
                terminalTTY: "/dev/ttys042"
            )
        )
        session.isHookManaged = true
        session.isSessionEnded = true

        coordinator.stateAccessor = { SessionState(sessions: [session]) }

        let processes = [
            ActiveAgentProcessDiscovery.ProcessSnapshot(
                tool: .grokBuild,
                sessionID: nil,
                workingDirectory: "/tmp/work",
                terminalTTY: "/dev/ttys042"
            ),
        ]

        let alive = coordinator.sessionIDsWithAliveProcesses(
            activeProcesses: processes,
            isCodexAppRunning: false
        )
        #expect(!alive.contains("grok-uuid-ended"))
    }

    @Test
    func noGrokProcessLeavesSessionOutOfAliveSet() {
        let coordinator = ProcessMonitoringCoordinator()
        var session = AgentSession(
            id: "grok-uuid-orphan",
            title: "Grok · work",
            tool: .grokBuild,
            phase: .running,
            summary: "Working",
            updatedAt: .now
        )
        session.isHookManaged = true

        coordinator.stateAccessor = { SessionState(sessions: [session]) }

        let alive = coordinator.sessionIDsWithAliveProcesses(
            activeProcesses: [],
            isCodexAppRunning: false,
            isGrokAppRunning: false
        )
        #expect(!alive.contains("grok-uuid-orphan"))
    }

    @Test
    func grokAppSessionStaysAliveWhileAppRunningRatherThanCLISubprocesses() {
        let coordinator = ProcessMonitoringCoordinator()
        var liveGrokApp = AgentSession(
            id: "grok-app-live",
            title: "Grok · repo",
            tool: .grokBuild,
            phase: .completed,
            summary: "Done recently",
            updatedAt: Date.now.addingTimeInterval(-60),
            jumpTarget: JumpTarget(
                terminalApp: "Grok.app",
                workspaceName: "repo",
                paneTitle: "Recent chat",
                workingDirectory: "/tmp/repo"
            )
        )
        liveGrokApp.isGrokAppSession = true

        var staleGrokApp = AgentSession(
            id: "grok-app-stale",
            title: "Grok · repo",
            tool: .grokBuild,
            phase: .completed,
            summary: "Old done",
            updatedAt: Date.now.addingTimeInterval(-1_200),
            jumpTarget: JumpTarget(
                terminalApp: "Grok.app",
                workspaceName: "repo",
                paneTitle: "Old chat",
                workingDirectory: "/tmp/repo"
            )
        )
        staleGrokApp.isGrokAppSession = true

        var cliSession = AgentSession(
            id: "grok-cli-1",
            title: "Grok · cli",
            tool: .grokBuild,
            phase: .running,
            summary: "CLI working",
            updatedAt: .now,
            jumpTarget: JumpTarget(
                terminalApp: "Terminal",
                workspaceName: "cli",
                paneTitle: "grok",
                workingDirectory: "/tmp/cli",
                terminalTTY: "/dev/ttys012"
            )
        )
        cliSession.isHookManaged = true

        coordinator.stateAccessor = { SessionState(sessions: [liveGrokApp, staleGrokApp, cliSession]) }

        let aliveWhenAppRunning = coordinator.sessionIDsWithAliveProcesses(
            activeProcesses: [],
            isCodexAppRunning: false,
            isGrokAppRunning: true
        )
        #expect(aliveWhenAppRunning == ["grok-app-live", "grok-app-stale"])

        let aliveWhenAppClosed = coordinator.sessionIDsWithAliveProcesses(
            activeProcesses: [],
            isCodexAppRunning: false,
            isGrokAppRunning: false
        )
        #expect(aliveWhenAppClosed.isEmpty)
    }

    @Test
    func grokAppSessionsKeepUniqueAttachmentKeyPerSessionInSameWorkspace() {
        let coordinator = ProcessMonitoringCoordinator()
        var first = AgentSession(
            id: "grok-app-a",
            title: "Grok · repo",
            tool: .grokBuild,
            phase: .running,
            summary: "Task A",
            updatedAt: .now,
            jumpTarget: JumpTarget(
                terminalApp: "Grok.app",
                workspaceName: "repo",
                paneTitle: "Same title",
                workingDirectory: "/tmp/repo"
            )
        )
        first.isGrokAppSession = true

        var second = first
        second.id = "grok-app-b"

        #expect(coordinator.liveAttachmentKey(for: first) == "grok.app:session:grok-app-a")
        #expect(coordinator.liveAttachmentKey(for: second) == "grok.app:session:grok-app-b")
        #expect(coordinator.liveAttachmentKey(for: first) != coordinator.liveAttachmentKey(for: second))
    }
}

import Foundation
import Testing
@testable import OpenIslandApp
@testable import OpenIslandCore

@MainActor
struct CodexAppSessionListStabilityTests {
    @Test
    func idleCodexAppThreadStaysVisibleWhileAppIsRunning() {
        let session = Self.desktopSession(
            updatedAt: .now.addingTimeInterval(-3 * 3_600),
            isProcessAlive: true
        )
        var state = SessionState(sessions: [session])
        let coordinator = ProcessMonitoringCoordinator()
        coordinator.stateAccessor = { state }

        let alive = coordinator.sessionIDsWithAliveProcesses(
            activeProcesses: [],
            isCodexAppRunning: true
        )
        #expect(alive.contains(session.id))

        _ = state.markProcessLiveness(aliveSessionIDs: alive, isCodexAppRunning: true)
        #expect(state.session(id: session.id)?.isVisibleInIsland == true)
        #expect(state.removeInvisibleSessions() == false)
        #expect(state.session(id: session.id) != nil)
    }

    @Test
    func quitCodexAppDropsIdleThreads() {
        let session = Self.desktopSession(
            updatedAt: .now.addingTimeInterval(-3 * 3_600),
            isProcessAlive: true
        )
        var state = SessionState(sessions: [session])
        let coordinator = ProcessMonitoringCoordinator()
        coordinator.stateAccessor = { state }

        let alive = coordinator.sessionIDsWithAliveProcesses(
            activeProcesses: [],
            isCodexAppRunning: false
        )
        #expect(!alive.contains(session.id))

        _ = state.markProcessLiveness(aliveSessionIDs: alive, isCodexAppRunning: false)
        #expect(state.session(id: session.id)?.isVisibleInIsland == false)
        #expect(state.removeInvisibleSessions())
        #expect(state.session(id: session.id) == nil)
    }

    @Test
    func archivedCodexAppThreadDoesNotStayVisible() {
        var session = Self.desktopSession(updatedAt: .now, isProcessAlive: true)
        session.isSessionEnded = true
        let coordinator = ProcessMonitoringCoordinator()
        coordinator.stateAccessor = { SessionState(sessions: [session]) }

        let alive = coordinator.sessionIDsWithAliveProcesses(
            activeProcesses: [],
            isCodexAppRunning: true
        )

        #expect(!alive.contains(session.id))
    }

    @Test
    func oneMissedRunningProbeDoesNotConfirmQuit() {
        var confirmation = DesktopAppRunningConfirmation()
        let start = Date(timeIntervalSince1970: 1_000)
        #expect(confirmation.observe(isRunning: true, now: start, quitGrace: 4))
        #expect(confirmation.observe(isRunning: false, now: start.addingTimeInterval(2), quitGrace: 4))
        #expect(confirmation.confirmedRunning)
        #expect(!confirmation.observe(isRunning: false, now: start.addingTimeInterval(6), quitGrace: 4))
        #expect(!confirmation.confirmedRunning)
    }

    @Test
    func runningProbeResetsQuitGrace() {
        var confirmation = DesktopAppRunningConfirmation()
        let start = Date(timeIntervalSince1970: 1_000)
        _ = confirmation.observe(isRunning: true, now: start, quitGrace: 4)
        _ = confirmation.observe(isRunning: false, now: start.addingTimeInterval(2), quitGrace: 4)
        #expect(confirmation.observe(isRunning: true, now: start.addingTimeInterval(3), quitGrace: 4))
        #expect(confirmation.missingSince == nil)
    }

    private static func desktopSession(updatedAt: Date, isProcessAlive: Bool) -> AgentSession {
        var session = AgentSession(
            id: "codex-desktop-thread",
            title: "tms-demo",
            tool: .codex,
            origin: .live,
            attachmentState: .attached,
            phase: .completed,
            summary: "Idle desktop thread",
            updatedAt: updatedAt,
            jumpTarget: JumpTarget(
                terminalApp: "Codex.app",
                workspaceName: "tms-demo",
                paneTitle: "Codex",
                workingDirectory: "/tmp/tms-demo",
                codexThreadID: "codex-desktop-thread"
            )
        )
        session.isCodexAppSession = true
        session.isProcessAlive = isProcessAlive
        return session
    }
}

import Foundation
import Testing
@testable import OpenIslandApp
@testable import OpenIslandCore

private final class OpenedArgsBox: @unchecked Sendable {
    var calls: [[String]] = []
}

@MainActor
struct AntigravityProcessLivenessTests {
    @Test
    func discoveryDetectsAgyCLIBinaryAndIgnoresUnrelatedProcesses() {
        let discovery = ActiveAgentProcessDiscovery { executablePath, arguments in
            if executablePath == "/bin/ps" {
                return """
                  501 401 ttys003 /opt/homebrew/bin/agy
                  502 1 ?? /Users/user/.gemini/config/plugins/agy-floating-hud/macos/AgyFloatingHud
                  401 900 ttys003 -/bin/zsh
                  900 1 ?? /Applications/Ghostty.app/Contents/MacOS/ghostty
                """
            }

            guard executablePath == "/usr/sbin/lsof",
                  arguments.dropFirst(2).first == "501" else {
                return nil
            }

            return """
            fcwd
            n/tmp/agy-work
            """
        }

        let snapshots = discovery.discover().filter { $0.tool == .antigravity }
        #expect(snapshots == [
            .init(
                tool: .antigravity,
                sessionID: nil,
                workingDirectory: "/tmp/agy-work",
                terminalTTY: "/dev/ttys003",
                terminalApp: "Ghostty"
            ),
        ])
    }

    @Test
    func desktopSessionStaysAliveWhileAppRunning() {
        let coordinator = ProcessMonitoringCoordinator()
        var state = SessionState()
        let freshDate = Date.now.addingTimeInterval(-30)
        let staleDate = Date.now.addingTimeInterval(-900)

        state.apply(
            .sessionStarted(
                SessionStarted(
                    sessionID: "ag-fresh",
                    title: "Antigravity · repo",
                    tool: .antigravity,
                    origin: .live,
                    initialPhase: .completed,
                    summary: "Done",
                    timestamp: freshDate,
                    jumpTarget: JumpTarget(
                        terminalApp: "Antigravity",
                        workspaceName: "repo",
                        paneTitle: "Antigravity ag-fresh",
                        workingDirectory: "/tmp/repo"
                    )
                )
            )
        )
        state.apply(
            .sessionStarted(
                SessionStarted(
                    sessionID: "ag-stale",
                    title: "Antigravity · old",
                    tool: .antigravity,
                    origin: .live,
                    initialPhase: .completed,
                    summary: "Old",
                    timestamp: staleDate,
                    jumpTarget: JumpTarget(
                        terminalApp: "Antigravity",
                        workspaceName: "old",
                        paneTitle: "Antigravity ag-stale",
                        workingDirectory: "/tmp/old"
                    )
                )
            )
        )
        coordinator.stateAccessor = { state }

        let aliveWhileRunning = coordinator.sessionIDsWithAliveProcesses(
            activeProcesses: [],
            isCodexAppRunning: false,
            isOpenCodeAppRunning: false,
            isAntigravityAppRunning: true
        )
        #expect(aliveWhileRunning.contains("ag-fresh"))
        #expect(aliveWhileRunning.contains("ag-stale"))

        let aliveWhenQuit = coordinator.sessionIDsWithAliveProcesses(
            activeProcesses: [],
            isCodexAppRunning: false,
            isOpenCodeAppRunning: false,
            isAntigravityAppRunning: false
        )
        #expect(!aliveWhenQuit.contains("ag-fresh"))
    }

    @Test
    func discoveryMergesRecentChatsOnlyWhileAppIsRunning() {
        let coordinator = SessionDiscoveryCoordinator()
        var state = SessionState()
        coordinator.stateAccessor = { state }
        coordinator.stateUpdater = { state = $0 }

        var session = AgentSession(
            id: "conv-1",
            title: "Antigravity · repo",
            tool: .antigravity,
            origin: .live,
            phase: .completed,
            summary: "Idle chat",
            updatedAt: Date.now.addingTimeInterval(-3_600),
            jumpTarget: JumpTarget(
                terminalApp: "Antigravity",
                workspaceName: "repo",
                paneTitle: "Antigravity conv-1",
                workingDirectory: "/tmp/repo"
            )
        )
        session.isHookManaged = true
        session.isProcessAlive = true

        coordinator.applyAntigravityDiscovery([session], isAntigravityAppRunning: false)
        #expect(state.sessions.isEmpty)

        coordinator.applyAntigravityDiscovery([session], isAntigravityAppRunning: true)
        #expect(state.sessions.map(\.id) == ["conv-1"])
        #expect(state.session(id: "conv-1")?.isVisibleInIsland == true)

        coordinator.applyAntigravityDiscovery([session], isAntigravityAppRunning: true)
        #expect(state.sessions.map(\.id) == ["conv-1"])

        var running = session
        running.phase = .running
        running.updatedAt = session.updatedAt.addingTimeInterval(5)
        running.summary = "Still working"
        coordinator.applyAntigravityDiscovery([running], isAntigravityAppRunning: true)
        #expect(state.session(id: "conv-1")?.phase == .running)
        #expect(state.session(id: "conv-1")?.summary == "Still working")
    }

    @Test
    func staleDiscoveryDoesNotReopenHookCompletedAntigravitySessionAndPreservesMetadata() {
        let coordinator = SessionDiscoveryCoordinator()
        let turnStart = Date.now.addingTimeInterval(-180)
        let hookStopTime = Date.now.addingTimeInterval(-60)

        let jumpTarget = JumpTarget(
            terminalApp: "Antigravity",
            workspaceName: "repo",
            paneTitle: "Antigravity conv-antigravity",
            workingDirectory: "/tmp/repo"
        )
        var state = SessionState()
        state.apply(
            .sessionStarted(
                SessionStarted(
                    sessionID: "conv-antigravity",
                    title: "Antigravity · repo",
                    tool: .antigravity,
                    origin: .live,
                    initialPhase: .running,
                    summary: "Fix the bug",
                    timestamp: turnStart,
                    jumpTarget: jumpTarget
                )
            )
        )
        state.apply(
            .antigravitySessionMetadataUpdated(
                AntigravitySessionMetadataUpdated(
                    sessionID: "conv-antigravity",
                    antigravityMetadata: AntigravitySessionMetadata(
                        lastUserPrompt: "Fix the bug",
                        lastAssistantMessage: "Fixed it.",
                        lastTurnStartedAt: turnStart
                    ),
                    timestamp: hookStopTime
                )
            )
        )
        state.apply(
            .sessionCompleted(
                SessionCompleted(
                    sessionID: "conv-antigravity",
                    summary: "Fixed it.",
                    timestamp: hookStopTime
                )
            )
        )
        coordinator.stateAccessor = { state }
        coordinator.stateUpdater = { state = $0 }

        var staleFlush = AgentSession(
            id: "conv-antigravity",
            title: "Antigravity · repo",
            tool: .antigravity,
            origin: .live,
            phase: .running,
            summary: "Antigravity is thinking in repo.",
            updatedAt: hookStopTime.addingTimeInterval(30),
            jumpTarget: jumpTarget
        )
        staleFlush.isHookManaged = true
        staleFlush.isProcessAlive = true
        staleFlush.antigravityMetadata = AntigravitySessionMetadata(
            transcriptPath: "/tmp/transcript.jsonl",
            lastTurnStartedAt: turnStart
        )

        coordinator.applyAntigravityDiscovery([staleFlush], isAntigravityAppRunning: true)
        let afterStale = state.session(id: "conv-antigravity")
        #expect(afterStale?.phase == .completed)
        #expect(afterStale?.summary == "Fixed it.")
        #expect(afterStale?.updatedAt == hookStopTime)
        #expect(afterStale?.antigravityMetadata?.lastUserPrompt == "Fix the bug")
        #expect(afterStale?.antigravityMetadata?.lastAssistantMessage == "Fixed it.")
        #expect(afterStale?.antigravityMetadata?.transcriptPath == "/tmp/transcript.jsonl")

        var newTurn = staleFlush
        newTurn.updatedAt = hookStopTime.addingTimeInterval(90)
        newTurn.antigravityMetadata = AntigravitySessionMetadata(
            transcriptPath: "/tmp/transcript.jsonl",
            lastTurnStartedAt: hookStopTime.addingTimeInterval(90)
        )
        coordinator.applyAntigravityDiscovery([newTurn], isAntigravityAppRunning: true)
        let afterNewTurn = state.session(id: "conv-antigravity")
        #expect(afterNewTurn?.phase == .running)
        #expect(afterNewTurn?.antigravityMetadata?.lastUserPrompt == "Fix the bug")
    }

    @Test
    func discoveryCompletionEmitsSessionCompletedForNotificationAndAttachesReplyMetadata() {
        let coordinator = SessionDiscoveryCoordinator()
        let turnStart = Date.now.addingTimeInterval(-30)
        let completionTime = Date.now

        let jumpTarget = JumpTarget(
            terminalApp: "Antigravity",
            workspaceName: "repo",
            paneTitle: "Antigravity conv-notify",
            workingDirectory: "/tmp/repo"
        )
        var state = SessionState()
        state.apply(
            .sessionStarted(
                SessionStarted(
                    sessionID: "conv-notify",
                    title: "Antigravity · repo",
                    tool: .antigravity,
                    origin: .live,
                    initialPhase: .running,
                    summary: "Working",
                    timestamp: turnStart,
                    jumpTarget: jumpTarget
                )
            )
        )
        state.apply(
            .antigravitySessionMetadataUpdated(
                AntigravitySessionMetadataUpdated(
                    sessionID: "conv-notify",
                    antigravityMetadata: AntigravitySessionMetadata(
                        lastUserPrompt: "Why did it stay thinking?",
                        lastTurnStartedAt: turnStart
                    ),
                    timestamp: turnStart
                )
            )
        )

        var emittedEvents: [AgentEvent] = []
        coordinator.stateAccessor = { state }
        coordinator.stateUpdater = { state = $0 }
        coordinator.onAgentEvent = { event in
            emittedEvents.append(event)
            state.apply(event)
        }

        var completedFromTranscript = AgentSession(
            id: "conv-notify",
            title: "Antigravity · repo",
            tool: .antigravity,
            origin: .live,
            phase: .completed,
            summary: "Fixed the lagging discovery bug.",
            updatedAt: completionTime,
            jumpTarget: jumpTarget
        )
        completedFromTranscript.isHookManaged = true
        completedFromTranscript.isProcessAlive = true
        completedFromTranscript.antigravityMetadata = AntigravitySessionMetadata(
            transcriptPath: "/tmp/transcript.jsonl",
            lastAssistantMessage: "Fixed the lagging discovery bug.",
            lastAssistantMessageBody: "Fixed the lagging discovery bug.\n\nAll checks passed.",
            lastTurnStartedAt: turnStart
        )

        coordinator.applyAntigravityDiscovery([completedFromTranscript], isAntigravityAppRunning: true)

        #expect(emittedEvents.contains(where: {
            if case let .sessionCompleted(completed) = $0 {
                return completed.sessionID == "conv-notify"
                    && completed.summary == "Fixed the lagging discovery bug."
            }
            return false
        }))
        let settled = state.session(id: "conv-notify")
        #expect(settled?.phase == .completed)
        #expect(settled?.antigravityMetadata?.lastUserPrompt == "Why did it stay thinking?")
        #expect(settled?.antigravityMetadata?.lastAssistantMessageBody == "Fixed the lagging discovery bug.\n\nAll checks passed.")

        // Re-polling the same completed discovery row must not re-emit completion.
        emittedEvents.removeAll()
        coordinator.applyAntigravityDiscovery([completedFromTranscript], isAntigravityAppRunning: true)
        #expect(emittedEvents.isEmpty)
    }

    @Test
    func agyCLISessionFollowsProcessPresenceNotDesktopApp() {
        let coordinator = ProcessMonitoringCoordinator()
        var state = SessionState()
        state.apply(
            .sessionStarted(
                SessionStarted(
                    sessionID: "agy-cli-1",
                    title: "Antigravity · cli",
                    tool: .antigravity,
                    origin: .live,
                    initialPhase: .running,
                    summary: "Working",
                    timestamp: .now,
                    jumpTarget: JumpTarget(
                        terminalApp: "Ghostty",
                        workspaceName: "cli",
                        paneTitle: "agy",
                        workingDirectory: "/tmp/cli",
                        terminalTTY: "/dev/ttys003"
                    )
                )
            )
        )
        coordinator.stateAccessor = { state }

        let withoutProcess = coordinator.sessionIDsWithAliveProcesses(
            activeProcesses: [],
            isCodexAppRunning: false,
            isOpenCodeAppRunning: false,
            isAntigravityAppRunning: true
        )
        #expect(!withoutProcess.contains("agy-cli-1"))

        let withProcess = coordinator.sessionIDsWithAliveProcesses(
            activeProcesses: [
                .init(
                    tool: .antigravity,
                    sessionID: nil,
                    workingDirectory: "/tmp/cli",
                    terminalTTY: "/dev/ttys003",
                    terminalApp: "Ghostty"
                ),
            ],
            isCodexAppRunning: false,
            isOpenCodeAppRunning: false,
            isAntigravityAppRunning: false
        )
        #expect(withProcess.contains("agy-cli-1"))
    }

    @Test
    nonisolated func jumpServiceActivatesAntigravityByBundleIdentifier() throws {
        let opened = OpenedArgsBox()
        let service = TerminalJumpService(
            applicationResolver: { bundleID in
                bundleID == "com.google.antigravity"
                    ? URL(fileURLWithPath: "/Applications/Antigravity.app")
                    : nil
            },
            appRunningChecker: { $0 == "com.google.antigravity" },
            openAction: { args in
                opened.calls.append(args)
            }
        )

        let result = try service.jump(
            to: JumpTarget(
                terminalApp: "Antigravity",
                workspaceName: "repo",
                paneTitle: "Antigravity conv-1",
                workingDirectory: "/tmp/repo"
            )
        )

        #expect(result == "Activated Antigravity.")
        #expect(opened.calls == [["-b", "com.google.antigravity"]])
    }
}

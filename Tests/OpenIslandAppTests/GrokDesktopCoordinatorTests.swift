import Foundation
import Testing
@testable import OpenIslandApp
@testable import OpenIslandCore

@MainActor
struct GrokDesktopCoordinatorTests {
    @MainActor
    private final class RecorderHarness {
        var state = SessionState()
        var events: [AgentEvent] = []
        var statusMessages: [String] = []
        let coordinator = SessionDiscoveryCoordinator()

        init() {
            coordinator.stateAccessor = { [weak self] in self?.state ?? SessionState() }
            coordinator.stateUpdater = { [weak self] newState in self?.state = newState }
            coordinator.onGrokDesktopEvent = { [weak self] event in
                guard let self else { return }
                self.events.append(event)
                self.coordinator.noteGrokDesktopTrackedEvent(event)
                self.state.apply(event)
            }
            coordinator.onStatusMessage = { [weak self] message in
                self?.statusMessages.append(message)
            }
        }
    }

    private func writeSessionFiles(
        root: URL,
        sessionID: String,
        createdAt: Date,
        updatedAt: Date,
        events: [String],
        lastTurnSummary: String? = nil
    ) throws {
        let fm = FileManager.default
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let workspaceDir = root
            .appendingPathComponent("agent-home/sessions/%2Ftmp%2Fgrok-demo", isDirectory: true)
        let sessionDir = workspaceDir.appendingPathComponent(sessionID, isDirectory: true)
        try fm.createDirectory(at: sessionDir, withIntermediateDirectories: true)

        var summaryDict: [String: Any] = [
            "info": ["id": sessionID, "cwd": "/tmp/grok-demo"],
            "generated_title": "Session \(sessionID)",
            "head_branch": "main",
            "current_model_id": "grok-4.7",
            "created_at": iso.string(from: createdAt),
            "updated_at": iso.string(from: updatedAt),
            "last_active_at": iso.string(from: updatedAt),
        ]
        if let lastTurnSummary {
            summaryDict["last_turn_summary"] = lastTurnSummary
        }

        let summaryURL = sessionDir.appendingPathComponent("summary.json")
        try JSONSerialization.data(withJSONObject: summaryDict).write(to: summaryURL)
        try fm.setAttributes([.modificationDate: updatedAt], ofItemAtPath: summaryURL.path)

        let eventsURL = sessionDir.appendingPathComponent("events.jsonl")
        try (events.joined(separator: "\n") + "\n").write(to: eventsURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.modificationDate: updatedAt], ofItemAtPath: eventsURL.path)
    }

    @Test
    func completedGrokAppSessionDoesNotReNotifyAfter10MinuteEvictionAnd3SecondRediscovery() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("grok-coord-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let now = Date.now
        let startDate = now.addingTimeInterval(-700)
        let turn1At = now.addingTimeInterval(-650)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let turn1Events = [
            #"{"ts":"\#(iso.string(from: turn1At.addingTimeInterval(-3)))","type":"turn_started","session_id":"sess-1","model_id":"grok-4.7"}"#,
            #"{"ts":"\#(iso.string(from: turn1At))","type":"turn_ended","outcome":"completed"}"#,
        ]
        try writeSessionFiles(
            root: root,
            sessionID: "sess-1",
            createdAt: turn1At.addingTimeInterval(-3),
            updatedAt: turn1At,
            events: turn1Events,
            lastTurnSummary: "Ready on frontend"
        )

        let discovery = GrokDesktopDiscovery(applicationSupportRootURL: root)
        let harness = RecorderHarness()
        defer { harness.coordinator.grokDesktopWatcher.stop() }

        // Initial live poll sees Turn 1 complete shortly after coordinator launch -> notifies ONCE.
        let result1 = discovery.discoverRecentSessions(within: 86_400, orphanRunningStaleThreshold: 1_800, now: turn1At)
        harness.coordinator.applyGrokDesktopDiscovery(
            result1,
            emitLiveNotifications: true,
            isGrokAppRunningOverride: true,
            now: turn1At,
            coordinatorStartDateOverride: startDate
        )
        #expect(harness.events.count == 2)
        #expect(harness.state.sessions.map(\.id) == ["sess-1"])

        // Second poll 3 seconds later emits nothing new.
        harness.coordinator.applyGrokDesktopDiscovery(
            result1,
            emitLiveNotifications: true,
            isGrokAppRunningOverride: true,
            now: turn1At.addingTimeInterval(3),
            coordinatorStartDateOverride: startDate
        )
        #expect(harness.events.count == 2)

        // > 10 minutes later, ProcessMonitoringCoordinator evicts the stale completed session.
        let monitoring = ProcessMonitoringCoordinator()
        monitoring.stateAccessor = { harness.state }
        let aliveIDs = monitoring.sessionIDsWithAliveProcesses(
            activeProcesses: [],
            isCodexAppRunning: false,
            isGrokAppRunning: true
        )
        #expect(aliveIDs.isEmpty)
        harness.state.markProcessLiveness(aliveSessionIDs: aliveIDs)
        _ = harness.state.removeInvisibleSessions()
        #expect(harness.state.sessions.isEmpty)

        // 3 seconds after eviction, unchanged discovery must NOT resurrect or re-notify Turn 1.
        harness.statusMessages.removeAll()
        let resultAfterEviction = discovery.discoverRecentSessions(within: 86_400, orphanRunningStaleThreshold: 1_800, now: now)
        harness.coordinator.applyGrokDesktopDiscovery(
            resultAfterEviction,
            emitLiveNotifications: true,
            isGrokAppRunningOverride: true,
            now: now,
            coordinatorStartDateOverride: startDate
        )
        #expect(harness.state.sessions.isEmpty)
        #expect(harness.events.count == 2)
        #expect(harness.statusMessages.isEmpty)

        // If the user later resumes the same chat for Turn 2, Turn 2 still notifies ONCE.
        let turn2At = now.addingTimeInterval(5)
        let turn2Events = turn1Events + [
            #"{"ts":"\#(iso.string(from: turn2At.addingTimeInterval(-2)))","type":"turn_started","session_id":"sess-1","model_id":"grok-4.7"}"#,
            #"{"ts":"\#(iso.string(from: turn2At))","type":"turn_ended","outcome":"completed"}"#,
        ]
        try writeSessionFiles(
            root: root,
            sessionID: "sess-1",
            createdAt: turn1At.addingTimeInterval(-3),
            updatedAt: turn2At,
            events: turn2Events,
            lastTurnSummary: "Implemented table filter"
        )

        let resultTurn2 = discovery.discoverRecentSessions(within: 86_400, orphanRunningStaleThreshold: 1_800, now: turn2At)
        harness.coordinator.applyGrokDesktopDiscovery(
            resultTurn2,
            emitLiveNotifications: true,
            isGrokAppRunningOverride: true,
            now: turn2At,
            coordinatorStartDateOverride: startDate
        )
        #expect(harness.events.count == 4)
        #expect(harness.state.sessions.map(\.id) == ["sess-1"])

        harness.coordinator.applyGrokDesktopDiscovery(
            resultTurn2,
            emitLiveNotifications: true,
            isGrokAppRunningOverride: true,
            now: turn2At.addingTimeInterval(3),
            coordinatorStartDateOverride: startDate
        )
        #expect(harness.events.count == 4)
    }

    @Test
    func watcherCompletedTurnSyncedToDiscoveryDoesNotReNotifyAfterEviction() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("grok-watcher-sync-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let now = Date.now
        let startDate = now.addingTimeInterval(-700)
        let startedAt = now.addingTimeInterval(-660)
        let endedAt = now.addingTimeInterval(-650)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        try writeSessionFiles(
            root: root,
            sessionID: "sess-watch",
            createdAt: startedAt,
            updatedAt: startedAt,
            events: [
                #"{"ts":"\#(iso.string(from: startedAt))","type":"turn_started","session_id":"sess-watch","model_id":"grok-4.7"}"#,
            ]
        )

        let discovery = GrokDesktopDiscovery(applicationSupportRootURL: root)
        let harness = RecorderHarness()
        defer { harness.coordinator.grokDesktopWatcher.stop() }

        // Discovery sees live running session first.
        let runningResult = discovery.discoverRecentSessions(within: 86_400, orphanRunningStaleThreshold: 1_800, now: startedAt)
        harness.coordinator.applyGrokDesktopDiscovery(
            runningResult,
            emitLiveNotifications: true,
            isGrokAppRunningOverride: true,
            now: startedAt,
            coordinatorStartDateOverride: startDate
        )
        #expect(harness.state.sessions.map(\.id) == ["sess-watch"])
        #expect(harness.events.isEmpty)

        // Watcher completes the turn via .desktopStream -> recorded via noteGrokDesktopTrackedEvent.
        let completionEvent = AgentEvent.sessionCompleted(
            SessionCompleted(
                sessionID: "sess-watch",
                summary: "Watcher completed turn",
                timestamp: endedAt
            )
        )
        harness.coordinator.noteGrokDesktopTrackedEvent(completionEvent)
        harness.state.apply(completionEvent)

        // Simulate 10-minute eviction.
        harness.state.markProcessLiveness(aliveSessionIDs: [])
        _ = harness.state.removeInvisibleSessions()
        #expect(harness.state.sessions.isEmpty)

        // Now disk also reflects Turn 1 ended; rediscovery must stay silent and not resurrect.
        try writeSessionFiles(
            root: root,
            sessionID: "sess-watch",
            createdAt: startedAt,
            updatedAt: endedAt,
            events: [
                #"{"ts":"\#(iso.string(from: startedAt))","type":"turn_started","session_id":"sess-watch","model_id":"grok-4.7"}"#,
                #"{"ts":"\#(iso.string(from: endedAt))","type":"turn_ended","outcome":"completed"}"#,
            ],
            lastTurnSummary: "Watcher completed turn"
        )
        let postEvictionResult = discovery.discoverRecentSessions(within: 86_400, orphanRunningStaleThreshold: 1_800, now: now)
        harness.coordinator.applyGrokDesktopDiscovery(
            postEvictionResult,
            emitLiveNotifications: true,
            isGrokAppRunningOverride: true,
            now: now,
            coordinatorStartDateOverride: startDate
        )
        #expect(harness.state.sessions.isEmpty)
        #expect(harness.events.isEmpty)
    }

    @Test
    func dismissedCompletedGrokSessionDoesNotResurfaceInside10MinuteWindow() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("grok-dismiss-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let now = Date.now
        let startDate = now.addingTimeInterval(-60)
        let turn1At = now.addingTimeInterval(-10)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        try writeSessionFiles(
            root: root,
            sessionID: "sess-dismiss",
            createdAt: turn1At.addingTimeInterval(-2),
            updatedAt: turn1At,
            events: [
                #"{"ts":"\#(iso.string(from: turn1At.addingTimeInterval(-2)))","type":"turn_started","session_id":"sess-dismiss","model_id":"grok-4.7"}"#,
                #"{"ts":"\#(iso.string(from: turn1At))","type":"turn_ended","outcome":"completed"}"#,
            ],
            lastTurnSummary: "Done"
        )

        let discovery = GrokDesktopDiscovery(applicationSupportRootURL: root)
        let harness = RecorderHarness()
        defer { harness.coordinator.grokDesktopWatcher.stop() }

        let result = discovery.discoverRecentSessions(within: 86_400, orphanRunningStaleThreshold: 1_800, now: turn1At)
        harness.coordinator.applyGrokDesktopDiscovery(
            result,
            emitLiveNotifications: true,
            isGrokAppRunningOverride: true,
            now: turn1At,
            coordinatorStartDateOverride: startDate
        )
        #expect(harness.events.count == 2)

        // User manually dismisses the completed card within the 10-minute window.
        harness.state = SessionState(sessions: [])

        // Unchanged disk state 3s later stays dismissed and does not re-notify.
        harness.coordinator.applyGrokDesktopDiscovery(
            result,
            emitLiveNotifications: true,
            isGrokAppRunningOverride: true,
            now: now,
            coordinatorStartDateOverride: startDate
        )
        harness.coordinator.grokDesktopWatcher.stop()
        #expect(harness.state.sessions.isEmpty)
        #expect(harness.events.count == 2)
    }

    @Test
    func discoveryBeatingWatcherOnTrackedRunningGrokSessionStillNotifiesCompletion() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("grok-race-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let now = Date.now
        let startDate = now.addingTimeInterval(-60)
        let startedAt = now.addingTimeInterval(-10)
        let endedAt = now.addingTimeInterval(-2)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        try writeSessionFiles(
            root: root,
            sessionID: "sess-race",
            createdAt: startedAt,
            updatedAt: startedAt,
            events: [
                #"{"ts":"\#(iso.string(from: startedAt))","type":"turn_started","session_id":"sess-race","model_id":"grok-4.7"}"#,
            ]
        )

        let discovery = GrokDesktopDiscovery(applicationSupportRootURL: root)
        let harness = RecorderHarness()
        defer { harness.coordinator.grokDesktopWatcher.stop() }

        let runningResult = discovery.discoverRecentSessions(within: 86_400, orphanRunningStaleThreshold: 1_800, now: startedAt)
        harness.coordinator.applyGrokDesktopDiscovery(
            runningResult,
            emitLiveNotifications: true,
            isGrokAppRunningOverride: true,
            now: startedAt,
            coordinatorStartDateOverride: startDate
        )
        #expect(harness.state.session(id: "sess-race")?.phase == .running)
        #expect(harness.events.isEmpty)

        // Turn completes on disk and the 3s discovery scan sees it before the 2s watcher fires.
        try writeSessionFiles(
            root: root,
            sessionID: "sess-race",
            createdAt: startedAt,
            updatedAt: endedAt,
            events: [
                #"{"ts":"\#(iso.string(from: startedAt))","type":"turn_started","session_id":"sess-race","model_id":"grok-4.7"}"#,
                #"{"ts":"\#(iso.string(from: endedAt))","type":"turn_ended","outcome":"completed"}"#,
            ],
            lastTurnSummary: "All checks green"
        )

        let completedResult = discovery.discoverRecentSessions(within: 86_400, orphanRunningStaleThreshold: 1_800, now: now)
        harness.coordinator.applyGrokDesktopDiscovery(
            completedResult,
            emitLiveNotifications: true,
            isGrokAppRunningOverride: true,
            now: now,
            coordinatorStartDateOverride: startDate
        )

        let completionEvents = harness.events.filter {
            if case .sessionCompleted = $0 { return true }
            return false
        }
        #expect(completionEvents.count == 1)
        #expect(harness.state.session(id: "sess-race")?.phase == .completed)
        #expect(harness.state.session(id: "sess-race")?.summary == "All checks green")

        // Repeated discovery poll does not emit a duplicate completion.
        harness.coordinator.applyGrokDesktopDiscovery(
            completedResult,
            emitLiveNotifications: true,
            isGrokAppRunningOverride: true,
            now: now.addingTimeInterval(3),
            coordinatorStartDateOverride: startDate
        )
        let completionEventsAfterSecondPoll = harness.events.filter {
            if case .sessionCompleted = $0 { return true }
            return false
        }
        #expect(completionEventsAfterSecondPoll.count == 1)
    }

    @Test
    func codexAppServerTurnCompletedAndIdleEmitCompletionWithoutSwallowingNotification() throws {
        @MainActor
        final class CodexBox {
            var state = SessionState(
                sessions: [
                    AgentSession(
                        id: "thread-1",
                        title: "Codex · demo",
                        tool: .codex,
                        origin: .live,
                        attachmentState: .attached,
                        phase: .running,
                        summary: "Working",
                        updatedAt: .now,
                        jumpTarget: JumpTarget(
                            terminalApp: "Codex.app",
                            workspaceName: "demo",
                            paneTitle: "Demo"
                        )
                    ),
                ]
            )
            var emitted: [AgentEvent] = []
        }

        let box = CodexBox()
        let coordinator = CodexAppServerCoordinator()
        coordinator.isSessionTracked = { id in box.state.session(id: id) != nil }
        coordinator.sessionPhaseAccessor = { id in box.state.session(id: id)?.phase }
        coordinator.onEvent = { event in
            box.emitted.append(event)
            box.state.apply(event)
        }

        let completedTurn = try JSONDecoder().decode(CodexTurn.self, from: Data(#"{"id":"turn-1","status":"completed"}"#.utf8))
        let idleStatus = try JSONDecoder().decode(CodexThreadStatus.self, from: Data(#"{"type":"idle"}"#.utf8))

        coordinator.handleNotification(.turnCompleted(threadId: "thread-1", turn: completedTurn))
        #expect(box.emitted.count == 1)
        #expect(IslandSurface.notificationSurface(for: box.emitted[0]) == .sessionList(actionableSessionID: "thread-1"))
        #expect(box.state.session(id: "thread-1")?.phase == .completed)
        #expect(box.state.session(id: "thread-1")?.isSessionEnded == false)

        // Subsequent idle notification must not overwrite summary or re-emit.
        coordinator.handleNotification(.threadStatusChanged(threadId: "thread-1", status: idleStatus))
        #expect(box.emitted.count == 1)
    }

    @Test
    func processMonitoringClearsInitialResolutionAfterTimeoutWhenTerminalProbeUnavailable() {
        let monitoring = ProcessMonitoringCoordinator()
        monitoring.initialResolutionTimeout = 0

        let ghosttySession = AgentSession(
            id: "ghostty-tcc",
            title: "Codex · repo",
            tool: .codex,
            origin: .live,
            attachmentState: .attached,
            phase: .running,
            summary: "Working",
            updatedAt: .now,
            jumpTarget: JumpTarget(
                terminalApp: "Ghostty",
                workspaceName: "repo",
                paneTitle: "codex"
            )
        )
        monitoring.stateAccessor = { SessionState(sessions: [ghosttySession]) }
        monitoring.isResolvingInitialLiveSessions = true

        monitoring.reconcileSessionAttachments(
            activeProcesses: [],
            ghosttyAvailability: .unavailable(appIsRunning: true),
            terminalAvailability: .unavailable(appIsRunning: true),
            observedCodexAppRunning: false,
            observedGrokAppRunning: false
        )

        #expect(monitoring.isResolvingInitialLiveSessions == false)
    }
}

import Foundation
import Testing
@testable import OpenIslandCore

struct GrokDesktopSessionTrackingTests {
    @Test
    func reducerIgnoresAutoAllowedPermissionBurstInSameBatch() {
        var snapshot = GrokDesktopEventSnapshot()
        let lines = [
            #"{"ts":"2026-12-02T10:00:00.000Z","type":"turn_started","session_id":"s1","model_id":"grok-4.7"}"#,
            #"{"ts":"2026-12-02T10:00:01.000Z","type":"tool_started","tool_name":"grep"}"#,
            #"{"ts":"2026-12-02T10:00:01.000Z","type":"permission_requested","tool_name":"grep"}"#,
            #"{"ts":"2026-12-02T10:00:01.000Z","type":"permission_resolved","tool_name":"grep","decision":"allow","wait_ms":0}"#,
        ]

        let oldSnapshot = snapshot
        GrokDesktopEventReducer.apply(lines: lines, to: &snapshot)
        let events = GrokDesktopEventReducer.events(
            from: oldSnapshot,
            to: snapshot,
            sessionID: "s1",
            workingDirectory: "/tmp/demo",
            workspaceName: "demo",
            metadata: GrokSessionMetadata(currentTool: snapshot.currentTool)
        )

        #expect(snapshot.effectivePhase == .running)
        #expect(snapshot.pendingPermissionCount == 0)
        #expect(snapshot.currentTool == "grep")
        #expect(events.contains {
            if case .permissionRequested = $0 { return true }
            return false
        } == false)
        #expect(events.contains {
            if case let .activityUpdated(payload) = $0 {
                return payload.phase == .running && payload.summary.contains("grep")
            }
            return false
        })
    }

    @Test
    func reducerEmitsApprovalThenResolutionAndCompletionAcrossBatches() {
        var snapshot = GrokDesktopEventSnapshot(phase: .running, turnCount: 1)

        // Batch 1: unresolved permission request
        let old1 = snapshot
        GrokDesktopEventReducer.apply(lines: [
            #"{"ts":"2026-12-02T10:01:00.000Z","type":"permission_requested","tool_name":"bash"}"#,
        ], to: &snapshot)
        let events1 = GrokDesktopEventReducer.events(
            from: old1,
            to: snapshot,
            sessionID: "s1",
            workingDirectory: "/tmp/demo",
            workspaceName: "demo",
            metadata: nil
        )
        #expect(snapshot.effectivePhase == .waitingForApproval)
        #expect(events1.contains {
            if case let .permissionRequested(payload) = $0 {
                return payload.request.toolName == "bash" && payload.request.requiresTerminalApproval
            }
            return false
        })

        // Batch 2: resolved permission
        let old2 = snapshot
        GrokDesktopEventReducer.apply(lines: [
            #"{"ts":"2026-12-02T10:01:05.000Z","type":"permission_resolved","tool_name":"bash","decision":"allow","wait_ms":5000}"#,
            #"{"ts":"2026-12-02T10:01:05.100Z","type":"tool_started","tool_name":"bash"}"#,
        ], to: &snapshot)
        let events2 = GrokDesktopEventReducer.events(
            from: old2,
            to: snapshot,
            sessionID: "s1",
            workingDirectory: "/tmp/demo",
            workspaceName: "demo",
            metadata: nil
        )
        #expect(snapshot.effectivePhase == .running)
        #expect(events2.contains {
            if case .actionableStateResolved = $0 { return true }
            return false
        })

        // Batch 3: cancelled turn completion marks interrupt
        let old3 = snapshot
        GrokDesktopEventReducer.apply(lines: [
            #"{"ts":"2026-12-02T10:01:10.000Z","type":"turn_ended","outcome":"cancelled"}"#,
        ], to: &snapshot)
        let events3 = GrokDesktopEventReducer.events(
            from: old3,
            to: snapshot,
            sessionID: "s1",
            workingDirectory: "/tmp/demo",
            workspaceName: "demo",
            metadata: nil
        )
        #expect(snapshot.effectivePhase == .completed)
        #expect(events3.contains {
            if case let .sessionCompleted(payload) = $0 {
                return payload.isInterrupt == true
            }
            return false
        })
    }

    @Test
    func discoveryReadsActiveArchivedAndOrphanSessionsAndWatcherTailsAppends() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("grok-desktop-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let now = Date.now
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let workspaceDir = root
            .appendingPathComponent("agent-home/sessions/%2Ftmp%2Fdemosite", isDirectory: true)
        let activeSessionDir = workspaceDir.appendingPathComponent("sess-active", isDirectory: true)
        let archivedSessionDir = workspaceDir.appendingPathComponent("sess-archived", isDirectory: true)
        let orphanSessionDir = workspaceDir.appendingPathComponent("sess-orphan", isDirectory: true)
        try fm.createDirectory(at: activeSessionDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: archivedSessionDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: orphanSessionDir, withIntermediateDirectories: true)

        let indexJSON = """
        [
          {"id":"chat-1","title":"Refactor header","agentSessionId":"sess-active","archived":false,"worktreeBranch":"feat/ui"},
          {"id":"chat-2","title":"Old archived","agentSessionId":"sess-archived","archived":true}
        ]
        """
        try indexJSON.write(to: root.appendingPathComponent("sessions_index.json"), atomically: true, encoding: .utf8)

        let promptHistory = """
        {"timestamp":"\(iso.string(from: now))","session_id":"sess-active","prompt":"Fix navbar alignment"}
        """
        try promptHistory.write(to: workspaceDir.appendingPathComponent("prompt_history.jsonl"), atomically: true, encoding: .utf8)

        func writeSummary(dir: URL, id: String, updatedAt: Date, lastTurnSummary: String? = nil) throws {
            var summaryDict: [String: Any] = [
                "info": ["id": id, "cwd": "/tmp/demosite"],
                "generated_title": "Session \(id)",
                "head_branch": "main",
                "current_model_id": "grok-4.7",
                "created_at": iso.string(from: updatedAt),
                "updated_at": iso.string(from: updatedAt),
                "last_active_at": iso.string(from: updatedAt),
            ]
            if let lastTurnSummary {
                summaryDict["last_turn_summary"] = lastTurnSummary
            }
            let summaryData = try JSONSerialization.data(withJSONObject: summaryDict)
            let summaryURL = dir.appendingPathComponent("summary.json")
            try summaryData.write(to: summaryURL)
            try fm.setAttributes([.modificationDate: updatedAt], ofItemAtPath: summaryURL.path)
        }

        func writeSession(dir: URL, id: String, updatedAt: Date, events: [String], lastTurnSummary: String? = nil) throws {
            try writeSummary(dir: dir, id: id, updatedAt: updatedAt, lastTurnSummary: lastTurnSummary)
            let eventsURL = dir.appendingPathComponent("events.jsonl")
            try (events.joined(separator: "\n") + "\n").write(to: eventsURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.modificationDate: updatedAt], ofItemAtPath: eventsURL.path)
        }

        try writeSession(
            dir: activeSessionDir,
            id: "sess-active",
            updatedAt: now.addingTimeInterval(-30),
            events: [
                #"{"ts":"\#(iso.string(from: now.addingTimeInterval(-30)))","type":"turn_started","session_id":"sess-active","model_id":"grok-4.7"}"#,
                #"{"ts":"\#(iso.string(from: now.addingTimeInterval(-20)))","type":"tool_started","tool_name":"edit_file"}"#,
            ]
        )
        try writeSession(
            dir: archivedSessionDir,
            id: "sess-archived",
            updatedAt: now.addingTimeInterval(-20),
            events: [
                #"{"ts":"\#(iso.string(from: now.addingTimeInterval(-20)))","type":"turn_ended","outcome":"completed"}"#,
            ],
            lastTurnSummary: "Done"
        )
        try writeSession(
            dir: orphanSessionDir,
            id: "sess-orphan",
            updatedAt: now.addingTimeInterval(-3_600),
            events: [
                #"{"ts":"\#(iso.string(from: now.addingTimeInterval(-3_600)))","type":"turn_started","session_id":"sess-orphan"}"#,
            ]
        )

        let discovery = GrokDesktopDiscovery(applicationSupportRootURL: root)
        let result = discovery.discoverRecentSessions(within: 86_400, orphanRunningStaleThreshold: 1_800, now: now)

        #expect(result.archivedSessionIDs == ["sess-archived"])
        #expect(result.sessions.count == 2)

        let active = try #require(result.sessions.first(where: { $0.id == "sess-active" }))
        #expect(active.tool == .grokBuild)
        #expect(active.isGrokAppSession)
        #expect(!active.isHookManaged)
        #expect(active.phase == .running)
        #expect(active.jumpTarget?.terminalApp == "Grok.app")
        #expect(active.grokMetadata?.lastUserPrompt == "Fix navbar alignment")
        #expect(active.grokMetadata?.currentTool == "edit_file")
        #expect(active.grokMetadata?.worktreeBranch == "main")

        let orphan = try #require(result.sessions.first(where: { $0.id == "sess-orphan" }))
        #expect(orphan.phase == .completed)

        // Watcher starts at EOF (does not replay existing running lines), then emits turn_ended when appended.
        final class EventBox: @unchecked Sendable {
            var values: [AgentEvent] = []
        }
        let captured = EventBox()
        let watcher = GrokDesktopWatcher(pollInterval: 0.05)
        watcher.eventHandler = { event in
            captured.values.append(event)
        }
        let target = try #require(result.watchTargets.first(where: { $0.sessionID == "sess-active" }))
        watcher.sync(targets: [target])
        #expect(captured.values.isEmpty)

        try writeSummary(
            dir: activeSessionDir,
            id: "sess-active",
            updatedAt: now,
            lastTurnSummary: "Header spacing updated"
        )
        let eventsURL = activeSessionDir.appendingPathComponent("events.jsonl")
        let handle = try FileHandle(forWritingTo: eventsURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"ts":"\#(iso.string(from: now))","type":"turn_ended","outcome":"completed"}"#.appending("\n").utf8))
        try handle.close()

        for _ in 0..<20 {
            if captured.values.contains(where: {
                if case .sessionCompleted = $0 { return true }
                return false
            }) {
                break
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        watcher.stop()

        #expect(captured.values.contains {
            if case let .sessionCompleted(payload) = $0 {
                return payload.sessionID == "sess-active" && payload.summary == "Header spacing updated"
            }
            return false
        })
    }

    @Test
    func sessionStateClassifiesGrokAppFromJumpTargetAndUsesAppLevelLiveness() throws {
        var state = SessionState()
        state.apply(
            .sessionStarted(
                SessionStarted(
                    sessionID: "grok-app-1",
                    title: "Grok · repo",
                    tool: .grokBuild,
                    origin: .live,
                    initialPhase: .running,
                    summary: "Working",
                    timestamp: .now,
                    jumpTarget: JumpTarget(
                        terminalApp: "Grok.app",
                        workspaceName: "repo",
                        paneTitle: "Task"
                    )
                )
            )
        )

        let session = try #require(state.session(id: "grok-app-1"))
        #expect(session.isGrokAppSession)
        #expect(!session.isHookManaged)
        #expect(session.isVisibleInIsland)

        state.markProcessLiveness(aliveSessionIDs: [])
        #expect(state.session(id: "grok-app-1")?.isProcessAlive == false)
        #expect(state.session(id: "grok-app-1")?.isVisibleInIsland == false)
    }

    @Test
    func discoveryCachesUnchangedSessionsAndAdvancesInitialOffsetOnAppend() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("grok-desktop-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let t0 = Date.now.addingTimeInterval(-30)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let workspaceDir = root
            .appendingPathComponent("agent-home/sessions/%2Ftmp%2Fcache-demo", isDirectory: true)
        let sessionDir = workspaceDir.appendingPathComponent("sess-cache", isDirectory: true)
        try fm.createDirectory(at: sessionDir, withIntermediateDirectories: true)

        func writeFiles(updatedAt: Date, events: [String], lastTurnSummary: String) throws {
            let summaryDict: [String: Any] = [
                "info": ["id": "sess-cache", "cwd": "/tmp/cache-demo"],
                "generated_title": "Cache demo",
                "head_branch": "main",
                "current_model_id": "grok-4.7",
                "created_at": iso.string(from: t0),
                "updated_at": iso.string(from: updatedAt),
                "last_active_at": iso.string(from: updatedAt),
                "last_turn_summary": lastTurnSummary,
            ]
            let summaryURL = sessionDir.appendingPathComponent("summary.json")
            try JSONSerialization.data(withJSONObject: summaryDict).write(to: summaryURL)
            try fm.setAttributes([.modificationDate: updatedAt], ofItemAtPath: summaryURL.path)

            let eventsURL = sessionDir.appendingPathComponent("events.jsonl")
            try (events.joined(separator: "\n") + "\n").write(to: eventsURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.modificationDate: updatedAt], ofItemAtPath: eventsURL.path)
        }

        let turn1Lines = [
            #"{"ts":"\#(iso.string(from: t0))","type":"turn_started","session_id":"sess-cache","model_id":"grok-4.7"}"#,
            #"{"ts":"\#(iso.string(from: t0.addingTimeInterval(2)))","type":"turn_ended","outcome":"completed"}"#,
        ]
        try writeFiles(updatedAt: t0, events: turn1Lines, lastTurnSummary: "Turn 1 complete")

        let eventsURL = sessionDir.appendingPathComponent("events.jsonl")
        let initialByteCount = UInt64(try Data(contentsOf: eventsURL).count)

        let discovery = GrokDesktopDiscovery(applicationSupportRootURL: root)
        let first = discovery.discoverRecentSessions(within: 86_400, orphanRunningStaleThreshold: 1_800, now: t0)
        let second = discovery.discoverRecentSessions(within: 86_400, orphanRunningStaleThreshold: 1_800, now: t0.addingTimeInterval(3))

        #expect(first == second)
        #expect(first.snapshotsBySessionID["sess-cache"]?.completedTurnCount == 1)
        #expect(first.watchTargets.first(where: { $0.sessionID == "sess-cache" })?.initialOffset == initialByteCount)

        let t1 = t0.addingTimeInterval(15)
        let turn2Lines = turn1Lines + [
            #"{"ts":"\#(iso.string(from: t1.addingTimeInterval(-2)))","type":"turn_started","session_id":"sess-cache","model_id":"grok-4.7"}"#,
            #"{"ts":"\#(iso.string(from: t1))","type":"turn_ended","outcome":"completed"}"#,
        ]
        try writeFiles(updatedAt: t1, events: turn2Lines, lastTurnSummary: "Turn 2 complete")
        let updatedByteCount = UInt64(try Data(contentsOf: eventsURL).count)

        let third = discovery.discoverRecentSessions(within: 86_400, orphanRunningStaleThreshold: 1_800, now: t1)
        #expect(third.snapshotsBySessionID["sess-cache"]?.completedTurnCount == 2)
        #expect(third.sessions.first(where: { $0.id == "sess-cache" })?.summary == "Turn 2 complete")
        let targetAfterAppend = try #require(third.watchTargets.first(where: { $0.sessionID == "sess-cache" }))
        #expect(targetAfterAppend.initialOffset == updatedByteCount)
        #expect(updatedByteCount > initialByteCount)
    }

    @Test
    func discoveryIgnoresSummaryOnlyTimestampRefreshOnStaleSessions() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("grok-desktop-stale-summary-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let now = Date.now
        let fiveDaysAgo = now.addingTimeInterval(-5 * 86_400)
        let twoHoursAgo = now.addingTimeInterval(-7_200)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let workspaceDir = root
            .appendingPathComponent("agent-home/sessions/%2Ftmp%2Fstale-demo", isDirectory: true)
        let veryOldDir = workspaceDir.appendingPathComponent("sess-very-old", isDirectory: true)
        let recentDir = workspaceDir.appendingPathComponent("sess-two-hours-ago", isDirectory: true)
        try fm.createDirectory(at: veryOldDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: recentDir, withIntermediateDirectories: true)

        func writeStaleTouchSession(dir: URL, id: String, eventDate: Date, summaryTouchDate: Date) throws {
            let summaryDict: [String: Any] = [
                "info": ["id": id, "cwd": "/tmp/stale-demo"],
                "generated_title": "Session \(id)",
                "current_model_id": "grok-4.7",
                "created_at": iso.string(from: eventDate),
                "updated_at": iso.string(from: summaryTouchDate),
                "last_active_at": iso.string(from: summaryTouchDate),
                "last_turn_summary": "Summary \(id)",
            ]
            let summaryURL = dir.appendingPathComponent("summary.json")
            try JSONSerialization.data(withJSONObject: summaryDict).write(to: summaryURL)
            try fm.setAttributes([.modificationDate: summaryTouchDate], ofItemAtPath: summaryURL.path)

            let eventsURL = dir.appendingPathComponent("events.jsonl")
            let events = [
                #"{"ts":"\#(iso.string(from: eventDate.addingTimeInterval(-10)))","type":"turn_started","session_id":"\#(id)"}"#,
                #"{"ts":"\#(iso.string(from: eventDate))","type":"turn_ended","outcome":"completed"}"#,
            ]
            try (events.joined(separator: "\n") + "\n").write(to: eventsURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.modificationDate: eventDate], ofItemAtPath: eventsURL.path)
        }

        try writeStaleTouchSession(dir: veryOldDir, id: "sess-very-old", eventDate: fiveDaysAgo, summaryTouchDate: now)
        try writeStaleTouchSession(dir: recentDir, id: "sess-two-hours-ago", eventDate: twoHoursAgo, summaryTouchDate: now)

        let discovery = GrokDesktopDiscovery(applicationSupportRootURL: root)
        let result = discovery.discoverRecentSessions(within: 86_400, orphanRunningStaleThreshold: 1_800, now: now)

        #expect(result.sessions.count == 1)
        let kept = try #require(result.sessions.first)
        #expect(kept.id == "sess-two-hours-ago")
        #expect(abs(kept.updatedAt.timeIntervalSince(twoHoursAgo)) < 1.0)
    }
}

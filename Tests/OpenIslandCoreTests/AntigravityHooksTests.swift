import Foundation
import Testing
@testable import OpenIslandCore

struct AntigravityHooksTests {
    private let openIslandCommand = "'/usr/local/bin/OpenIslandHooks' --source antigravity"
    private let vibeCommand = "'/Users/me/.vibe-island/bin/vibe-island-bridge' --source antigravity"

    // MARK: - Decode & Prompt Cleaning

    @Test
    func decodesCamelCaseToolPayloadAndUnwrapsUserRequest() throws {
        let json = """
        {
          "hookEventName": "PostToolUse",
          "conversationId": "ec33ebf9-0cba-4100-8142-c61503f6c587",
          "workspacePaths": ["/tmp/my-repo"],
          "cwd": "/tmp/my-repo",
          "transcriptPath": "/tmp/transcript.jsonl",
          "artifactDirectoryPath": "/tmp/artifacts",
          "modelName": "gemini-4",
          "lastUserInput": "<USER_REQUEST>\\nFix the failing unit test\\n</USER_REQUEST>\\n<ADDITIONAL_METADATA>\\nCurrent time: 2026-12-02\\n</ADDITIONAL_METADATA>",
          "toolCall": {
            "id": "toolu_01",
            "name": "run_command",
            "args": {
              "CommandLine": "swift test"
            }
          },
          "stepIdx": 5
        }
        """.data(using: .utf8)!

        let payload = try AntigravityHookPayload.decode(json)

        #expect(payload.hookEventName == .postToolUse)
        #expect(payload.sessionID == "ec33ebf9-0cba-4100-8142-c61503f6c587")
        #expect(payload.workspaceName == "my-repo")
        #expect(payload.sessionTitle == "Antigravity · my-repo")
        #expect(payload.cleanedUserInput == "Fix the failing unit test")
        #expect(payload.userPromptPreview == "Fix the failing unit test")
        #expect(payload.toolCall?.name == "run_command")
        #expect(payload.toolInputPreview == "swift test")
        #expect(payload.implicitSummary() == "Finished run_command: swift test")
    }

    @Test
    func fallsBackToFirstWorkspacePathWhenCwdMissing() throws {
        let json = """
        {
          "hookEventName": "session_start",
          "conversationId": "conv-1",
          "workspacePaths": ["/tmp/from-workspace-paths"]
        }
        """.data(using: .utf8)!

        let payload = try AntigravityHookPayload.decode(json)

        #expect(payload.hookEventName == .sessionStart)
        #expect(payload.cwd == "/tmp/from-workspace-paths")
        #expect(payload.workspaceName == "from-workspace-paths")
    }

    @Test
    func stripsTrailingMetadataWhenUserRequestTagAbsent() {
        let payload = AntigravityHookPayload(
            hookEventName: .preInvocation,
            conversationId: "conv-2",
            cwd: "/tmp/repo",
            lastUserInput: "Refactor bridge server\n<ADDITIONAL_METADATA>\nlocal time: 18:00"
        )

        #expect(payload.cleanedUserInput == "Refactor bridge server")
    }

    @Test
    func stopEventDetectsUserCancellation() {
        let canceled = AntigravityHookPayload(
            hookEventName: .stop,
            conversationId: "conv-cancel",
            cwd: "/tmp/repo",
            terminationReason: "USER_CANCELED"
        )
        let normal = AntigravityHookPayload(
            hookEventName: .stop,
            conversationId: "conv-ok",
            cwd: "/tmp/repo",
            terminationReason: "NO_TOOL_CALL"
        )

        #expect(canceled.isUserCanceled)
        #expect(!normal.isUserCanceled)
        #expect(canceled.implicitSummary().contains("interrupted"))
        #expect(normal.implicitSummary().contains("completed a turn"))
    }

    // MARK: - Transcript Reader

    @Test
    func transcriptReaderExtractsLatestCompletedPlannerReplyInCurrentTurn() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("antigravity-transcript-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let transcriptURL = dir.appendingPathComponent("transcript.jsonl")
        let lines = [
            #"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","content":"Old turn"}"#,
            #"{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","content":"Old answer"}"#,
            #"{"step_index":2,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","content":"New turn"}"#,
            #"{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"run_command"}]}"#,
            #"{"step_index":4,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","content":"All tests pass.\n\nReady to merge."}"#,
        ]
        try lines.joined(separator: "\n").write(to: transcriptURL, atomically: true, encoding: .utf8)

        let reply = AntigravityTranscriptReader.latestAssistantReply(at: transcriptURL.path)
        #expect(reply == "All tests pass.\n\nReady to merge.")
    }

    @Test
    func transcriptReaderStopsAtUserInputBoundaryWithoutLeakingPriorReply() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("antigravity-transcript-boundary-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let transcriptURL = dir.appendingPathComponent("transcript.jsonl")
        let lines = [
            #"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","content":"Turn 1"}"#,
            #"{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","content":"Turn 1 reply"}"#,
            #"{"step_index":2,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","content":"Turn 2"}"#,
            #"{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"run_command"}]}"#,
        ]
        try lines.joined(separator: "\n").write(to: transcriptURL, atomically: true, encoding: .utf8)

        #expect(AntigravityTranscriptReader.latestAssistantReply(at: transcriptURL.path) == nil)
    }

    @Test
    func transcriptReaderTurnSnapshotDetectsCompletedAndReopenedTurnsAcrossUTF8TailBoundary() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("antigravity-snapshot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let transcriptURL = dir.appendingPathComponent("transcript.jsonl")
        let filler = String(repeating: "中文日志", count: 400)
        var lines: [String] = []
        for idx in 0 ..< 95 {
            lines.append(#"{"step_index":\#(idx),"source":"MODEL","type":"GENERIC","status":"DONE","content":"\#(filler)"}"#)
        }
        lines.append(#"{"step_index":96,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-03T10:30:31Z","content":"问题"}"#)
        lines.append(#"{"step_index":97,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-03T10:34:49Z","content":"已修复"}"#)
        try lines.joined(separator: "\n").write(to: transcriptURL, atomically: true, encoding: .utf8)

        let completed = try #require(AntigravityTranscriptReader.turnSnapshot(at: transcriptURL.path))
        #expect(completed.isTurnComplete)
        #expect(completed.latestReply == "已修复")
        #expect(completed.latestReplyAt == AntigravityConversationDiscovery.parseTimestamp("2026-12-03T10:34:49Z"))
        #expect(completed.lastTurnStartAt == AntigravityConversationDiscovery.parseTimestamp("2026-12-03T10:30:31Z"))

        lines.append(#"{"step_index":98,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-12-03T10:36:00Z","content":"Wakeup"}"#)
        lines.append(#"{"step_index":99,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-03T10:36:01Z","content":""}"#)
        try lines.joined(separator: "\n").write(to: transcriptURL, atomically: true, encoding: .utf8)

        let reopened = try #require(AntigravityTranscriptReader.turnSnapshot(at: transcriptURL.path))
        #expect(!reopened.isTurnComplete)
        #expect(reopened.latestReply == nil)
        #expect(reopened.lastTurnStartAt == AntigravityConversationDiscovery.parseTimestamp("2026-12-03T10:36:00Z"))
        #expect(reopened.lastUserInputAt == AntigravityConversationDiscovery.parseTimestamp("2026-12-03T10:30:31Z"))
    }

    @Test
    func transcriptReaderFlagsSubagentTranscriptsWithoutUserInput() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("antigravity-subagent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let transcriptURL = dir.appendingPathComponent("transcript.jsonl")
        var lines = [
            #"{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-12-04T08:50:24Z","content":"[Message] timestamp=2026-12-04T08:50:24Z sender=16b82c1d-2b4a-4614-8a26-3dfa08475ccf content=Inspect Actions"}"#,
            #"{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T08:50:25Z","content":""}"#,
        ]
        try lines.joined(separator: "\n").write(to: transcriptURL, atomically: true, encoding: .utf8)

        let subagent = try #require(AntigravityTranscriptReader.turnSnapshot(at: transcriptURL.path))
        #expect(subagent.isSubagentTranscript)
        #expect(subagent.parentConversationID == "16b82c1d-2b4a-4614-8a26-3dfa08475ccf")

        lines.append(#"{"step_index":2,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-04T08:51:55Z","content":"为什么有两个状态"}"#)
        try lines.joined(separator: "\n").write(to: transcriptURL, atomically: true, encoding: .utf8)

        let userTakenOver = try #require(AntigravityTranscriptReader.turnSnapshot(at: transcriptURL.path))
        #expect(!userTakenOver.isSubagentTranscript)
        #expect(userTakenOver.parentConversationID == nil)
    }

    // MARK: - Runtime Context

    @Test
    func runtimeContextSkipsGhosttyLocatorAfterTurnStartAndDefaultsDesktopTerminalApp() {
        var locatorCalls = 0
        let start = AntigravityHookPayload(
            hookEventName: .sessionStart,
            conversationId: "conv-ctx",
            cwd: "/tmp/repo"
        ).withRuntimeContext(
            environment: ["GHOSTTY_RESOURCES_DIR": "/Applications/Ghostty.app/Contents/Resources/ghostty"],
            currentTTYProvider: { "/dev/ttys004" },
            terminalLocatorProvider: { _ in
                locatorCalls += 1
                return ("ghostty-id-1", nil, "agy")
            }
        )
        #expect(locatorCalls == 1)
        #expect(start.terminalApp == "Ghostty")
        #expect(start.terminalSessionID == "ghostty-id-1")

        let postTool = AntigravityHookPayload(
            hookEventName: .postToolUse,
            conversationId: "conv-ctx",
            cwd: "/tmp/repo"
        ).withRuntimeContext(
            environment: ["GHOSTTY_RESOURCES_DIR": "/Applications/Ghostty.app/Contents/Resources/ghostty"],
            currentTTYProvider: { "/dev/ttys004" },
            terminalLocatorProvider: { _ in
                locatorCalls += 1
                return ("wrong-tab", nil, "other")
            }
        )
        #expect(locatorCalls == 1)
        #expect(postTool.terminalSessionID == nil)

        let desktop = AntigravityHookPayload(
            hookEventName: .sessionStart,
            conversationId: "conv-desktop",
            cwd: "/tmp/repo"
        )
        #expect(desktop.defaultJumpTarget.terminalApp == "Antigravity")
    }

    // MARK: - Installer & Manager

    @Test
    func installerWritesManagedEntryAndPreservesUserHooksIdempotently() throws {
        let existingJSON = """
        {
          "lint-checker": {
            "PostToolUse": [
              {
                "matcher": "run_command",
                "hooks": [
                  {
                    "type": "command",
                    "command": "./scripts/lint.sh",
                    "timeout": 10
                  }
                ]
              }
            ]
          }
        }
        """.data(using: .utf8)!

        let first = try AntigravityHookInstaller.installHooksJSON(
            existingData: existingJSON,
            hookCommand: openIslandCommand
        )
        #expect(first.changed)
        #expect(first.managedHooksPresent)

        let installedData = try #require(first.contents)
        #expect(AntigravityHookInstaller.managedHooksPresent(in: installedData, managedCommand: openIslandCommand))

        let root = try #require(try JSONSerialization.jsonObject(with: installedData) as? [String: Any])
        #expect(root["lint-checker"] != nil)
        let openIsland = try #require(root[AntigravityHookInstaller.managedHookKey] as? [String: Any])
        #expect(Set(openIsland.keys) == Set(AntigravityHookInstaller.requiredEventNames))

        let second = try AntigravityHookInstaller.installHooksJSON(
            existingData: installedData,
            hookCommand: openIslandCommand
        )
        #expect(!second.changed)
        #expect(second.contents == installedData)

        let uninstalled = try AntigravityHookInstaller.uninstallHooksJSON(
            existingData: installedData,
            managedCommand: openIslandCommand
        )
        #expect(uninstalled.changed)
        #expect(!uninstalled.managedHooksPresent)
        let afterData = try #require(uninstalled.contents)
        let afterRoot = try #require(try JSONSerialization.jsonObject(with: afterData) as? [String: Any])
        #expect(afterRoot["lint-checker"] != nil)
        #expect(afterRoot[AntigravityHookInstaller.managedHookKey] == nil)
    }

    @Test
    func vibeOnlyAndDisabledHooksDoNotCountAsInstalled() throws {
        let vibeData = try #require(
            try AntigravityHookInstaller.installHooksJSON(hookCommand: vibeCommand).contents
        )
        #expect(!AntigravityHookInstaller.managedHooksPresent(in: vibeData, managedCommand: openIslandCommand))

        let installedData = try #require(
            try AntigravityHookInstaller.installHooksJSON(hookCommand: openIslandCommand).contents
        )
        var root = try #require(try JSONSerialization.jsonObject(with: installedData) as? [String: Any])
        var entry = try #require(root[AntigravityHookInstaller.managedHookKey] as? [String: Any])
        entry["enabled"] = false
        root[AntigravityHookInstaller.managedHookKey] = entry
        let disabledData = try JSONSerialization.data(withJSONObject: root)

        #expect(!AntigravityHookInstaller.managedHooksPresent(in: disabledData, managedCommand: openIslandCommand))
    }

    @Test
    func installationManagerLifecycleRemovesHooksFileWhenOnlyManaged() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("antigravity-manager-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let binaryURL = tempDir.appendingPathComponent("bin/\(ManagedHooksBinary.binaryName)")
        try FileManager.default.createDirectory(at: binaryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: binaryURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binaryURL.path)

        let manager = AntigravityHookInstallationManager(
            configDirectory: tempDir,
            managedHooksBinaryURL: binaryURL
        )

        let installedStatus = try manager.install(hooksBinaryURL: binaryURL)
        #expect(installedStatus.managedHooksPresent)
        #expect(FileManager.default.fileExists(atPath: manager.hooksURL.path))
        #expect(FileManager.default.fileExists(atPath: manager.manifestURL.path))

        let uninstalledStatus = try manager.uninstall()
        #expect(!uninstalledStatus.managedHooksPresent)
        #expect(!FileManager.default.fileExists(atPath: manager.hooksURL.path))
        #expect(!FileManager.default.fileExists(atPath: manager.manifestURL.path))
    }

    // MARK: - BridgeServer End-to-End

    @Test
    func bridgeServerHandlesAntigravityLifecycleAndTranscriptCompletion() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("antigravity-bridge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let transcriptURL = tempDir.appendingPathComponent("transcript.jsonl")
        let transcriptLines = [
            #"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","content":"Fix login"}"#,
            #"{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","content":"Fixed login bug and verified tests."}"#,
        ]
        try transcriptLines.joined(separator: "\n").write(to: transcriptURL, atomically: true, encoding: .utf8)

        let socketURL = BridgeSocketLocation.uniqueTestURL()
        let server = BridgeServer(socketURL: socketURL)
        try server.start()
        defer { server.stop() }

        let client = BridgeCommandClient(socketURL: socketURL)

        let start = AntigravityHookPayload(
            hookEventName: .sessionStart,
            conversationId: "ag-conv-1",
            cwd: tempDir.path,
            transcriptPath: transcriptURL.path,
            modelName: "gemini-4",
            terminalApp: "Antigravity"
        )
        #expect(try client.send(.processAntigravityHook(start)) == .acknowledged)

        let preInvocation = AntigravityHookPayload(
            hookEventName: .preInvocation,
            conversationId: "ag-conv-1",
            cwd: tempDir.path,
            transcriptPath: transcriptURL.path,
            lastUserInput: "<USER_REQUEST>\nFix login\n</USER_REQUEST>",
            terminalApp: "Antigravity"
        )
        #expect(try client.send(.processAntigravityHook(preInvocation)) == .acknowledged)

        let midSession = try #require(server.sessionStateSnapshotForTests().session(id: "ag-conv-1"))
        #expect(midSession.tool == .antigravity)
        #expect(midSession.phase == .running)
        #expect(midSession.latestUserPromptText == "Fix login")

        let postTool = AntigravityHookPayload(
            hookEventName: .postToolUse,
            conversationId: "ag-conv-1",
            cwd: tempDir.path,
            transcriptPath: transcriptURL.path,
            toolCall: AntigravityToolCall(
                id: "t1",
                name: "run_command",
                args: .object(["CommandLine": .string("swift test")])
            ),
            terminalApp: "Antigravity"
        )
        #expect(try client.send(.processAntigravityHook(postTool)) == .acknowledged)
        let afterToolSession = try #require(server.sessionStateSnapshotForTests().session(id: "ag-conv-1"))
        #expect(afterToolSession.phase == .running)
        #expect(afterToolSession.currentToolName == nil)

        let stop = AntigravityHookPayload(
            hookEventName: .stop,
            conversationId: "ag-conv-1",
            cwd: tempDir.path,
            transcriptPath: transcriptURL.path,
            terminationReason: "NO_TOOL_CALL",
            fullyIdle: true,
            terminalApp: "Antigravity"
        )
        #expect(try client.send(.processAntigravityHook(stop)) == .acknowledged)

        let completed = try #require(server.sessionStateSnapshotForTests().session(id: "ag-conv-1"))
        #expect(completed.phase == .completed)
        #expect(completed.completionAssistantMessageText == "Fixed login bug and verified tests.")
        #expect(completed.jumpTarget?.terminalApp == "Antigravity")
    }

    @Test
    func preToolUseReminderSpecClassifiesQuestionBypassAndGatedTools() {
        let askPayload = AntigravityHookPayload(
            hookEventName: .preToolUse,
            conversationId: "ag-spec-1",
            cwd: "/tmp/repo",
            toolCall: AntigravityToolCall(
                id: "q1",
                name: "ask_question",
                args: .object(["questions": .array([])])
            )
        )
        let askSpec = askPayload.preToolUseReminderSpec()
        #expect(askSpec?.delaySeconds == 0)
        #expect(askSpec?.request.requiresTerminalApproval == true)
        #expect(askSpec?.request.toolName == "ask_question")

        let bypassPayload = AntigravityHookPayload(
            hookEventName: .preToolUse,
            conversationId: "ag-spec-2",
            cwd: "/tmp/repo",
            toolCall: AntigravityToolCall(
                id: "c1",
                name: "run_command",
                args: .object([
                    "CommandLine": .string("lsof -p 123"),
                    "BypassSandbox": .boolean(true),
                ])
            )
        )
        let bypassSpec = bypassPayload.preToolUseReminderSpec()
        #expect(bypassSpec?.delaySeconds == AntigravityApprovalReminderDelays.default.bypassSandboxCommand)
        #expect(bypassSpec?.request.requiresTerminalApproval == true)

        let normalCommandPayload = AntigravityHookPayload(
            hookEventName: .preToolUse,
            conversationId: "ag-spec-3",
            cwd: "/tmp/repo",
            toolCall: AntigravityToolCall(
                id: "c2",
                name: "run_command",
                args: .object(["CommandLine": .string("swift test")])
            )
        )
        let normalSpec = normalCommandPayload.preToolUseReminderSpec()
        #expect(normalSpec?.delaySeconds == AntigravityApprovalReminderDelays.default.generalGatedTool)

        let subagentPayload = AntigravityHookPayload(
            hookEventName: .preToolUse,
            conversationId: "ag-spec-4",
            cwd: "/tmp/repo",
            toolCall: AntigravityToolCall(id: "s1", name: "invoke_subagent")
        )
        #expect(subagentPayload.preToolUseReminderSpec() == nil)
    }

    @Test
    func bridgeServerSurfacesAndClearsAntigravityApprovalAndQuestionReminders() async throws {
        let socketURL = BridgeSocketLocation.uniqueTestURL()
        let delays = AntigravityApprovalReminderDelays(
            immediateQuestion: 0,
            bypassSandboxCommand: 0.05,
            generalGatedTool: 0.12
        )
        let server = BridgeServer(
            socketURL: socketURL,
            antigravityApprovalReminderDelays: delays,
            antigravityExecutionPolicyProvider: { _ in AntigravityExecutionPolicy() }
        )
        try server.start()
        defer { server.stop() }

        let client = BridgeCommandClient(socketURL: socketURL)

        let start = AntigravityHookPayload(
            hookEventName: .sessionStart,
            conversationId: "ag-reminder",
            cwd: "/tmp/repo",
            terminalApp: "Antigravity"
        )
        #expect(try client.send(.processAntigravityHook(start)) == .acknowledged)

        // 1. ask_question surfaces immediately without blocking the hook.
        let askPre = AntigravityHookPayload(
            hookEventName: .preToolUse,
            conversationId: "ag-reminder",
            cwd: "/tmp/repo",
            toolCall: AntigravityToolCall(id: "q1", name: "ask_question"),
            terminalApp: "Antigravity"
        )
        #expect(try client.send(.processAntigravityHook(askPre)) == .acknowledged)

        let waitingQuestion = try #require(server.sessionStateSnapshotForTests().session(id: "ag-reminder"))
        #expect(waitingQuestion.phase == .waitingForApproval)
        #expect(waitingQuestion.permissionRequest?.requiresTerminalApproval == true)
        #expect(waitingQuestion.permissionRequest?.toolName == "ask_question")

        // 2. Fast postToolUse clears the reminder back to running.
        let askPost = AntigravityHookPayload(
            hookEventName: .postToolUse,
            conversationId: "ag-reminder",
            cwd: "/tmp/repo",
            toolCall: AntigravityToolCall(id: "q1", name: "ask_question"),
            terminalApp: "Antigravity"
        )
        #expect(try client.send(.processAntigravityHook(askPost)) == .acknowledged)

        let afterQuestion = try #require(server.sessionStateSnapshotForTests().session(id: "ag-reminder"))
        #expect(afterQuestion.phase == .running)
        #expect(afterQuestion.permissionRequest == nil)

        // 3. Fast run_command finishing before delay does not emit a false reminder.
        let fastCmdPre = AntigravityHookPayload(
            hookEventName: .preToolUse,
            conversationId: "ag-reminder",
            cwd: "/tmp/repo",
            toolCall: AntigravityToolCall(
                id: "c-fast",
                name: "run_command",
                args: .object([
                    "CommandLine": .string("git status"),
                    "BypassSandbox": .boolean(true),
                ])
            ),
            terminalApp: "Antigravity"
        )
        #expect(try client.send(.processAntigravityHook(fastCmdPre)) == .acknowledged)
        let fastCmdPost = AntigravityHookPayload(
            hookEventName: .postToolUse,
            conversationId: "ag-reminder",
            cwd: "/tmp/repo",
            toolCall: AntigravityToolCall(id: "c-fast", name: "run_command"),
            terminalApp: "Antigravity"
        )
        #expect(try client.send(.processAntigravityHook(fastCmdPost)) == .acknowledged)
        try await Task.sleep(for: .milliseconds(90))

        let stayedRunning = try #require(server.sessionStateSnapshotForTests().session(id: "ag-reminder"))
        #expect(stayedRunning.phase == .running)
        #expect(stayedRunning.permissionRequest == nil)

        // 4. Stalled BypassSandbox run_command emits a non-blocking host confirmation reminder,
        //    and a subsequent Stop resolves it cleanly into .completed.
        let blockedCmdPre = AntigravityHookPayload(
            hookEventName: .preToolUse,
            conversationId: "ag-reminder",
            cwd: "/tmp/repo",
            toolCall: AntigravityToolCall(
                id: "c-blocked",
                name: "run_command",
                args: .object([
                    "CommandLine": .string("lsof -p 5015"),
                    "BypassSandbox": .boolean(true),
                ])
            ),
            terminalApp: "Antigravity"
        )
        #expect(try client.send(.processAntigravityHook(blockedCmdPre)) == .acknowledged)

        var remindedSession: AgentSession?
        for _ in 0..<20 {
            if let snapshot = server.sessionStateSnapshotForTests().session(id: "ag-reminder"),
               snapshot.phase == .waitingForApproval {
                remindedSession = snapshot
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }

        let waitingApproval = try #require(remindedSession)
        #expect(waitingApproval.phase == .waitingForApproval)
        #expect(waitingApproval.permissionRequest?.requiresTerminalApproval == true)
        #expect(waitingApproval.permissionRequest?.toolName == "run_command")

        let stop = AntigravityHookPayload(
            hookEventName: .stop,
            conversationId: "ag-reminder",
            cwd: "/tmp/repo",
            terminationReason: "USER_CANCELED",
            fullyIdle: true,
            terminalApp: "Antigravity"
        )
        #expect(try client.send(.processAntigravityHook(stop)) == .acknowledged)

        let completed = try #require(server.sessionStateSnapshotForTests().session(id: "ag-reminder"))
        #expect(completed.phase == .completed)
        #expect(completed.permissionRequest == nil)
    }

    @Test
    func turboAndEagerPoliciesSuppressToolRemindersWhileKeepingAskQuestion() throws {
        let fm = FileManager.default
        let configDir = fm.temporaryDirectory.appendingPathComponent("ag-policy-\(UUID().uuidString)", isDirectory: true)
        let projectsDir = configDir.appendingPathComponent("projects", isDirectory: true)
        try fm.createDirectory(at: projectsDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: configDir) }

        let globalConfig = """
        {
          "userSettings": {
            "permissionPreset": "AGENT_PERMISSION_PRESET_TURBO",
            "autoExecutionPolicy": "CASCADE_COMMANDS_AUTO_EXECUTION_EAGER",
            "nonWorkspaceFileAccessPolicy": "AGENT_SETTING_POLICY_ALLOW"
          }
        }
        """
        try globalConfig.write(to: configDir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)

        let overrideProject = """
        {
          "id": "p1",
          "name": "review-repo",
          "projectResources": {
            "resources": [
              { "folderUri": "file:///tmp/review-repo" }
            ]
          },
          "settings": {
            "permissionPreset": "AGENT_PERMISSION_PRESET_REVIEW",
            "autoExecutionPolicy": "CASCADE_COMMANDS_AUTO_EXECUTION_REQUEST_REVIEW",
            "nonWorkspaceFileAccessPolicy": "AGENT_SETTING_POLICY_ASK"
          }
        }
        """
        try overrideProject.write(to: projectsDir.appendingPathComponent("p1.json"), atomically: true, encoding: .utf8)

        let turboPolicy = AntigravityExecutionPolicyReader.policy(
            forWorkingDirectory: "/tmp/turbo-repo",
            configDirectoryURL: configDir
        )
        #expect(turboPolicy.isTurboPreset == true)
        #expect(turboPolicy.autoExecuteCommands == true)
        #expect(turboPolicy.allowNonWorkspaceFiles == true)

        let reviewPolicy = AntigravityExecutionPolicyReader.policy(
            forWorkingDirectory: "/tmp/review-repo/sub",
            configDirectoryURL: configDir
        )
        #expect(reviewPolicy.isTurboPreset == false)
        #expect(reviewPolicy.autoExecuteCommands == false)
        #expect(reviewPolicy.allowNonWorkspaceFiles == false)

        let bypassCmd = AntigravityHookPayload(
            hookEventName: .preToolUse,
            conversationId: "ag-policy-cmd",
            cwd: "/tmp/turbo-repo",
            toolCall: AntigravityToolCall(
                id: "c1",
                name: "run_command",
                args: .object([
                    "CommandLine": .string("swift build"),
                    "BypassSandbox": .boolean(true),
                ])
            )
        )
        #expect(bypassCmd.preToolUseReminderSpec(policy: turboPolicy) == nil)
        #expect(bypassCmd.preToolUseReminderSpec(policy: reviewPolicy) != nil)

        let workspaceRead = AntigravityHookPayload(
            hookEventName: .preToolUse,
            conversationId: "ag-policy-read",
            cwd: "/tmp/review-repo",
            toolCall: AntigravityToolCall(
                id: "r1",
                name: "read_file",
                args: .object(["Path": .string("/tmp/review-repo/Package.swift")])
            )
        )
        #expect(workspaceRead.preToolUseReminderSpec(policy: reviewPolicy) == nil)

        let externalRead = AntigravityHookPayload(
            hookEventName: .preToolUse,
            conversationId: "ag-policy-ext",
            cwd: "/tmp/review-repo",
            toolCall: AntigravityToolCall(
                id: "r2",
                name: "read_file",
                args: .object(["Path": .string("/etc/hosts")])
            )
        )
        #expect(externalRead.preToolUseReminderSpec(policy: reviewPolicy) != nil)
        #expect(externalRead.preToolUseReminderSpec(policy: turboPolicy) == nil)

        let askPayload = AntigravityHookPayload(
            hookEventName: .preToolUse,
            conversationId: "ag-policy-ask",
            cwd: "/tmp/turbo-repo",
            toolCall: AntigravityToolCall(id: "q1", name: "ask_question")
        )
        #expect(askPayload.preToolUseReminderSpec(policy: turboPolicy) != nil)
    }

    @Test
    func bridgeServerSuppressesRunCommandReminderUnderTurboPolicy() async throws {
        let socketURL = BridgeSocketLocation.uniqueTestURL()
        let delays = AntigravityApprovalReminderDelays(
            immediateQuestion: 0,
            bypassSandboxCommand: 0.04,
            generalGatedTool: 0.04
        )
        let server = BridgeServer(
            socketURL: socketURL,
            antigravityApprovalReminderDelays: delays,
            antigravityExecutionPolicyProvider: { _ in
                AntigravityExecutionPolicy(
                    autoExecuteCommands: true,
                    allowNonWorkspaceFiles: true,
                    isTurboPreset: true
                )
            }
        )
        try server.start()
        defer { server.stop() }

        let client = BridgeCommandClient(socketURL: socketURL)
        let start = AntigravityHookPayload(
            hookEventName: .sessionStart,
            conversationId: "ag-turbo",
            cwd: "/tmp/repo",
            terminalApp: "Antigravity"
        )
        #expect(try client.send(.processAntigravityHook(start)) == .acknowledged)

        let slowBypassCmd = AntigravityHookPayload(
            hookEventName: .preToolUse,
            conversationId: "ag-turbo",
            cwd: "/tmp/repo",
            toolCall: AntigravityToolCall(
                id: "c1",
                name: "run_command",
                args: .object([
                    "CommandLine": .string("swift test"),
                    "BypassSandbox": .boolean(true),
                ])
            ),
            terminalApp: "Antigravity"
        )
        #expect(try client.send(.processAntigravityHook(slowBypassCmd)) == .acknowledged)
        try await Task.sleep(for: .milliseconds(90))

        let sessionAfterWait = try #require(server.sessionStateSnapshotForTests().session(id: "ag-turbo"))
        #expect(sessionAfterWait.phase == .running)
        #expect(sessionAfterWait.permissionRequest == nil)

        let askPre = AntigravityHookPayload(
            hookEventName: .preToolUse,
            conversationId: "ag-turbo",
            cwd: "/tmp/repo",
            toolCall: AntigravityToolCall(id: "q1", name: "ask_question"),
            terminalApp: "Antigravity"
        )
        #expect(try client.send(.processAntigravityHook(askPre)) == .acknowledged)

        let waitingAsk = try #require(server.sessionStateSnapshotForTests().session(id: "ag-turbo"))
        #expect(waitingAsk.phase == .waitingForApproval)
        #expect(waitingAsk.permissionRequest?.toolName == "ask_question")
    }
}

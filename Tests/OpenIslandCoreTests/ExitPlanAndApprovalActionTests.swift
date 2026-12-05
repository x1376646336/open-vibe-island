import Dispatch
import Foundation
import Testing
@testable import OpenIslandCore

struct ExitPlanAndApprovalActionTests {
    @Test
    func exitPlanPayloadExtractsMarkdownAndRequestedPermissions() {
        let payload = ClaudeHookPayload(
            cwd: "/tmp/worktree",
            hookEventName: .permissionRequest,
            sessionID: "claude-plan-payload",
            toolName: "ExitPlanMode",
            toolInput: .object([
                "plan": .string("  # Implementation Plan\n- Refactor auth\n- Add tests  "),
                "allowedPrompts": .array([
                    .object([
                        "tool": .string("Bash"),
                        "prompt": .string("run unit tests"),
                    ]),
                    .object([
                        "prompt": .string("read project files"),
                    ]),
                    .string("allow network check"),
                    .object([
                        "tool": .string("   "),
                        "prompt": .string(""),
                    ]),
                ]),
            ])
        )

        #expect(payload.permissionRequestTitle == "Exit plan mode")
        #expect(payload.permissionRequestSummary == "Claude wants to exit plan mode and start implementation.")
        #expect(payload.exitPlanMarkdown == "# Implementation Plan\n- Refactor auth\n- Add tests")
        #expect(payload.toolInputPreview == "# Implementation Plan\n- Refactor auth\n- Add tests")
        #expect(
            payload.exitPlanRequestedPermissions == [
                "Bash: run unit tests",
                "read project files",
                "allow network check",
            ]
        )

        let blankPlanPayload = ClaudeHookPayload(
            cwd: "/tmp/worktree",
            hookEventName: .permissionRequest,
            sessionID: "claude-plan-empty",
            toolName: "ExitPlanMode",
            toolInput: .object(["plan": .string("   \n  ")])
        )
        #expect(blankPlanPayload.exitPlanMarkdown == nil)
    }

    @Test
    func legacyPermissionRequestDecodesWithoutPlanFields() throws {
        let id = UUID()
        let legacyJSON: [String: Any] = [
            "id": id.uuidString,
            "title": "Allow Bash",
            "summary": "Claude wants to run Bash.",
            "affectedPath": "swift test",
            "primaryActionTitle": "Allow Once",
            "secondaryActionTitle": "Deny",
            "toolName": "Bash",
        ]
        let legacyData = try JSONSerialization.data(withJSONObject: legacyJSON)
        let decoded = try JSONDecoder().decode(PermissionRequest.self, from: legacyData)

        #expect(decoded.id == id)
        #expect(decoded.toolName == "Bash")
        #expect(decoded.planPreview == nil)
        #expect(decoded.requestedPermissionsSummary.isEmpty)

        let withPlan = PermissionRequest(
            title: "Exit plan mode",
            summary: "Claude wants to exit plan mode.",
            affectedPath: "/tmp/repo",
            toolName: "ExitPlanMode",
            planPreview: "# Step 1\nUpdate schema",
            requestedPermissionsSummary: ["Bash: run migration"]
        )
        let encoded = try JSONEncoder().encode(withPlan)
        let roundTripped = try JSONDecoder().decode(PermissionRequest.self, from: encoded)
        #expect(roundTripped == withPlan)
    }

    @Test
    func supportsUpdatedPermissionsMatchesClaudeFamilyHookProtocols() {
        let supported: Set<AgentTool> = [
            .claudeCode,
            .qoder,
            .qwenCode,
            .factory,
            .codebuddy,
        ]
        for tool in AgentTool.allCases {
            #expect(tool.supportsUpdatedPermissions == supported.contains(tool))
        }
    }

    @Test
    func exitPlanModeBridgeServerEmitsPlanPreviewAndRoutesFeedbackAndModeUpdates() async throws {
        let socketURL = BridgeSocketLocation.uniqueTestURL()
        let server = BridgeServer(socketURL: socketURL)
        try server.start()
        defer { server.stop() }

        let observer = LocalBridgeClient(socketURL: socketURL)
        let stream = try observer.connect()
        defer { observer.disconnect() }
        try await observer.send(.registerClient(role: .observer))

        var iterator = stream.makeAsyncIterator()

        // 1. ExitPlanMode approved with auto-accept mode update
        let planInput: ClaudeHookJSONValue = .object([
            "plan": .string("# Rollout\n1. Update view\n2. Verify tests"),
            "allowedPrompts": .array([
                .object(["tool": .string("Bash"), "prompt": .string("swift test")]),
            ]),
        ])
        let planPayload1 = ClaudeHookPayload(
            cwd: "/tmp/worktree",
            hookEventName: .permissionRequest,
            sessionID: "claude-plan-1",
            toolName: "ExitPlanMode",
            toolInput: planInput
        )
        async let planResponseTask1 = sendOnGCDThread(.processClaudeHook(planPayload1), socketURL: socketURL)

        let event1 = try await nextMatchingEvent(from: &iterator, maxEvents: 10) { event in
            if case let .permissionRequested(req) = event {
                return req.sessionID == "claude-plan-1"
            }
            return false
        }
        if case let .permissionRequested(payload) = event1 {
            #expect(payload.request.toolName == "ExitPlanMode")
            #expect(payload.request.planPreview == "# Rollout\n1. Update view\n2. Verify tests")
            #expect(payload.request.requestedPermissionsSummary == ["Bash: swift test"])
        } else {
            Issue.record("Expected permissionRequested event for claude-plan-1")
        }

        try await observer.send(
            .resolvePermission(
                sessionID: "claude-plan-1",
                resolution: .allowOnce(updatedPermissions: [.setMode(destination: .session, mode: .auto)])
            )
        )

        let response1 = try await planResponseTask1
        guard case let .some(.claudeHookDirective(.permissionRequest(.allow(updatedInput, updatedPermissions)))) = response1 else {
            Issue.record("Expected allow directive with setMode(.auto)")
            return
        }
        #expect(updatedInput == planInput)
        #expect(updatedPermissions == [.setMode(destination: .session, mode: .auto)])

        // 2. ExitPlanMode denied with inline revision feedback
        let planPayload2 = ClaudeHookPayload(
            cwd: "/tmp/worktree",
            hookEventName: .permissionRequest,
            sessionID: "claude-plan-2",
            toolName: "ExitPlanMode",
            toolInput: planInput
        )
        async let planResponseTask2 = sendOnGCDThread(.processClaudeHook(planPayload2), socketURL: socketURL)

        _ = try await nextMatchingEvent(from: &iterator, maxEvents: 10) { event in
            if case let .permissionRequested(req) = event {
                return req.sessionID == "claude-plan-2"
            }
            return false
        }

        try await observer.send(
            .resolvePermission(
                sessionID: "claude-plan-2",
                resolution: .deny(message: "Split migration into two phases", interrupt: false)
            )
        )

        let response2 = try await planResponseTask2
        guard case let .some(.claudeHookDirective(.permissionRequest(.deny(feedback, interrupt)))) = response2 else {
            Issue.record("Expected deny directive with revision feedback")
            return
        }
        #expect(feedback == "Split migration into two phases")
        #expect(!interrupt)

        // 3. Standard approval denied with interrupt
        let bashPayload = ClaudeHookPayload(
            cwd: "/tmp/worktree",
            hookEventName: .permissionRequest,
            sessionID: "claude-bash-1",
            toolName: "Bash",
            toolInput: .object(["command": .string("rm -rf build")])
        )
        async let bashResponseTask = sendOnGCDThread(.processClaudeHook(bashPayload), socketURL: socketURL)

        _ = try await nextMatchingEvent(from: &iterator, maxEvents: 10) { event in
            if case let .permissionRequested(req) = event {
                return req.sessionID == "claude-bash-1"
            }
            return false
        }

        try await observer.send(
            .resolvePermission(
                sessionID: "claude-bash-1",
                resolution: .deny(message: "Permission denied in Open Island.", interrupt: true)
            )
        )

        let bashResponse = try await bashResponseTask
        guard case let .some(.claudeHookDirective(.permissionRequest(.deny(denyMessage, shouldInterrupt)))) = bashResponse else {
            Issue.record("Expected deny+interrupt directive")
            return
        }
        #expect(denyMessage == "Permission denied in Open Island.")
        #expect(shouldInterrupt)
    }
}

private enum ExitPlanTestError: Error {
    case streamEnded
    case noMatchingEvent
}

private func nextMatchingEvent(
    from iterator: inout AsyncThrowingStream<AgentEvent, Error>.AsyncIterator,
    maxEvents: Int,
    predicate: (AgentEvent) -> Bool
) async throws -> AgentEvent {
    for _ in 0..<maxEvents {
        guard let event = try await iterator.next() else {
            throw ExitPlanTestError.streamEnded
        }
        if predicate(event) {
            return event
        }
    }
    throw ExitPlanTestError.noMatchingEvent
}

private func sendOnGCDThread(
    _ command: BridgeCommand,
    socketURL: URL
) async throws -> BridgeResponse? {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async {
            do {
                let response = try BridgeCommandClient(socketURL: socketURL).send(command)
                continuation.resume(returning: response)
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}

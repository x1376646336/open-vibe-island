import Foundation
import Testing
@testable import OpenIslandApp
import OpenIslandCore

private final class BridgeCommandProbeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var commands: [BridgeCommand] = []

    func record(_ command: BridgeCommand) {
        lock.withLock { commands.append(command) }
    }

    func snapshot() -> [BridgeCommand] {
        lock.withLock { commands }
    }

    func waitUntilCount(_ expectedCount: Int) async {
        for _ in 0..<50 {
            if lock.withLock({ commands.count >= expectedCount }) {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

@MainActor
@Suite(.serialized)
struct ApprovalEnhancementsTests {
    init() {
        UserDefaults.standard.removeObject(forKey: "app.suppressFrontmostNotifications")
        UserDefaults.standard.removeObject(forKey: "app.keepNotchOpenUntilDecision")
    }

    @Test
    func pendingApprovalSessionsFiltersToVisibleWaitingForApprovalWithRequest() {
        let model = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false },
            notificationSoundPlayer: { _, _ in },
            bridgeCommandSender: { _ in }
        )

        var waitingClaude = AgentSession(
            id: "claude-1",
            title: "Claude · auth",
            tool: .claudeCode,
            origin: .live,
            attachmentState: .attached,
            phase: .waitingForApproval,
            summary: "Allow Bash",
            updatedAt: .now,
            permissionRequest: PermissionRequest(
                title: "Allow Bash",
                summary: "Run swift test",
                affectedPath: "swift test",
                toolName: "Bash"
            )
        )
        waitingClaude.isProcessAlive = true

        var waitingWithoutRequest = AgentSession(
            id: "claude-no-req",
            title: "Claude · stale",
            tool: .claudeCode,
            origin: .live,
            attachmentState: .attached,
            phase: .waitingForApproval,
            summary: "No payload",
            updatedAt: .now,
            permissionRequest: nil
        )
        waitingWithoutRequest.isProcessAlive = true

        var runningCodex = AgentSession(
            id: "codex-run",
            title: "Codex · build",
            tool: .codex,
            origin: .live,
            attachmentState: .attached,
            phase: .running,
            summary: "Compiling",
            updatedAt: .now
        )
        runningCodex.isProcessAlive = true

        var terminalOnlyCodex = AgentSession(
            id: "codex-terminal-only",
            title: "Codex · terminal",
            tool: .codex,
            origin: .live,
            attachmentState: .attached,
            phase: .waitingForApproval,
            summary: "Approve in terminal",
            updatedAt: .now,
            permissionRequest: PermissionRequest(
                title: "Approve in terminal",
                summary: "Needs terminal approval",
                affectedPath: "/tmp/repo",
                toolName: "shell",
                requiresTerminalApproval: true
            )
        )
        terminalOnlyCodex.isProcessAlive = true

        model.state = SessionState(sessions: [waitingClaude, waitingWithoutRequest, runningCodex, terminalOnlyCodex])

        #expect(model.pendingApprovalSessions.map(\.id) == ["claude-1"])
    }

    @Test
    func approveAllAndDenyAllResolveEveryPendingApprovalSession() async {
        let probe = BridgeCommandProbeBox()
        let model = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false },
            notificationSoundPlayer: { _, _ in },
            bridgeCommandSender: { command in probe.record(command) }
        )

        let sessions = [
            makePendingApprovalSession(id: "s1", tool: .claudeCode, toolName: "Bash"),
            makePendingApprovalSession(id: "s2", tool: .codex, toolName: "shell"),
        ]
        model.state = SessionState(sessions: sessions)

        #expect(model.pendingApprovalSessions.count == 2)

        model.approveAllPendingPermissions()
        await probe.waitUntilCount(2)

        #expect(model.pendingApprovalSessions.isEmpty)
        #expect(model.state.session(id: "s1")?.phase == .running)
        #expect(model.state.session(id: "s2")?.phase == .running)

        let allowCommands = probe.snapshot()
        #expect(allowCommands.count == 2)
        #expect(allowCommands.contains(.resolvePermission(sessionID: "s1", resolution: .allowOnce())))
        #expect(allowCommands.contains(.resolvePermission(sessionID: "s2", resolution: .allowOnce())))

        // Now verify bulk deny across multiple pending sessions.
        let probeDeny = BridgeCommandProbeBox()
        let modelDeny = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false },
            notificationSoundPlayer: { _, _ in },
            bridgeCommandSender: { command in probeDeny.record(command) }
        )
        modelDeny.state = SessionState(sessions: sessions)
        modelDeny.denyAllPendingPermissions()
        await probeDeny.waitUntilCount(2)

        #expect(modelDeny.pendingApprovalSessions.isEmpty)
        #expect(modelDeny.state.session(id: "s1")?.phase == .completed)
        #expect(modelDeny.state.session(id: "s2")?.phase == .completed)

        let denyCommands = probeDeny.snapshot()
        let expectedDeny = PermissionResolution.deny(message: "Permission denied in Open Island.", interrupt: false)
        #expect(denyCommands.contains(.resolvePermission(sessionID: "s1", resolution: expectedDeny)))
        #expect(denyCommands.contains(.resolvePermission(sessionID: "s2", resolution: expectedDeny)))
    }

    @Test
    func denyWithMessageAndDenyAndInterruptDispatchExactResolutions() async {
        let probe = BridgeCommandProbeBox()
        let model = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false },
            notificationSoundPlayer: { _, _ in },
            bridgeCommandSender: { command in probe.record(command) }
        )

        model.state = SessionState(
            sessions: [
                makePendingApprovalSession(id: "feedback-trimmed", tool: .claudeCode, toolName: "ExitPlanMode"),
                makePendingApprovalSession(id: "feedback-blank", tool: .claudeCode, toolName: "ExitPlanMode"),
                makePendingApprovalSession(id: "interrupt-stop", tool: .claudeCode, toolName: "Bash"),
                makePendingApprovalSession(id: "bypass-plan", tool: .claudeCode, toolName: "ExitPlanMode"),
            ]
        )

        model.approvePermission(for: "feedback-trimmed", action: .denyWithMessage("  Split PR cleanly  "))
        model.approvePermission(for: "feedback-blank", action: .denyWithMessage("   \n  "))
        model.approvePermission(for: "interrupt-stop", action: .denyAndInterrupt)
        model.approvePermission(
            for: "bypass-plan",
            action: .allowWithUpdates([.setMode(destination: .session, mode: .bypassPermissions)])
        )

        await probe.waitUntilCount(4)

        let commands = probe.snapshot()
        #expect(
            commands.contains(
                .resolvePermission(
                    sessionID: "feedback-trimmed",
                    resolution: .deny(message: "Split PR cleanly", interrupt: false)
                )
            )
        )
        #expect(
            commands.contains(
                .resolvePermission(
                    sessionID: "feedback-blank",
                    resolution: .deny(message: "Permission denied in Open Island.", interrupt: false)
                )
            )
        )
        #expect(
            commands.contains(
                .resolvePermission(
                    sessionID: "interrupt-stop",
                    resolution: .deny(message: "Permission denied in Open Island.", interrupt: true)
                )
            )
        )
        #expect(
            commands.contains(
                .resolvePermission(
                    sessionID: "bypass-plan",
                    resolution: .allowOnce(
                        updatedPermissions: [.setMode(destination: .session, mode: .bypassPermissions)]
                    )
                )
            )
        )
    }

    private func makePendingApprovalSession(
        id: String,
        tool: AgentTool,
        toolName: String
    ) -> AgentSession {
        var session = AgentSession(
            id: id,
            title: "\(tool.displayName) · \(id)",
            tool: tool,
            origin: .live,
            attachmentState: .attached,
            phase: .waitingForApproval,
            summary: "Allow \(toolName)",
            updatedAt: .now,
            permissionRequest: PermissionRequest(
                title: "Allow \(toolName)",
                summary: "\(tool.displayName) wants to run \(toolName)",
                affectedPath: "/tmp/repo",
                toolName: toolName
            )
        )
        session.isProcessAlive = true
        return session
    }
}

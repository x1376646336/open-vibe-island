import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import OpenIslandApp
import OpenIslandCore

@MainActor
private final class FakeHotKeyRegistrar: GlobalHotKeyRegistrar {
    var registeredBinding: GlobalShortcutBinding?
    var registerCalls = 0
    var unregisterCalls = 0
    var shouldSucceed = true
    var storedHandler: (@MainActor @Sendable () -> Void)?

    func register(
        binding: GlobalShortcutBinding,
        handler: @escaping @MainActor @Sendable () -> Void
    ) -> Bool {
        registerCalls += 1
        guard shouldSucceed else { return false }
        registeredBinding = binding
        storedHandler = handler
        return true
    }

    func unregister() {
        unregisterCalls += 1
        registeredBinding = nil
        storedHandler = nil
    }
}

private final class CommandProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var commands: [BridgeCommand] = []

    func record(_ command: BridgeCommand) {
        lock.withLock { commands.append(command) }
    }

    func snapshot() -> [BridgeCommand] {
        lock.withLock { commands }
    }

    func waitUntilCount(_ count: Int) async {
        for _ in 0..<50 {
            if lock.withLock({ commands.count >= count }) { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

private final class NotificationSoundBox: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func record() {
        lock.withLock { count += 1 }
    }

    var total: Int {
        lock.withLock { count }
    }
}

@MainActor
@Suite(.serialized)
struct KeyboardAndLabsTests {
    init() {
        [
            "shortcuts.global.enabled",
            "shortcuts.global.binding",
            "shortcuts.panelNavigation.enabled",
            "shortcuts.optionHints.enabled",
            "labs.notifyOnSubagentCompletion",
            "labs.expandSubagentsByDefault",
            "labs.preferAutoModeForPlanApproval",
            "labs.translucentIslandSurface",
            "app.suppressFrontmostNotifications",
        ].forEach(UserDefaults.standard.removeObject(forKey:))
    }

    @Test
    func globalShortcutBindingValidationAndFormatting() throws {
        #expect(GlobalShortcutBinding.defaultToggle.displayString == "⌃⌥Space")
        #expect(GlobalShortcutBinding.presets.count >= 3)

        // Modifier-only, Escape, and unmodified letter keys are rejected.
        #expect(GlobalShortcutBinding.from(keyCode: UInt16(kVK_Command), cocoaModifiers: [.command]) == nil)
        #expect(GlobalShortcutBinding.from(keyCode: UInt16(kVK_Escape), cocoaModifiers: [.control, .option]) == nil)
        #expect(GlobalShortcutBinding.from(keyCode: UInt16(kVK_ANSI_A), cocoaModifiers: []) == nil)
        #expect(GlobalShortcutBinding.from(keyCode: UInt16(kVK_ANSI_A), cocoaModifiers: [.shift]) == nil)

        let captured = try #require(
            GlobalShortcutBinding.from(keyCode: UInt16(kVK_ANSI_I), cocoaModifiers: [.command, .option])
        )
        #expect(captured.displayTokens == ["⌥", "⌘", "I"])

        let encoded = try JSONEncoder().encode(captured)
        let decoded = try JSONDecoder().decode(GlobalShortcutBinding.self, from: encoded)
        #expect(decoded == captured)
    }

    @Test
    func keyboardInterpreterMapsNavigationDigitsReturnAndEditingState() {
        #expect(
            IslandKeyboardInterpreter.interpret(
                IslandKeyboardInput(keyCode: UInt16(kVK_Escape), charactersIgnoringModifiers: "\u{1B}", modifiers: [], isEditingTextInput: false)
            ) == .closePanel
        )
        #expect(
            IslandKeyboardInterpreter.interpret(
                IslandKeyboardInput(keyCode: UInt16(kVK_UpArrow), charactersIgnoringModifiers: nil, modifiers: [], isEditingTextInput: false)
            ) == .moveSelection(-1)
        )
        #expect(
            IslandKeyboardInterpreter.interpret(
                IslandKeyboardInput(keyCode: UInt16(kVK_DownArrow), charactersIgnoringModifiers: nil, modifiers: [], isEditingTextInput: false)
            ) == .moveSelection(1)
        )
        #expect(
            IslandKeyboardInterpreter.interpret(
                IslandKeyboardInput(keyCode: UInt16(kVK_Tab), charactersIgnoringModifiers: "\t", modifiers: [.shift], isEditingTextInput: false)
            ) == .moveSelection(-1)
        )
        #expect(
            IslandKeyboardInterpreter.interpret(
                IslandKeyboardInput(keyCode: UInt16(kVK_Return), charactersIgnoringModifiers: "\r", modifiers: [], isEditingTextInput: false)
            ) == .confirmPrimaryAction
        )
        #expect(
            IslandKeyboardInterpreter.interpret(
                IslandKeyboardInput(keyCode: UInt16(kVK_ANSI_2), charactersIgnoringModifiers: "2", modifiers: [], isEditingTextInput: false)
            ) == .selectOptionNumber(2)
        )
        #expect(
            IslandKeyboardInterpreter.interpret(
                IslandKeyboardInput(keyCode: UInt16(kVK_ANSI_2), charactersIgnoringModifiers: "2", modifiers: [.command], isEditingTextInput: false)
            ) == nil
        )

        // Text editing passes typing keys through, while Esc closes the panel.
        #expect(
            IslandKeyboardInterpreter.interpret(
                IslandKeyboardInput(keyCode: UInt16(kVK_ANSI_1), charactersIgnoringModifiers: "1", modifiers: [], isEditingTextInput: true)
            ) == nil
        )
        #expect(
            IslandKeyboardInterpreter.interpret(
                IslandKeyboardInput(keyCode: UInt16(kVK_Return), charactersIgnoringModifiers: "\r", modifiers: [], isEditingTextInput: true)
            ) == nil
        )
        #expect(
            IslandKeyboardInterpreter.interpret(
                IslandKeyboardInput(keyCode: UInt16(kVK_Escape), charactersIgnoringModifiers: "\u{1B}", modifiers: [], isEditingTextInput: true)
            ) == .closePanel
        )
    }

    @Test
    func appModelGlobalShortcutAndKeyboardWorkflowControlSessions() async {
        let hotKeys = FakeHotKeyRegistrar()
        let probe = CommandProbe()
        let model = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false },
            notificationSoundPlayer: { _, _ in },
            bridgeCommandSender: { command in probe.record(command) },
            globalHotKeyRegistrar: hotKeys
        )

        #expect(hotKeys.registerCalls == 1)
        #expect(hotKeys.registeredBinding == .defaultToggle)
        #expect(model.isGlobalShortcutRegistered)

        var approvalSession = AgentSession(
            id: "s-approval",
            title: "Claude · auth",
            tool: .claudeCode,
            origin: .live,
            attachmentState: .attached,
            phase: .waitingForApproval,
            summary: "Allow Bash",
            updatedAt: .now,
            permissionRequest: PermissionRequest(
                title: "Allow Bash",
                summary: "Claude wants to run Bash",
                affectedPath: "swift test",
                toolName: "Bash"
            )
        )
        approvalSession.isProcessAlive = true

        var questionSession = AgentSession(
            id: "s-question",
            title: "Claude · schema",
            tool: .claudeCode,
            origin: .live,
            attachmentState: .attached,
            phase: .waitingForAnswer,
            summary: "Pick database",
            updatedAt: .now.addingTimeInterval(-5),
            questionPrompt: QuestionPrompt(
                title: "Which engine?",
                options: ["SQLite", "Postgres"]
            )
        )
        questionSession.isProcessAlive = true

        model.state = SessionState(sessions: [approvalSession, questionSession])

        // Trigger global hotkey callback -> opens panel with .shortcut reason.
        hotKeys.storedHandler?()
        #expect(model.notchStatus == .opened)
        #expect(model.notchOpenReason == .shortcut)
        #expect(model.hasUsedKeyboardNavigation)

        // Pressing Option shows keycap hints while opened; releasing hides them.
        model.setOptionKeyPressed(true)
        #expect(model.showsKeycapHintsOverlay)
        model.setOptionKeyPressed(false)
        #expect(!model.showsKeycapHintsOverlay)

        // Cycle selection with Tab / Up.
        model.selectedSessionID = "s-approval"
        _ = model.handlePanelKeyInput(
            IslandKeyboardInput(keyCode: UInt16(kVK_DownArrow), charactersIgnoringModifiers: nil, modifiers: [], isEditingTextInput: false)
        )
        #expect(model.selectedSessionID == "s-question")

        // Digit 2 + Return while focused on questionSession emits select & submit events.
        _ = model.handlePanelKeyInput(
            IslandKeyboardInput(keyCode: UInt16(kVK_ANSI_2), charactersIgnoringModifiers: "2", modifiers: [], isEditingTextInput: false)
        )
        #expect(model.latestKeyboardEvent?.sessionID == "s-question")
        #expect(model.latestKeyboardEvent?.kind == .selectQuestionOption(1))

        _ = model.handlePanelKeyInput(
            IslandKeyboardInput(keyCode: UInt16(kVK_Return), charactersIgnoringModifiers: "\r", modifiers: [], isEditingTextInput: false)
        )
        #expect(model.latestKeyboardEvent?.sessionID == "s-question")
        #expect(model.latestKeyboardEvent?.kind == .submitQuestion)

        // Move back up to approvalSession and press Digit 2 (Allow Once).
        _ = model.handlePanelKeyInput(
            IslandKeyboardInput(keyCode: UInt16(kVK_UpArrow), charactersIgnoringModifiers: nil, modifiers: [], isEditingTextInput: false)
        )
        #expect(model.selectedSessionID == "s-approval")

        _ = model.handlePanelKeyInput(
            IslandKeyboardInput(keyCode: UInt16(kVK_ANSI_2), charactersIgnoringModifiers: "2", modifiers: [], isEditingTextInput: false)
        )
        await probe.waitUntilCount(1)
        #expect(probe.snapshot() == [.resolvePermission(sessionID: "s-approval", resolution: .allowOnce())])

        // Disable global shortcut -> unregisters.
        model.globalShortcutEnabled = false
        #expect(hotKeys.unregisterCalls >= 1)
        #expect(!model.isGlobalShortcutRegistered)
    }

    @Test
    func labsPreferAutoModeSubmitsSetModeAutoOnExitPlanReturn() async {
        let hotKeys = FakeHotKeyRegistrar()
        let probe = CommandProbe()
        let model = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false },
            notificationSoundPlayer: { _, _ in },
            bridgeCommandSender: { command in probe.record(command) },
            globalHotKeyRegistrar: hotKeys
        )
        model.preferAutoModeForPlanApproval = true

        var planSession = AgentSession(
            id: "s-plan",
            title: "Claude · refactor",
            tool: .claudeCode,
            origin: .live,
            attachmentState: .attached,
            phase: .waitingForApproval,
            summary: "Exit plan mode",
            updatedAt: .now,
            permissionRequest: PermissionRequest(
                title: "Exit plan mode",
                summary: "Ready to execute",
                affectedPath: "/tmp/repo",
                toolName: "ExitPlanMode",
                planPreview: "# Plan\n- Update router"
            )
        )
        planSession.isProcessAlive = true
        model.state = SessionState(sessions: [planSession])
        model.selectedSessionID = "s-plan"
        model.toggleOverlayFromShortcut()

        let handled = model.handlePanelKeyInput(
            IslandKeyboardInput(keyCode: UInt16(kVK_Return), charactersIgnoringModifiers: "\r", modifiers: [], isEditingTextInput: false)
        )
        #expect(handled)
        await probe.waitUntilCount(1)
        #expect(
            probe.snapshot() == [
                .resolvePermission(
                    sessionID: "s-plan",
                    resolution: .allowOnce(updatedPermissions: [.setMode(destination: .session, mode: .auto)])
                ),
            ]
        )
    }

    @Test
    func labsSubagentCompletionNotificationRespectsDefaultSilenceAndOptIn() async {
        let sounds = NotificationSoundBox()
        let model = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false },
            notificationSoundPlayer: { _, muted in if !muted { sounds.record() } },
            globalHotKeyRegistrar: FakeHotKeyRegistrar()
        )

        var subagent = AgentSession(
            id: "ag-child",
            title: "Subagent",
            tool: .antigravity,
            origin: .live,
            attachmentState: .attached,
            phase: .running,
            summary: "Running",
            updatedAt: .now,
            antigravityMetadata: AntigravitySessionMetadata(parentConversationID: "ag-parent")
        )
        subagent.isProcessAlive = true
        model.state = SessionState(sessions: [subagent])

        #expect(!model.notifyOnSubagentCompletion)
        model.applyTrackedEvent(
            .sessionCompleted(
                SessionCompleted(
                    sessionID: "ag-child",
                    summary: "Finished silently",
                    timestamp: Date().addingTimeInterval(2)
                )
            )
        )
        try? await Task.sleep(for: .milliseconds(80))
        #expect(sounds.total == 0)

        // Reset subagent to running and opt into subagent completion notifications via Labs.
        var runningAgain = subagent
        runningAgain.phase = .running
        model.state = SessionState(sessions: [runningAgain])
        model.notifyOnSubagentCompletion = true

        model.applyTrackedEvent(
            .sessionCompleted(
                SessionCompleted(
                    sessionID: "ag-child",
                    summary: "Notify now",
                    timestamp: Date().addingTimeInterval(4)
                )
            )
        )
        try? await Task.sleep(for: .milliseconds(80))
        #expect(sounds.total == 1)
    }
}

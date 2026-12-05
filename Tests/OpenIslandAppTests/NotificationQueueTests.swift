import Foundation
import Testing
@testable import OpenIslandApp
import OpenIslandCore

private final class SoundEventsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [NotificationSoundEvent] = []

    var events: [NotificationSoundEvent] {
        lock.withLock { storage }
    }

    func append(_ event: NotificationSoundEvent) {
        lock.withLock { storage.append(event) }
    }
}

@MainActor
@Suite(.serialized)
struct NotificationQueueTests {
    init() {
        UserDefaults.standard.removeObject(forKey: "app.suppressFrontmostNotifications")
        UserDefaults.standard.removeObject(forKey: "app.keepNotchOpenUntilDecision")
    }

    private func runningSession(id: String = "session-1", updatedAt: Date = Date(timeIntervalSince1970: 1_000)) -> AgentSession {
        AgentSession(
            id: id,
            title: "Codex · project",
            tool: .codex,
            attachmentState: .attached,
            phase: .running,
            summary: "Working",
            updatedAt: updatedAt
        )
    }

    private func approvalEvent(sessionID: String = "session-1", at timestamp: Date = Date(timeIntervalSince1970: 1_100)) -> AgentEvent {
        .permissionRequested(
            PermissionRequested(
                sessionID: sessionID,
                request: PermissionRequest(
                    title: "Approve",
                    summary: "Allow edit?",
                    affectedPath: "/tmp/file.swift"
                ),
                timestamp: timestamp
            )
        )
    }

    private func completionEvent(
        sessionID: String = "session-1",
        summary: String = "Turn completed.",
        at timestamp: Date
    ) -> AgentEvent {
        .sessionCompleted(
            SessionCompleted(
                sessionID: sessionID,
                summary: summary,
                timestamp: timestamp
            )
        )
    }

    @Test
    func approvalStillOpensWhenTheSessionIsFrontmost() {
        let model = AppModel(isNotificationSessionAlreadyFrontmost: { _ in true })
        model.suppressFrontmostNotifications = true
        model.state = SessionState(sessions: [runningSession()])

        model.applyTrackedEvent(approvalEvent())

        #expect(model.notchStatus == .opened)
        #expect(model.notchOpenReason == .notification)
        #expect(model.islandSurface.sessionID == "session-1")
        #expect(model.state.session(id: "session-1")?.phase == .waitingForApproval)
    }

    @Test
    func completionReminderIsQuietWhenTheSessionIsFrontmost() async {
        let model = AppModel(isNotificationSessionAlreadyFrontmost: { _ in true })
        model.suppressFrontmostNotifications = true
        model.state = SessionState(sessions: [runningSession()])

        model.applyTrackedEvent(completionEvent(at: Date(timeIntervalSince1970: 1_200)))
        await model.finishPendingNotificationWork()

        #expect(model.notchStatus == .closed)
        #expect(model.state.session(id: "session-1")?.phase == .completed)
    }

    @Test
    func completionWaitsUntilTheSessionListCloses() async {
        let model = AppModel(isNotificationSessionAlreadyFrontmost: { _ in false })
        model.suppressFrontmostNotifications = true
        model.state = SessionState(sessions: [runningSession()])
        model.notchOpen(reason: .click)

        model.applyTrackedEvent(completionEvent(at: Date(timeIntervalSince1970: 1_200)))

        #expect(model.notchOpenReason == .click)

        model.notchClose()
        await model.finishPendingNotificationWork()

        #expect(model.notchOpenReason == .notification)
        #expect(model.islandSurface.sessionID == "session-1")
    }

    @Test
    func approvalInterruptsAnOpenSessionList() {
        let model = AppModel(isNotificationSessionAlreadyFrontmost: { _ in true })
        model.suppressFrontmostNotifications = true
        model.state = SessionState(sessions: [runningSession()])
        model.notchOpen(reason: .click)

        model.applyTrackedEvent(approvalEvent())

        #expect(model.notchOpenReason == .notification)
        #expect(model.islandSurface.sessionID == "session-1")
    }

    @Test
    func rolloutCompletionReplaysAfterStartupResolution() {
        let model = AppModel(isNotificationSessionAlreadyFrontmost: { _ in false })
        model.suppressFrontmostNotifications = false
        model.isResolvingInitialLiveSessions = true
        model.state = SessionState(sessions: [runningSession()])

        model.applyTrackedEvent(
            completionEvent(at: Date(timeIntervalSince1970: 1_200)),
            ingress: .rollout
        )

        #expect(model.notchStatus == .closed)

        model.isResolvingInitialLiveSessions = false

        #expect(model.notchOpenReason == .notification)
        #expect(model.islandSurface.sessionID == "session-1")
    }

    @Test
    func staleCompletionRediscoveryDoesNotOpenACard() {
        var session = runningSession(updatedAt: Date(timeIntervalSince1970: 2_000))
        session.phase = .completed
        let model = AppModel(isNotificationSessionAlreadyFrontmost: { _ in false })
        model.state = SessionState(sessions: [session])

        model.applyTrackedEvent(completionEvent(at: Date(timeIntervalSince1970: 1_500)))

        #expect(model.notchStatus == .closed)
    }

    @Test
    func aLaterTurnStillNotifiesAfterAnEarlierCompletion() {
        var session = runningSession(updatedAt: Date(timeIntervalSince1970: 1_000))
        session.phase = .completed
        let model = AppModel(isNotificationSessionAlreadyFrontmost: { _ in false })
        model.suppressFrontmostNotifications = false
        model.state = SessionState(sessions: [session])

        model.applyTrackedEvent(completionEvent(at: Date(timeIntervalSince1970: 2_000)))

        #expect(model.notchOpenReason == .notification)
        #expect(model.state.session(id: "session-1")?.summary == "Turn completed.")
    }

    @Test
    func completionDoesNotEraseAnUnansweredApproval() {
        let model = AppModel(isNotificationSessionAlreadyFrontmost: { _ in false })
        model.state = SessionState(sessions: [runningSession()])
        model.applyTrackedEvent(approvalEvent())

        model.applyTrackedEvent(completionEvent(at: Date(timeIntervalSince1970: 1_300)))

        #expect(model.state.session(id: "session-1")?.phase == .waitingForApproval)
        #expect(model.state.session(id: "session-1")?.permissionRequest != nil)
        #expect(model.notchOpenReason == .notification)
    }

    @Test
    func secondApprovalWaitsUntilTheOpenDecisionCloses() {
        let model = AppModel(isNotificationSessionAlreadyFrontmost: { _ in false })
        model.state = SessionState(sessions: [
            runningSession(id: "first"),
            runningSession(id: "second"),
        ])

        model.applyTrackedEvent(approvalEvent(sessionID: "first"))
        model.applyTrackedEvent(approvalEvent(sessionID: "second"))

        #expect(model.islandSurface.sessionID == "first")
        #expect(model.state.session(id: "second")?.phase == .waitingForApproval)

        model.notchClose()

        #expect(model.islandSurface.sessionID == "second")
        #expect(model.notchOpenReason == .notification)
    }

    @Test
    func queuedApprovalOpensAfterTheCurrentCardCloses() {
        let model = AppModel(isNotificationSessionAlreadyFrontmost: { _ in false })
        model.suppressFrontmostNotifications = false
        model.state = SessionState(sessions: [
            runningSession(id: "done"),
            runningSession(id: "needs-approval"),
        ])

        model.applyTrackedEvent(completionEvent(sessionID: "done", at: Date(timeIntervalSince1970: 1_200)))
        model.notePointerInsideIslandSurface()
        model.applyTrackedEvent(approvalEvent(sessionID: "needs-approval"))

        #expect(model.islandSurface.sessionID == "done")

        model.notchClose()

        #expect(model.islandSurface.sessionID == "needs-approval")
        #expect(model.notchOpenReason == .notification)
    }

    @Test
    func queuedDecisionPlaysWaitingSoundImmediatelyAndDoesNotReplayWhenPresented() {
        let played = SoundEventsBox()
        let model = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false },
            notificationSoundPlayer: { event, isMuted in
                if !isMuted { played.append(event) }
            }
        )
        model.state = SessionState(sessions: [
            runningSession(id: "first"),
            runningSession(id: "second"),
        ])

        model.applyTrackedEvent(approvalEvent(sessionID: "first"))
        model.applyTrackedEvent(approvalEvent(sessionID: "second"))

        #expect(model.islandSurface.sessionID == "first")
        #expect(played.events == [.waiting, .waiting])

        model.notchClose()
        #expect(model.islandSurface.sessionID == "second")
        #expect(played.events == [.waiting, .waiting])
    }

    @Test
    func completionWhileSessionListOpenPlaysSoundImmediatelyUnlessFrontmostSuppressed() async {
        let nonFrontmost = SoundEventsBox()
        let model = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false },
            notificationSoundPlayer: { event, isMuted in
                if !isMuted { nonFrontmost.append(event) }
            }
        )
        model.suppressFrontmostNotifications = true
        model.state = SessionState(sessions: [runningSession()])
        model.notchOpen(reason: .click)

        model.applyTrackedEvent(completionEvent(at: Date(timeIntervalSince1970: 1_200)))
        await model.finishPendingNotificationWork()

        #expect(model.notchOpenReason == .click)
        #expect(nonFrontmost.events == [.completed])

        model.notchClose()
        await model.finishPendingNotificationWork()
        #expect(model.notchOpenReason == .notification)
        #expect(nonFrontmost.events == [.completed])

        let frontmost = SoundEventsBox()
        let quietModel = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in true },
            notificationSoundPlayer: { event, isMuted in
                if !isMuted { frontmost.append(event) }
            }
        )
        quietModel.suppressFrontmostNotifications = true
        quietModel.state = SessionState(sessions: [runningSession()])
        quietModel.notchOpen(reason: .click)

        quietModel.applyTrackedEvent(completionEvent(at: Date(timeIntervalSince1970: 1_300)))
        await quietModel.finishPendingNotificationWork()

        #expect(frontmost.events.isEmpty)
        quietModel.notchClose()
        await quietModel.finishPendingNotificationWork()
        #expect(quietModel.notchStatus == .closed)
        #expect(frontmost.events.isEmpty)
    }

    @Test
    func subagentCompletionIsSilentAndGroupedUnderParentSession() async {
        let played = SoundEventsBox()
        let model = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false },
            notificationSoundPlayer: { event, isMuted in
                if !isMuted { played.append(event) }
            }
        )
        model.suppressFrontmostNotifications = false

        var parent = AgentSession(
            id: "ag-parent",
            title: "Antigravity · hexshell",
            tool: .antigravity,
            origin: .live,
            attachmentState: .attached,
            phase: .running,
            summary: "Thinking",
            updatedAt: Date(timeIntervalSince1970: 1_000)
        )
        parent.isProcessAlive = true

        var child = AgentSession(
            id: "ag-child-1",
            title: "Antigravity · hexshell",
            tool: .antigravity,
            origin: .live,
            attachmentState: .attached,
            phase: .running,
            summary: "Generating mockup",
            updatedAt: Date(timeIntervalSince1970: 1_010),
            antigravityMetadata: AntigravitySessionMetadata(parentConversationID: "ag-parent")
        )
        child.isProcessAlive = true

        model.state = SessionState(sessions: [parent, child])

        #expect(model.surfacedSessions.map(\.id) == ["ag-parent"])
        #expect(model.childSubagentSessions(for: "ag-parent").map(\.id) == ["ag-child-1"])

        // Subagent completion must stay silent (no card, no sound).
        model.applyTrackedEvent(completionEvent(sessionID: "ag-child-1", summary: "Mockup done", at: Date(timeIntervalSince1970: 1_020)))
        await model.finishPendingNotificationWork()
        #expect(model.notchStatus == .closed)
        #expect(played.events.isEmpty)
        #expect(model.childSubagentSessions(for: "ag-parent").first?.phase == .completed)

        // Parent completion still notifies and plays sound.
        model.applyTrackedEvent(completionEvent(sessionID: "ag-parent", summary: "All done", at: Date(timeIntervalSince1970: 1_030)))
        await model.finishPendingNotificationWork()
        #expect(model.notchStatus == .opened)
        #expect(model.notchOpenReason == .notification)
        #expect(model.islandSurface.sessionID == "ag-parent")
        #expect(played.events == [.completed])
    }
}

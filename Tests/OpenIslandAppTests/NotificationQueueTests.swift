import Foundation
import Testing
@testable import OpenIslandApp
import OpenIslandCore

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
}

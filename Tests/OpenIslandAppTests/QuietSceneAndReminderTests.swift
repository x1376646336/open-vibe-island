import Foundation
import Testing
@testable import OpenIslandApp
import OpenIslandCore

private final class SoundProbeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(NotificationSoundEvent, Bool)] = []

    var unmutedEvents: [NotificationSoundEvent] {
        lock.withLock { entries.filter { !$0.1 }.map(\.0) }
    }

    func record(_ event: NotificationSoundEvent, muted: Bool) {
        lock.withLock { entries.append((event, muted)) }
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    var value: Bool {
        get { lock.withLock { flag } }
        set { lock.withLock { flag = newValue } }
    }
}

@MainActor
@Suite(.serialized)
struct QuietSceneAndReminderTests {
    init() {
        UserDefaults.standard.removeObject(forKey: "app.suppressFrontmostNotifications")
        UserDefaults.standard.removeObject(forKey: "app.keepNotchOpenUntilDecision")
        UserDefaults.standard.removeObject(forKey: "app.idleSessionCleanupInterval")
        UserDefaults.standard.removeObject(forKey: "app.attentionReminder.delay")
        UserDefaults.standard.removeObject(forKey: "app.attentionReminder.needsResponse")
        UserDefaults.standard.removeObject(forKey: "app.attentionReminder.completedTasks")
        UserDefaults.standard.removeObject(forKey: "overlay.sound.muted")
    }

    @Test
    func quietHoursScheduleHandlesMidnightWrapAroundAndSameDayWindows() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        func date(hour: Int, minute: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: hour, minute: minute))!
        }

        let overnight = SoundQuietHoursSchedule(isEnabled: true, startMinutes: 22 * 60, endMinutes: 8 * 60)
        #expect(overnight.contains(date: date(hour: 23, minute: 30), calendar: calendar))
        #expect(overnight.contains(date: date(hour: 3, minute: 0), calendar: calendar))
        #expect(!overnight.contains(date: date(hour: 12, minute: 0), calendar: calendar))

        let daytime = SoundQuietHoursSchedule(isEnabled: true, startMinutes: 13 * 60, endMinutes: 14 * 60)
        #expect(daytime.contains(date: date(hour: 13, minute: 15), calendar: calendar))
        #expect(!daytime.contains(date: date(hour: 14, minute: 5), calendar: calendar))
    }

    @Test
    func screenLockSilencesPopupUntilUnlockedThenReplaysPendingApproval() async {
        let suiteName = "QuietSceneTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let isLocked = LockedFlag()
        isLocked.value = true

        let monitor = QuietSceneMonitor(
            defaults: defaults,
            observeSystemEvents: false,
            screenLockedProbe: { isLocked.value },
            screenSharingProbe: { false }
        )
        let sounds = SoundProbeBox()
        let model = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false },
            notificationSoundPlayer: { event, muted in sounds.record(event, muted: muted) },
            quietScenes: monitor
        )

        var session = AgentSession(
            id: "s-lock",
            title: "Codex · locktest",
            tool: .codex,
            attachmentState: .attached,
            phase: .running,
            summary: "Working",
            updatedAt: .now
        )
        session.isProcessAlive = true
        model.state = SessionState(sessions: [session])

        model.applyTrackedEvent(
            .permissionRequested(
                PermissionRequested(
                    sessionID: "s-lock",
                    request: PermissionRequest(title: "Approve", summary: "Run cmd?", affectedPath: "ls"),
                    timestamp: .now
                )
            )
        )
        await model.finishPendingNotificationWork()

        // While screen is locked, notch stays closed and unmuted chime does not play.
        #expect(model.notchStatus == .closed)
        #expect(sounds.unmutedEvents.isEmpty)

        // Unlocking resumes and surfaces the still-pending approval card.
        isLocked.value = false
        monitor.setScreenLockedOrAsleepForTesting(false)
        await model.finishPendingNotificationWork()

        #expect(model.notchStatus == .opened)
        #expect(model.islandSurface.sessionID == "s-lock")
        #expect(sounds.unmutedEvents == [.waiting])
    }

    @Test
    func attentionReminderTrackerFiresOnceAfterDelayAndCancelsOnInteraction() {
        var tracker = AttentionReminderTracker()
        let t0 = Date(timeIntervalSince1970: 5_000)

        var waiting = AgentSession(
            id: "s-wait",
            title: "Claude · task",
            tool: .claudeCode,
            attachmentState: .attached,
            phase: .waitingForApproval,
            summary: "Approve",
            updatedAt: t0,
            permissionRequest: PermissionRequest(title: "Approve", summary: "Run?", affectedPath: "git status")
        )
        waiting.isHookManaged = true

        // First observation seeds timer cleanly
        let first = tracker.evaluate(
            sessions: [waiting],
            delay: .twoMinutes,
            includeNeedsResponse: true,
            includeCompletedTasks: false,
            currentlyOpenedSessionID: nil,
            now: t0
        )
        #expect(first.isEmpty)

        // Before 2 minutes elapse -> no reminder
        let early = tracker.evaluate(
            sessions: [waiting],
            delay: .twoMinutes,
            includeNeedsResponse: true,
            includeCompletedTasks: false,
            currentlyOpenedSessionID: nil,
            now: t0.addingTimeInterval(119)
        )
        #expect(early.isEmpty)

        // At 2 minutes -> due once
        let due = tracker.evaluate(
            sessions: [waiting],
            delay: .twoMinutes,
            includeNeedsResponse: true,
            includeCompletedTasks: false,
            currentlyOpenedSessionID: nil,
            now: t0.addingTimeInterval(120)
        )
        #expect(due.count == 1)
        #expect(due[0].sessionID == "s-wait")

        // Next tick does not repeat the same reminder
        let repeated = tracker.evaluate(
            sessions: [waiting],
            delay: .twoMinutes,
            includeNeedsResponse: true,
            includeCompletedTasks: false,
            currentlyOpenedSessionID: nil,
            now: t0.addingTimeInterval(180)
        )
        #expect(repeated.isEmpty)
    }
}

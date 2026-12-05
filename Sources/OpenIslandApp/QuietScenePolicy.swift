import AppKit
import CoreGraphics
import Foundation
import Observation
import OpenIslandCore

/// Daily quiet-hours interval (minutes since midnight, supporting overnight wrap-around).
struct SoundQuietHoursSchedule: Equatable, Sendable {
    var isEnabled: Bool
    var startMinutes: Int
    var endMinutes: Int

    init(isEnabled: Bool = false, startMinutes: Int = 22 * 60, endMinutes: Int = 8 * 60) {
        self.isEnabled = isEnabled
        self.startMinutes = Self.normalizedMinutes(startMinutes)
        self.endMinutes = Self.normalizedMinutes(endMinutes)
    }

    func contains(date: Date, calendar: Calendar = .current) -> Bool {
        guard isEnabled else { return false }
        let components = calendar.dateComponents([.hour, .minute], from: date)
        let minutes = (components.hour ?? 0) * 60 + (components.minute ?? 0)
        if startMinutes == endMinutes {
            return true
        }
        if startMinutes < endMinutes {
            return minutes >= startMinutes && minutes < endMinutes
        }
        // Wraps past midnight (e.g. 22:00 -> 08:00).
        return minutes >= startMinutes || minutes < endMinutes
    }

    static func normalizedMinutes(_ raw: Int) -> Int {
        let mod = raw % (24 * 60)
        return mod >= 0 ? mod : mod + (24 * 60)
    }
}

/// Duration after which unresolved waiting prompts or unread completions nudge again.
enum AttentionReminderDelay: String, CaseIterable, Identifiable, Sendable {
    case off = "off"
    case oneMinute = "1m"
    case twoMinutes = "2m"
    case threeMinutes = "3m"
    case fiveMinutes = "5m"
    case tenMinutes = "10m"
    case thirtyMinutes = "30m"
    case oneHour = "1h"

    var id: String { rawValue }

    var seconds: TimeInterval? {
        switch self {
        case .off:           nil
        case .oneMinute:     60
        case .twoMinutes:    2 * 60
        case .threeMinutes:  3 * 60
        case .fiveMinutes:   5 * 60
        case .tenMinutes:    10 * 60
        case .thirtyMinutes: 30 * 60
        case .oneHour:       60 * 60
        }
    }

    var localizationKey: String {
        switch self {
        case .off:           "settings.attentionReminder.off"
        case .oneMinute:     "settings.attentionReminder.1m"
        case .twoMinutes:    "settings.attentionReminder.2m"
        case .threeMinutes:  "settings.attentionReminder.3m"
        case .fiveMinutes:   "settings.attentionReminder.5m"
        case .tenMinutes:    "settings.attentionReminder.10m"
        case .thirtyMinutes: "settings.attentionReminder.30m"
        case .oneHour:       "settings.attentionReminder.1h"
        }
    }
}

/// Evaluates follow-up reminders without side effects so behavior is easy to unit-test.
struct AttentionReminderTracker: Equatable, Sendable {
    struct Candidate: Equatable, Sendable {
        let sessionID: String
        let identity: String
        let isDecision: Bool
        let firstObservedAt: Date
    }

    struct DueReminder: Equatable, Sendable {
        let sessionID: String
        let identity: String
        let isDecision: Bool
    }

    private(set) var trackedBySessionID: [String: Candidate] = [:]
    private(set) var remindedIdentities: Set<String> = []

    /// Synchronizes tracked candidates against the active surfaced sessions and
    /// returns any sessions whose reminder delay has elapsed cleanly.
    mutating func evaluate(
        sessions: [AgentSession],
        delay: AttentionReminderDelay,
        includeNeedsResponse: Bool,
        includeCompletedTasks: Bool,
        currentlyOpenedSessionID: String?,
        now: Date
    ) -> [DueReminder] {
        guard let delaySeconds = delay.seconds else {
            trackedBySessionID.removeAll()
            return []
        }

        var nextTracked: [String: Candidate] = [:]
        var eligibleIdentities: Set<String> = []
        var due: [DueReminder] = []

        for session in sessions where !session.isDemoSession && !session.isSubagentSession {
            guard let (identity, isDecision) = eligibility(
                for: session,
                includeNeedsResponse: includeNeedsResponse,
                includeCompletedTasks: includeCompletedTasks
            ) else {
                continue
            }

            eligibleIdentities.insert(identity)

            // If the user already has this session open in the notch, mark it seen.
            if currentlyOpenedSessionID == session.id {
                remindedIdentities.insert(identity)
                continue
            }

            if let existing = trackedBySessionID[session.id], existing.identity == identity {
                nextTracked[session.id] = existing
                if !remindedIdentities.contains(identity),
                   now.timeIntervalSince(existing.firstObservedAt) >= delaySeconds {
                    remindedIdentities.insert(identity)
                    due.append(DueReminder(sessionID: session.id, identity: identity, isDecision: isDecision))
                }
            } else {
                let candidate = Candidate(
                    sessionID: session.id,
                    identity: identity,
                    isDecision: isDecision,
                    firstObservedAt: now
                )
                nextTracked[session.id] = candidate
            }
        }

        // Prune reminded identities for turns/prompts that are no longer active.
        remindedIdentities = remindedIdentities.intersection(eligibleIdentities)
        trackedBySessionID = nextTracked
        return due
    }

    mutating func markInteracted(sessionID: String) {
        if let candidate = trackedBySessionID.removeValue(forKey: sessionID) {
            remindedIdentities.insert(candidate.identity)
        }
    }

    private func eligibility(
        for session: AgentSession,
        includeNeedsResponse: Bool,
        includeCompletedTasks: Bool
    ) -> (identity: String, isDecision: Bool)? {
        switch session.phase {
        case .waitingForApproval:
            guard includeNeedsResponse else { return nil }
            let reqID = session.permissionRequest?.id.uuidString ?? "approval"
            return ("\(session.id)|approval|\(reqID)", true)
        case .waitingForAnswer:
            guard includeNeedsResponse else { return nil }
            let qID = session.questionPrompt?.id.uuidString ?? "question"
            return ("\(session.id)|question|\(qID)", true)
        case .completed:
            guard includeCompletedTasks, !session.isSessionEnded else { return nil }
            return ("\(session.id)|completed|\(session.updatedAt.timeIntervalSince1970)", false)
        case .running:
            return nil
        }
    }
}

/// Observes screen lock, display sleep, active screen sharing/capture, and quiet hours.
@MainActor
@Observable
final class QuietSceneMonitor {
    private static let quietOnLockDefaultsKey = "quietScene.screenLockedOrAsleep"
    private static let quietOnShareDefaultsKey = "quietScene.screenSharing"
    private static let quietHoursEnabledDefaultsKey = "sound.quietHours.enabled"
    private static let quietHoursStartDefaultsKey = "sound.quietHours.startMinutes"
    private static let quietHoursEndDefaultsKey = "sound.quietHours.endMinutes"

    var quietWhenScreenLockedOrAsleep: Bool {
        didSet {
            guard hasFinishedInit, quietWhenScreenLockedOrAsleep != oldValue else { return }
            defaults.set(quietWhenScreenLockedOrAsleep, forKey: Self.quietOnLockDefaultsKey)
            onQuietStateChanged?()
        }
    }

    var quietWhenScreenSharing: Bool {
        didSet {
            guard hasFinishedInit, quietWhenScreenSharing != oldValue else { return }
            defaults.set(quietWhenScreenSharing, forKey: Self.quietOnShareDefaultsKey)
            onQuietStateChanged?()
        }
    }

    var quietHoursSchedule: SoundQuietHoursSchedule {
        didSet {
            guard hasFinishedInit, quietHoursSchedule != oldValue else { return }
            defaults.set(quietHoursSchedule.isEnabled, forKey: Self.quietHoursEnabledDefaultsKey)
            defaults.set(quietHoursSchedule.startMinutes, forKey: Self.quietHoursStartDefaultsKey)
            defaults.set(quietHoursSchedule.endMinutes, forKey: Self.quietHoursEndDefaultsKey)
            onQuietStateChanged?()
        }
    }

    private(set) var isScreenLockedOrAsleep = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let screenLockedProbe: @MainActor @Sendable () -> Bool
    @ObservationIgnored private let screenSharingProbe: @MainActor @Sendable () -> Bool
    @ObservationIgnored private var hasFinishedInit = false
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var distributedObservers: [NSObjectProtocol] = []

    @ObservationIgnored var onQuietStateChanged: (() -> Void)?

    init(
        defaults: UserDefaults = .standard,
        observeSystemEvents: Bool = true,
        screenLockedProbe: @escaping @MainActor @Sendable () -> Bool = QuietSceneMonitor.defaultScreenLockedProbe,
        screenSharingProbe: @escaping @MainActor @Sendable () -> Bool = QuietSceneMonitor.defaultScreenSharingProbe
    ) {
        self.defaults = defaults
        self.screenLockedProbe = screenLockedProbe
        self.screenSharingProbe = screenSharingProbe

        defaults.register(defaults: [
            Self.quietOnLockDefaultsKey: true,
            Self.quietOnShareDefaultsKey: true,
            Self.quietHoursEnabledDefaultsKey: false,
            Self.quietHoursStartDefaultsKey: 22 * 60,
            Self.quietHoursEndDefaultsKey: 8 * 60,
        ])

        self.quietWhenScreenLockedOrAsleep = defaults.bool(forKey: Self.quietOnLockDefaultsKey)
        self.quietWhenScreenSharing = defaults.bool(forKey: Self.quietOnShareDefaultsKey)
        self.quietHoursSchedule = SoundQuietHoursSchedule(
            isEnabled: defaults.bool(forKey: Self.quietHoursEnabledDefaultsKey),
            startMinutes: defaults.integer(forKey: Self.quietHoursStartDefaultsKey),
            endMinutes: defaults.integer(forKey: Self.quietHoursEndDefaultsKey)
        )
        self.isScreenLockedOrAsleep = screenLockedProbe()
        self.hasFinishedInit = true

        if observeSystemEvents {
            installObservers()
        }
    }

    isolated deinit {
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        for observer in distributedObservers {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
    }

    /// True when popups/auto-expansion should stay hidden (lock/sleep/screen share).
    var isPopupSilenced: Bool {
        if quietWhenScreenLockedOrAsleep && (isScreenLockedOrAsleep || screenLockedProbe()) {
            return true
        }
        if quietWhenScreenSharing && screenSharingProbe() {
            return true
        }
        return false
    }

    /// True when notification sounds should be muted due to quiet scene or quiet hours.
    func isAudioSilenced(at date: Date = .now) -> Bool {
        isPopupSilenced || quietHoursSchedule.contains(date: date)
    }

    func setScreenLockedOrAsleepForTesting(_ locked: Bool) {
        isScreenLockedOrAsleep = locked
        onQuietStateChanged?()
    }

    private func installObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        let distCenter = DistributedNotificationCenter.default()

        let sleepObserver = wsCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isScreenLockedOrAsleep = true
                self?.onQuietStateChanged?()
            }
        }
        let wakeObserver = wsCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isScreenLockedOrAsleep = self?.screenLockedProbe() ?? false
                self?.onQuietStateChanged?()
            }
        }
        workspaceObservers = [sleepObserver, wakeObserver]

        let lockObserver = distCenter.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isScreenLockedOrAsleep = true
                self?.onQuietStateChanged?()
            }
        }
        let unlockObserver = distCenter.addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isScreenLockedOrAsleep = false
                self?.onQuietStateChanged?()
            }
        }
        distributedObservers = [lockObserver, unlockObserver]
    }

    static func defaultScreenLockedProbe() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              let locked = session["CGSSessionScreenIsLocked"] as? Bool else {
            return false
        }
        return locked
    }

    static func defaultScreenSharingProbe() -> Bool {
        let captureBundleIDs: Set<String> = [
            "com.apple.screencaptureui",
            "com.apple.ScreenSharing",
            "com.apple.ScreenSharingAgent",
        ]
        for app in NSWorkspace.shared.runningApplications {
            if let bundleID = app.bundleIdentifier, captureBundleIDs.contains(bundleID) {
                return true
            }
        }
        return false
    }
}

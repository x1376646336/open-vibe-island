import AppKit
import Foundation
import Observation
import OpenIslandCore
import SwiftUI

extension Notification.Name {
    /// Posted by `AppModel.showOnboarding()` to ask `SettingsView` to
    /// switch to the Setup tab. Lets the empty-state CTAs deliver the
    /// user to the right place without `SettingsView`'s `@State` having
    /// to leak into `AppModel`.
    static let openIslandSelectSetupTab = Notification.Name("openIslandSelectSetupTab")
    static let openIslandSelectUsageTab = Notification.Name("openIslandSelectUsageTab")
}

@MainActor
@Observable
final class AppModel {
    private static let soundMutedDefaultsKey = "overlay.sound.muted"
    private static let showDockIconDefaultsKey = "app.showDockIcon"
    private static let hapticFeedbackEnabledDefaultsKey = "app.hapticFeedbackEnabled"
    /// When true, click-outside does not dismiss the notch while any session
    /// is waiting for approval or an answer (#547). Default on: an unanswered
    /// decision is a blocking prompt and should stay until the user acts.
    private static let keepNotchOpenUntilDecisionDefaultsKey = "app.keepNotchOpenUntilDecision"
    private static let islandRightSlotDefaultsKey = "appearance.island.v6.rightSlot"
    private static let islandCenterLabelDefaultsKey = "appearance.island.v6.centerLabel"
    private static let showCodexUsageDefaultsKey = "app.showCodexUsage"
    private static let completionReplyEnabledDefaultsKey = "feature.completionReply.enabled"
    private static let suppressFrontmostNotificationsDefaultsKey = "app.suppressFrontmostNotifications"
    private static let idleSessionCleanupIntervalDefaultsKey = "app.idleSessionCleanupInterval"
    private static let attentionReminderDelayDefaultsKey = "app.attentionReminder.delay"
    private static let attentionReminderNeedsResponseDefaultsKey = "app.attentionReminder.needsResponse"
    private static let attentionReminderCompletedTasksDefaultsKey = "app.attentionReminder.completedTasks"
    private static let shortcutsGlobalEnabledDefaultsKey = "shortcuts.global.enabled"
    private static let shortcutsGlobalBindingDefaultsKey = "shortcuts.global.binding"
    private static let shortcutsPanelNavEnabledDefaultsKey = "shortcuts.panelNavigation.enabled"
    private static let shortcutsOptionHintsEnabledDefaultsKey = "shortcuts.optionHints.enabled"
    private static let labsNotifySubagentCompletionDefaultsKey = "labs.notifyOnSubagentCompletion"
    private static let labsExpandSubagentsDefaultsKey = "labs.expandSubagentsByDefault"
    private static let labsPreferAutoPlanDefaultsKey = "labs.preferAutoModeForPlanApproval"
    private static let labsTranslucentSurfaceDefaultsKey = "labs.translucentIslandSurface"
    private static let usageWarningThresholdDefaultsKey = "usage.warning.thresholdPercent"
    private static let usageWarningClosedIslandDefaultsKey = "usage.warning.closedIsland"
    private static let showMenuBarUsageDefaultsKey = "app.showMenuBarUsage"
    private static let legacyIslandSessionStateIndicatorDefaultsKey = "appearance.island.v8.stateIndicator"
    private static let legacyIslandSessionGroupDefaultsKey = "appearance.island.v8.sessionGroup"
    private static let legacyIslandSessionSortDefaultsKey = "appearance.island.v8.sessionSort"
    private static let legacyCompletedStaleThresholdDefaultsKey = "appearance.island.v8.completedStaleThreshold"
    private static let appearanceProfileSettingsDefaultsKey = "appearance.island.v8.settingsProfile"

    private static let syntheticClaudeSessionPrefix = "claude-process:"
    private static let liveSessionStalenessWindow: TimeInterval = 15 * 60
    private static let jumpOverlayDismissLeadTime: Duration = .milliseconds(20)
    private static let agentsGridObservedSequenceLimit = 512
    static let hoverOpenDelay: TimeInterval = 0.09

    struct AcceptanceStep: Identifiable {
        let id: String
        let title: String
        let detail: String
        let isComplete: Bool
    }

    let lang = LanguageManager.shared

    var state = SessionState() {
        didSet {
            _cachedSessionBuckets = nil
            pruneAgentsGridObservationTicketsIfNeeded()
            bridgeServer.updateStateSnapshot(state)
            publishClosedIslandIfPhaseChanged()
        }
    }
    @ObservationIgnored private var _cachedSessionBuckets: (primary: [AgentSession], overflow: [AgentSession])?
    @ObservationIgnored private var renderedPhaseSignature = ""
    @ObservationIgnored private var closedIslandRevealTask: Task<Void, Never>?
    @ObservationIgnored private var lastObservedClosedMode: UnifiedBars.Mode?

    /// Monotonic ticket assigned the first time a session ID shows up in the
    /// closed-island's right-slot surfaced set. Drives the grid's display
    /// order: newly-surfaced sessions always land at the end, and a session
    /// that briefly leaves (e.g. attachment flip) keeps its old slot when it
    /// returns. Persists for the process lifetime; session IDs are UUIDs so
    /// accumulation over time is bounded in practice.
    @ObservationIgnored private var _agentsGridObservedSequence: [String: Int] = [:]
    @ObservationIgnored private var _agentsGridNextTicket: Int = 0
    var selectedSessionID: String?
    let hooks = HookInstallationCoordinator()
    let overlay = OverlayUICoordinator()
    let discovery = SessionDiscoveryCoordinator()
    let monitoring = ProcessMonitoringCoordinator()
    let codexAppServer = CodexAppServerCoordinator()
    let updateChecker = UpdateChecker()

    var notchStatus: NotchStatus {
        get { overlay.notchStatus }
        set { overlay.notchStatus = newValue }
    }
    var notchOpenReason: NotchOpenReason? {
        get { overlay.notchOpenReason }
        set { overlay.notchOpenReason = newValue }
    }
    var islandSurface: IslandSurface {
        get { overlay.islandSurface }
        set { overlay.islandSurface = newValue }
    }
    var isOverlayVisible: Bool { overlay.isOverlayVisible }
    var isOverlayCloseTransitionPending: Bool { overlay.isCloseTransitionPending }
    var isCodexSetupBusy: Bool { hooks.isCodexSetupBusy }
    var isClaudeHookSetupBusy: Bool { hooks.isClaudeHookSetupBusy }
    var isClaudeUsageSetupBusy: Bool { hooks.isClaudeUsageSetupBusy }
    var codexHookStatus: CodexHookInstallationStatus? { hooks.codexHookStatus }
    var claudeHookStatus: ClaudeHookInstallationStatus? { hooks.claudeHookStatus }
    var claudeStatusLineStatus: ClaudeStatusLineInstallationStatus? { hooks.claudeStatusLineStatus }
    var claudeUsageSnapshot: ClaudeUsageSnapshot? { hooks.claudeUsageSnapshot }
    var codexUsageSnapshot: CodexUsageSnapshot? { hooks.codexUsageSnapshot }
    var usageAnalyticsSnapshot: UsageAnalyticsSnapshot? { hooks.usageAnalyticsSnapshot }
    var isScanningUsageAnalytics: Bool { hooks.isScanningUsageAnalytics }
    func refreshUsageAnalytics() { hooks.refreshUsageAnalytics() }
    func refreshAllUsage() {
        hooks.refreshClaudeUsageState()
        if showCodexUsage {
            hooks.refreshCodexUsageState()
        }
        hooks.refreshUsageAnalytics()
    }
    var hooksBinaryURL: URL? { hooks.hooksBinaryURL }
    var codexHooksInstalled: Bool { hooks.codexHooksInstalled }
    var claudeHooksInstalled: Bool { hooks.claudeHooksInstalled }
    var qoderHooksInstalled: Bool { hooks.qoderHooksInstalled }
    var qwenCodeHooksInstalled: Bool { hooks.qwenCodeHooksInstalled }
    var factoryHooksInstalled: Bool { hooks.factoryHooksInstalled }
    var codebuddyHooksInstalled: Bool { hooks.codebuddyHooksInstalled }
    var qoderHookStatus: ClaudeHookInstallationStatus? { hooks.qoderHookStatus }
    var qwenCodeHookStatus: ClaudeHookInstallationStatus? { hooks.qwenCodeHookStatus }
    var factoryHookStatus: ClaudeHookInstallationStatus? { hooks.factoryHookStatus }
    var codebuddyHookStatus: ClaudeHookInstallationStatus? { hooks.codebuddyHookStatus }
    var isQoderHookSetupBusy: Bool { hooks.isQoderHookSetupBusy }
    var isQwenCodeHookSetupBusy: Bool { hooks.isQwenCodeHookSetupBusy }
    var isFactoryHookSetupBusy: Bool { hooks.isFactoryHookSetupBusy }
    var isCodebuddyHookSetupBusy: Bool { hooks.isCodebuddyHookSetupBusy }
    var openCodePluginInstalled: Bool { hooks.openCodePluginInstalled }
    var openCodePluginCurrent: Bool { hooks.openCodePluginStatus?.isCurrent == true }
    var claudeUsageInstalled: Bool { hooks.claudeUsageInstalled }
    var claudeHookStatusTitle: String { hooks.claudeHookStatusTitle }
    var claudeHookStatusSummary: String { hooks.claudeHookStatusSummary }
    var claudeUsageStatusTitle: String { hooks.claudeUsageStatusTitle }
    var claudeUsageStatusSummary: String { hooks.claudeUsageStatusSummary }
    var claudeUsageSummaryText: String? { hooks.claudeUsageSummaryText }
    var codexUsageStatusTitle: String { hooks.codexUsageStatusTitle }
    var codexUsageStatusSummary: String { hooks.codexUsageStatusSummary }
    var codexUsageSummaryText: String? { hooks.codexUsageSummaryText }
    var openCodePluginStatus: OpenCodePluginInstallationStatus? { hooks.openCodePluginStatus }
    var isOpenCodeSetupBusy: Bool { hooks.isOpenCodeSetupBusy }
    var openCodePluginStatusTitle: String { hooks.openCodePluginStatusTitle }
    var openCodePluginStatusSummary: String { hooks.openCodePluginStatusSummary }
    var healthReports: [HookHealthReport] { hooks.healthReports }
    var codexUntrustedEvents: [String] { hooks.codexUntrustedEvents }
    var hookWatcherRestoredMessage: String? { hooks.hookWatcherRestoredMessage }
    var rateLimitedHookAgents: [HookHealthReport.Agent] { hooks.rateLimitedHookAgents }
    var cursorHooksInstalled: Bool { hooks.cursorHooksInstalled }
    var isCursorHookSetupBusy: Bool { hooks.isCursorHookSetupBusy }
    var cursorHookStatus: CursorHookInstallationStatus? { hooks.cursorHookStatus }
    var cursorHookStatusTitle: String { hooks.cursorHookStatusTitle }
    var cursorHookStatusSummary: String { hooks.cursorHookStatusSummary }
    var geminiHooksInstalled: Bool { hooks.geminiHooksInstalled }
    var isGeminiHookSetupBusy: Bool { hooks.isGeminiHookSetupBusy }
    var geminiHookStatus: GeminiHookInstallationStatus? { hooks.geminiHookStatus }
    var geminiHookStatusTitle: String { hooks.geminiHookStatusTitle }
    var geminiHookStatusSummary: String { hooks.geminiHookStatusSummary }
    var hermesHooksInstalled: Bool { hooks.hermesHooksInstalled }
    var isHermesHookSetupBusy: Bool { hooks.isHermesHookSetupBusy }
    var hermesHookStatus: HermesHookInstallationStatus? { hooks.hermesHookStatus }
    var hermesHookStatusTitle: String { hooks.hermesHookStatusTitle }
    var hermesHookStatusSummary: String { hooks.hermesHookStatusSummary }
    var antigravityHooksInstalled: Bool { hooks.antigravityHooksInstalled }
    var isAntigravityHookSetupBusy: Bool { hooks.isAntigravityHookSetupBusy }
    var antigravityHookStatus: AntigravityHookInstallationStatus? { hooks.antigravityHookStatus }
    var antigravityHookStatusTitle: String { hooks.antigravityHookStatusTitle }
    var antigravityHookStatusSummary: String { hooks.antigravityHookStatusSummary }
    var kimiHooksInstalled: Bool { hooks.kimiHooksInstalled }
    var isKimiHookSetupBusy: Bool { hooks.isKimiHookSetupBusy }
    var kimiHookStatus: KimiHookInstallationStatus? { hooks.kimiHookStatus }
    var kimiHookStatusTitle: String { hooks.kimiHookStatusTitle }
    var kimiHookStatusSummary: String { hooks.kimiHookStatusSummary }
    var grokHooksInstalled: Bool { hooks.grokHooksInstalled }
    var isGrokHookSetupBusy: Bool { hooks.isGrokHookSetupBusy }
    var grokHookStatus: GrokHookInstallationStatus? { hooks.grokHookStatus }
    var grokHookStatusTitle: String { hooks.grokHookStatusTitle }
    var grokHookStatusSummary: String { hooks.grokHookStatusSummary }
    var zcodeHooksInstalled: Bool { hooks.zcodeHooksInstalled }
    var isZcodeHookSetupBusy: Bool { hooks.isZcodeHookSetupBusy }
    var zcodeHookStatus: ZCodeHookInstallationStatus? { hooks.zcodeHookStatus }
    var piExtensionInstalled: Bool { hooks.piExtensionInstalled }
    var ohMyPiExtensionInstalled: Bool { hooks.ohMyPiExtensionInstalled }
    var isPiSetupBusy: Bool { hooks.isPiSetupBusy }
    var isOhMyPiSetupBusy: Bool { hooks.isOhMyPiSetupBusy }
    var piExtensionStatus: PiExtensionInstallationStatus? { hooks.piExtensionStatus }
    var ohMyPiExtensionStatus: PiExtensionInstallationStatus? { hooks.ohMyPiExtensionStatus }
    var codexHookStatusTitle: String { hooks.codexHookStatusTitle }
    var codexHookStatusSummary: String { hooks.codexHookStatusSummary }

    /// Mirrors `AgentIntentStore.firstLaunchCompleted`. Onboarding sets this
    /// to true after the user completes (or explicitly skips) the flow;
    /// legacy migration also flips it for users upgrading with existing
    /// hooks.
    var firstLaunchCompleted: Bool {
        get { hooks.intentStore.firstLaunchCompleted }
        set { hooks.intentStore.firstLaunchCompleted = newValue }
    }

    /// True if at least one managed hook is currently present on disk.
    /// Drives the "configure agents" empty-state prompts in the island and
    /// the settings window.
    var hasAnyInstalledAgent: Bool {
        hooks.claudeHooksInstalled
            || hooks.codexHooksInstalled
            || hooks.cursorHooksInstalled
            || hooks.qoderHooksInstalled
            || hooks.qwenCodeHooksInstalled
            || hooks.factoryHooksInstalled
            || hooks.codebuddyHooksInstalled
            || hooks.openCodePluginInstalled
            || hooks.geminiHooksInstalled
            || hooks.kimiHooksInstalled
            || hooks.grokHooksInstalled
            || hooks.zcodeHooksInstalled
            || hooks.hermesHooksInstalled
            || hooks.antigravityHooksInstalled
            || hooks.piExtensionInstalled
            || hooks.ohMyPiExtensionInstalled
    }
    func refreshCodexHookStatus() { hooks.refreshCodexHookStatus() }
    func refreshClaudeHookStatus() { hooks.refreshClaudeHookStatus() }
    func refreshOpenCodePluginStatus() { hooks.refreshOpenCodePluginStatus() }
    func refreshCursorHookStatus() { hooks.refreshCursorHookStatus() }
    func refreshClaudeUsageState() { hooks.refreshClaudeUsageState() }
    func refreshCodexUsageState() { hooks.refreshCodexUsageState() }
    func installCodexHooks() { hooks.installCodexHooks() }
    func uninstallCodexHooks() { hooks.uninstallCodexHooks() }
    func installClaudeHooks() { hooks.installClaudeHooks() }
    func uninstallClaudeHooks() { hooks.uninstallClaudeHooks() }
    func installQoderHooks() { hooks.installQoderHooks() }
    func uninstallQoderHooks() { hooks.uninstallQoderHooks() }
    func installQwenCodeHooks() { hooks.installQwenCodeHooks() }
    func uninstallQwenCodeHooks() { hooks.uninstallQwenCodeHooks() }
    func installFactoryHooks() { hooks.installFactoryHooks() }
    func uninstallFactoryHooks() { hooks.uninstallFactoryHooks() }
    func installCodebuddyHooks() { hooks.installCodebuddyHooks() }
    func uninstallCodebuddyHooks() { hooks.uninstallCodebuddyHooks() }
    func refreshCCForkHookStatuses() { hooks.refreshCCForkHookStatuses() }
    func installOpenCodePlugin() { hooks.installOpenCodePlugin() }
    func uninstallOpenCodePlugin() { hooks.uninstallOpenCodePlugin() }
    func installCursorHooks() { hooks.installCursorHooks() }
    func uninstallCursorHooks() { hooks.uninstallCursorHooks() }
    func refreshGeminiHookStatus() { hooks.refreshGeminiHookStatus() }
    func installGeminiHooks() { hooks.installGeminiHooks() }
    func uninstallGeminiHooks() { hooks.uninstallGeminiHooks() }
    func refreshKimiHookStatus() { hooks.refreshKimiHookStatus() }
    func installKimiHooks() { hooks.installKimiHooks() }
    func uninstallKimiHooks() { hooks.uninstallKimiHooks() }
    func refreshGrokHookStatus() { hooks.refreshGrokHookStatus() }
    func installGrokHooks() { hooks.installGrokHooks() }
    func uninstallGrokHooks() { hooks.uninstallGrokHooks() }
    func refreshZcodeHookStatus() { hooks.refreshZcodeHookStatus() }
    func installZcodeHooks() { hooks.installZcodeHooks() }
    func uninstallZcodeHooks() { hooks.uninstallZcodeHooks() }
    func installHermesHooks() { hooks.installHermesHooks() }
    func uninstallHermesHooks() { hooks.uninstallHermesHooks() }
    func refreshAntigravityHookStatus() { hooks.refreshAntigravityHookStatus() }
    func installAntigravityHooks() { hooks.installAntigravityHooks() }
    func uninstallAntigravityHooks() { hooks.uninstallAntigravityHooks() }
    func refreshPiExtensionStatuses() { hooks.refreshPiExtensionStatuses() }
    func installPiExtension() { hooks.installPiExtension() }
    func uninstallPiExtension() { hooks.uninstallPiExtension() }
    func installOhMyPiExtension() { hooks.installOhMyPiExtension() }
    func uninstallOhMyPiExtension() { hooks.uninstallOhMyPiExtension() }
    func installClaudeUsageBridge() { hooks.installClaudeUsageBridge() }
    func uninstallClaudeUsageBridge() { hooks.uninstallClaudeUsageBridge() }
    func updateClaudeConfigDirectory(to newDirectory: URL?) { hooks.updateClaudeConfigDirectory(to: newDirectory) }
    func primaryConfigDirectory(for agent: MultiConfigAgent) -> URL { hooks.primaryDirectory(for: agent) }
    func customPrimaryConfigDirectory(for agent: MultiConfigAgent) -> URL? { AgentConfigDirectories.customPrimaryDirectory(for: agent) }
    func updatePrimaryConfigDirectory(_ newDirectory: URL?, for agent: MultiConfigAgent) { hooks.updatePrimaryConfigDirectory(newDirectory, for: agent) }
    func extraConfigBranches(for agent: MultiConfigAgent) -> [ExtraConfigBranchStatus] { hooks.extraBranchStatuses[agent] ?? [] }
    func addExtraConfigDirectory(_ directory: URL, for agent: MultiConfigAgent) { hooks.addExtraConfigDirectory(directory, for: agent) }
    func removeExtraConfigDirectory(_ directory: URL, for agent: MultiConfigAgent) { hooks.removeExtraConfigDirectory(directory, for: agent) }
    func installHooksOnExtraBranch(_ directoryURL: URL, for agent: MultiConfigAgent) { hooks.installHooksOnExtraBranch(directoryURL, for: agent) }
    func uninstallHooksFromExtraBranch(_ directoryURL: URL, for agent: MultiConfigAgent) { hooks.uninstallHooksFromExtraBranch(directoryURL, for: agent) }
    func syncHooksToAllExtraBranches(for agent: MultiConfigAgent) { hooks.syncHooksToAllExtraBranches(for: agent) }
    func runHealthChecks() { hooks.runHealthChecks() }
    func repairHooks() {
        Task { @MainActor in
            await hooks.repairHooksIfNeeded()
        }
    }
    func retryRateLimitedHookRepair(for agent: HookHealthReport.Agent) {
        hooks.retryRateLimitedHookRepair(for: agent)
    }
    func dismissHookWatcherNotice() {
        hooks.dismissHookWatcherNotice()
    }
    var isBridgeReady = false
    var lastActionMessage = "Waiting for agent hook events..." {
        didSet {
            guard lastActionMessage != oldValue else {
                return
            }

            harnessRuntimeMonitor?.recordLog(lastActionMessage)
        }
    }
    var isResolvingInitialLiveSessions: Bool {
        get { monitoring.isResolvingInitialLiveSessions }
        set { monitoring.isResolvingInitialLiveSessions = newValue }
    }
    var overlayDisplayOptions: [OverlayDisplayOption] {
        get { overlay.overlayDisplayOptions }
        set { overlay.overlayDisplayOptions = newValue }
    }
    var overlayPlacementDiagnostics: OverlayPlacementDiagnostics? {
        get { overlay.overlayPlacementDiagnostics }
        set { overlay.overlayPlacementDiagnostics = newValue }
    }
    var showDockIcon: Bool = false {
        didSet {
            guard hasFinishedInit, showDockIcon != oldValue else { return }
            UserDefaults.standard.set(showDockIcon, forKey: Self.showDockIconDefaultsKey)
            NSApp.setActivationPolicy(showDockIcon ? .regular : .accessory)
            if !showDockIcon {
                // macOS does not immediately refresh the Dock when switching to
                // .accessory at runtime. Briefly activating another app forces
                // the Dock to drop the icon.
                NSApp.hide(nil)
                DispatchQueue.main.async {
                    NSApp.unhide(nil)
                }
            }
        }
    }
    var hapticFeedbackEnabled: Bool = false {
        didSet {
            guard hasFinishedInit, hapticFeedbackEnabled != oldValue else { return }
            UserDefaults.standard.set(hapticFeedbackEnabled, forKey: Self.hapticFeedbackEnabledDefaultsKey)
        }
    }
    /// Keep the island open until the user acts on a pending approval /
    /// question surface (Settings → General). On by default so a click into
    /// the terminal does not hide a prompt the agent is still waiting on.
    var keepNotchOpenUntilDecision: Bool = true {
        didSet {
            guard hasFinishedInit, keepNotchOpenUntilDecision != oldValue else { return }
            UserDefaults.standard.set(keepNotchOpenUntilDecision, forKey: Self.keepNotchOpenUntilDecisionDefaultsKey)
        }
    }
    var showCodexUsage: Bool = false {
        didSet {
            guard hasFinishedInit, showCodexUsage != oldValue else { return }
            UserDefaults.standard.set(showCodexUsage, forKey: Self.showCodexUsageDefaultsKey)
        }
    }
    var completionReplyEnabled: Bool = false {
        didSet {
            guard hasFinishedInit, completionReplyEnabled != oldValue else { return }
            UserDefaults.standard.set(completionReplyEnabled, forKey: Self.completionReplyEnabledDefaultsKey)
            refreshOverlayPlacementIfVisible()
        }
    }
    var suppressFrontmostNotifications: Bool = true {
        didSet {
            guard hasFinishedInit, suppressFrontmostNotifications != oldValue else { return }
            UserDefaults.standard.set(suppressFrontmostNotifications, forKey: Self.suppressFrontmostNotificationsDefaultsKey)
        }
    }
    var idleSessionCleanupInterval: IdleSessionCleanupInterval = .twoHours {
        didSet {
            guard hasFinishedInit, idleSessionCleanupInterval != oldValue else { return }
            UserDefaults.standard.set(idleSessionCleanupInterval.rawValue, forKey: Self.idleSessionCleanupIntervalDefaultsKey)
            discovery.clearExpiredIdleSessions()
            monitoring.expireConfiguredIdleSessions()
        }
    }
    var attentionReminderDelay: AttentionReminderDelay = .twoMinutes {
        didSet {
            guard hasFinishedInit, attentionReminderDelay != oldValue else { return }
            UserDefaults.standard.set(attentionReminderDelay.rawValue, forKey: Self.attentionReminderDelayDefaultsKey)
        }
    }
    var attentionReminderIncludesNeedsResponse: Bool = true {
        didSet {
            guard hasFinishedInit, attentionReminderIncludesNeedsResponse != oldValue else { return }
            UserDefaults.standard.set(attentionReminderIncludesNeedsResponse, forKey: Self.attentionReminderNeedsResponseDefaultsKey)
        }
    }
    var attentionReminderIncludesCompletedTasks: Bool = false {
        didSet {
            guard hasFinishedInit, attentionReminderIncludesCompletedTasks != oldValue else { return }
            UserDefaults.standard.set(attentionReminderIncludesCompletedTasks, forKey: Self.attentionReminderCompletedTasksDefaultsKey)
        }
    }
    var globalShortcutEnabled: Bool = true {
        didSet {
            guard hasFinishedInit, globalShortcutEnabled != oldValue else { return }
            UserDefaults.standard.set(globalShortcutEnabled, forKey: Self.shortcutsGlobalEnabledDefaultsKey)
            if hasStarted || hasCustomGlobalHotKeyRegistrar {
                syncGlobalShortcutRegistration()
            }
        }
    }
    var globalShortcutBinding: GlobalShortcutBinding = .defaultToggle {
        didSet {
            guard hasFinishedInit, globalShortcutBinding != oldValue else { return }
            if let data = try? JSONEncoder().encode(globalShortcutBinding) {
                UserDefaults.standard.set(data, forKey: Self.shortcutsGlobalBindingDefaultsKey)
            }
            if hasStarted || hasCustomGlobalHotKeyRegistrar {
                syncGlobalShortcutRegistration()
            }
        }
    }
    var keyboardNavigationEnabled: Bool = true {
        didSet {
            guard hasFinishedInit, keyboardNavigationEnabled != oldValue else { return }
            UserDefaults.standard.set(keyboardNavigationEnabled, forKey: Self.shortcutsPanelNavEnabledDefaultsKey)
        }
    }
    var showOptionKeycapHints: Bool = true {
        didSet {
            guard hasFinishedInit, showOptionKeycapHints != oldValue else { return }
            UserDefaults.standard.set(showOptionKeycapHints, forKey: Self.shortcutsOptionHintsEnabledDefaultsKey)
        }
    }
    var notifyOnSubagentCompletion: Bool = false {
        didSet {
            guard hasFinishedInit, notifyOnSubagentCompletion != oldValue else { return }
            UserDefaults.standard.set(notifyOnSubagentCompletion, forKey: Self.labsNotifySubagentCompletionDefaultsKey)
        }
    }
    var expandSubagentsByDefault: Bool = false {
        didSet {
            guard hasFinishedInit, expandSubagentsByDefault != oldValue else { return }
            UserDefaults.standard.set(expandSubagentsByDefault, forKey: Self.labsExpandSubagentsDefaultsKey)
        }
    }
    var preferAutoModeForPlanApproval: Bool = false {
        didSet {
            guard hasFinishedInit, preferAutoModeForPlanApproval != oldValue else { return }
            UserDefaults.standard.set(preferAutoModeForPlanApproval, forKey: Self.labsPreferAutoPlanDefaultsKey)
        }
    }
    var translucentIslandSurface: Bool = false {
        didSet {
            guard hasFinishedInit, translucentIslandSurface != oldValue else { return }
            UserDefaults.standard.set(translucentIslandSurface, forKey: Self.labsTranslucentSurfaceDefaultsKey)
            overlay.revealClosedIslandModelChange()
            refreshOverlayPlacementIfVisible()
        }
    }
    var usageWarningThresholdPercent: Int = 80 {
        didSet {
            guard hasFinishedInit, usageWarningThresholdPercent != oldValue else { return }
            UserDefaults.standard.set(usageWarningThresholdPercent, forKey: Self.usageWarningThresholdDefaultsKey)
            overlay.revealClosedIslandModelChange()
            refreshOverlayPlacementIfVisible()
        }
    }
    var showUsageWarningOnClosedIsland: Bool = true {
        didSet {
            guard hasFinishedInit, showUsageWarningOnClosedIsland != oldValue else { return }
            UserDefaults.standard.set(showUsageWarningOnClosedIsland, forKey: Self.usageWarningClosedIslandDefaultsKey)
            overlay.revealClosedIslandModelChange()
        }
    }
    var showMenuBarUsageItem: Bool = true {
        didSet {
            guard hasFinishedInit, showMenuBarUsageItem != oldValue else { return }
            UserDefaults.standard.set(showMenuBarUsageItem, forKey: Self.showMenuBarUsageDefaultsKey)
        }
    }

    var highestUsagePercentage: Double? {
        UsageQuotaWarningEvaluator.highestPercentage(
            claude: claudeUsageSnapshot,
            codex: codexUsageSnapshot,
            includeCodex: showCodexUsage
        )
    }

    var isUsageWarningTriggered: Bool {
        showUsageWarningOnClosedIsland && UsageQuotaWarningEvaluator.isWarningTriggered(
            highestPercentage: highestUsagePercentage,
            thresholdPercent: usageWarningThresholdPercent
        )
    }

    var menuBarUsageSummaryText: String {
        if let fiveHour = claudeUsageSnapshot?.fiveHour {
            return "\(fiveHour.roundedUsedPercentage)%"
        }
        if showCodexUsage, let firstCodex = codexUsageSnapshot?.windows.first {
            return "\(firstCodex.roundedUsedPercentage)%"
        }
        return ""
    }
    var isOptionKeyPressed: Bool = false
    var hasUsedKeyboardNavigation: Bool = false
    var latestKeyboardEvent: PanelKeyboardEvent?
    var isGlobalShortcutRegistered: Bool = false
    var showsKeycapHintsOverlay: Bool {
        keyboardNavigationEnabled && showOptionKeycapHints && isOptionKeyPressed && notchStatus == .opened
    }
    let quietScenes: QuietSceneMonitor

    var effectiveSoundMuted: Bool {
        isSoundMuted || quietScenes.isAudioSilenced()
    }
    var launchAtLoginEnabled: Bool = false {
        didSet {
            guard !isApplyingLaunchAtLogin, hasFinishedInit, launchAtLoginEnabled != oldValue else { return }
            do {
                try LaunchAtLoginService.shared.setEnabled(launchAtLoginEnabled)
            } catch {
                isApplyingLaunchAtLogin = true
                launchAtLoginEnabled = oldValue
                isApplyingLaunchAtLogin = false
                presentLaunchAtLoginError(error)
            }
        }
    }
    private func presentLaunchAtLoginError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = lang.t("settings.general.launchAtLogin")
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }
    @ObservationIgnored
    private var isApplyingLaunchAtLogin = false
    var isSoundMuted = false {
        didSet {
            guard isSoundMuted != oldValue else {
                return
            }

            UserDefaults.standard.set(isSoundMuted, forKey: Self.soundMutedDefaultsKey)
            lastActionMessage = isSoundMuted
                ? "Island sound notifications muted."
                : "Island sound notifications enabled."
        }
    }
    var selectedSoundName: String = NotificationSoundService.defaultSoundName {
        didSet {
            guard selectedSoundName != oldValue else { return }
            NotificationSoundService.selectedSoundName = selectedSoundName
        }
    }
    var isStartSoundEnabled: Bool = NotificationSoundService.isStartSoundEnabled {
        didSet {
            guard isStartSoundEnabled != oldValue else { return }
            NotificationSoundService.isStartSoundEnabled = isStartSoundEnabled
        }
    }
    var overlayDisplaySelectionID: String {
        get { overlay.overlayDisplaySelectionID }
        set { overlay.overlayDisplaySelectionID = newValue }
    }

    // MARK: - Appearance

    var appearanceSettingsProfile: IslandAppearanceDisplayProfile = .topBar {
        didSet {
            guard appearanceSettingsProfile != oldValue else { return }
            UserDefaults.standard.set(appearanceSettingsProfile.rawValue, forKey: Self.appearanceProfileSettingsDefaultsKey)
        }
    }

    private var notchAppearancePreferences = IslandAppearancePreferences() {
        didSet {
            guard notchAppearancePreferences != oldValue else { return }
            persistAppearancePreferences(notchAppearancePreferences, for: .notch)
            if activeAppearanceProfile == .notch { appearancePreferencesDidChange(oldValue: oldValue, newValue: notchAppearancePreferences) }
        }
    }

    private var topBarAppearancePreferences = IslandAppearancePreferences() {
        didSet {
            guard topBarAppearancePreferences != oldValue else { return }
            persistAppearancePreferences(topBarAppearancePreferences, for: .topBar)
            if activeAppearanceProfile == .topBar { appearancePreferencesDidChange(oldValue: oldValue, newValue: topBarAppearancePreferences) }
        }
    }

    /// Runtime profile selected from current overlay placement. External
    /// displays use the top-bar presentation; built-in notch displays keep
    /// notch-aware geometry and their own persisted appearance choices.
    var activeAppearanceProfile: IslandAppearanceDisplayProfile {
        overlayPlacementDiagnostics?.mode == .notch ? .notch : .topBar
    }

    var islandRightSlot: IslandRightSlot {
        get { appearancePreferences(for: activeAppearanceProfile).rightSlot }
        set { updateAppearancePreferences(for: activeAppearanceProfile) { $0.rightSlot = newValue } }
    }

    var islandCenterLabel: IslandCenterLabel {
        get { appearancePreferences(for: activeAppearanceProfile).centerLabel }
        set { updateAppearancePreferences(for: activeAppearanceProfile) { $0.centerLabel = newValue } }
    }

    var islandUsageDisplay: IslandUsageDisplay {
        get { appearancePreferences(for: activeAppearanceProfile).usageDisplay }
        set { updateAppearancePreferences(for: activeAppearanceProfile) { $0.usageDisplay = newValue } }
    }

    var islandSessionStateIndicator: IslandSessionStateIndicator {
        get { appearancePreferences(for: activeAppearanceProfile).sessionStateIndicator }
        set { updateAppearancePreferences(for: activeAppearanceProfile) { $0.sessionStateIndicator = newValue } }
    }

    var islandSessionGroup: IslandSessionGroup {
        get { appearancePreferences(for: activeAppearanceProfile).sessionGroup }
        set { updateAppearancePreferences(for: activeAppearanceProfile) { $0.sessionGroup = newValue } }
    }

    var islandSessionSort: IslandSessionSort {
        get { appearancePreferences(for: activeAppearanceProfile).sessionSort }
        set { updateAppearancePreferences(for: activeAppearanceProfile) { $0.sessionSort = newValue } }
    }

    var completedStaleThreshold: IslandCompletedStaleThreshold {
        get { appearancePreferences(for: activeAppearanceProfile).completedStaleThreshold }
        set { updateAppearancePreferences(for: activeAppearanceProfile) { $0.completedStaleThreshold = newValue } }
    }

    var islandBackgroundStyle: IslandBackgroundStyle {
        get { appearancePreferences(for: activeAppearanceProfile).background }
        set { updateAppearancePreferences(for: activeAppearanceProfile) { $0.background = newValue } }
    }

    var islandClosedIndicatorStyle: IslandClosedIndicatorStyle {
        get { appearancePreferences(for: activeAppearanceProfile).closedIndicatorStyle }
        set { updateAppearancePreferences(for: activeAppearanceProfile) { $0.closedIndicatorStyle = newValue } }
    }

    var islandClosedWidthOffset: CGFloat {
        CGFloat(appearancePreferences(for: activeAppearanceProfile).closedWidthOffset)
    }

    var islandClosedHeightOffset: CGFloat {
        CGFloat(appearancePreferences(for: activeAppearanceProfile).closedHeightOffset)
    }

    @ObservationIgnored
    var openSettingsWindow: (() -> Void)?

    @ObservationIgnored
    private var hasFinishedInit = false

    func appearancePreferences(for profile: IslandAppearanceDisplayProfile) -> IslandAppearancePreferences {
        switch profile {
        case .notch: notchAppearancePreferences
        case .topBar: topBarAppearancePreferences
        }
    }

    func updateAppearancePreferences(
        for profile: IslandAppearanceDisplayProfile,
        _ update: (inout IslandAppearancePreferences) -> Void
    ) {
        switch profile {
        case .notch:
            update(&notchAppearancePreferences)
        case .topBar:
            update(&topBarAppearancePreferences)
        }
    }

    private func appearancePreferencesDidChange(
        oldValue: IslandAppearancePreferences,
        newValue: IslandAppearancePreferences
    ) {
        if oldValue.sessionGroup != newValue.sessionGroup ||
            oldValue.sessionSort != newValue.sessionSort ||
            oldValue.completedStaleThreshold != newValue.completedStaleThreshold {
            _cachedSessionBuckets = nil
        }
        if oldValue.closedWidthOffset != newValue.closedWidthOffset ||
            oldValue.closedHeightOffset != newValue.closedHeightOffset {
            overlay.refreshOverlayPlacement()
            overlay.revealClosedIslandModelChange()
            return
        }
        refreshOverlayPlacementIfVisible()
    }

    private func persistAppearancePreferences(
        _ preferences: IslandAppearancePreferences,
        for profile: IslandAppearanceDisplayProfile
    ) {
        let defaults = UserDefaults.standard
        defaults.set(preferences.rightSlot.rawValue, forKey: Self.appearanceDefaultsKey(profile, "rightSlot"))
        defaults.set(preferences.centerLabel.rawValue, forKey: Self.appearanceDefaultsKey(profile, "centerLabel"))
        defaults.set(preferences.usageDisplay.rawValue, forKey: Self.appearanceDefaultsKey(profile, "usageDisplay"))
        defaults.set(preferences.sessionStateIndicator.rawValue, forKey: Self.appearanceDefaultsKey(profile, "stateIndicator"))
        defaults.set(preferences.sessionGroup.rawValue, forKey: Self.appearanceDefaultsKey(profile, "sessionGroup"))
        defaults.set(preferences.sessionSort.rawValue, forKey: Self.appearanceDefaultsKey(profile, "sessionSort"))
        defaults.set(preferences.completedStaleThreshold.rawValue, forKey: Self.appearanceDefaultsKey(profile, "completedStaleThreshold"))
        defaults.set(preferences.background.rawValue, forKey: Self.appearanceDefaultsKey(profile, "background"))
        defaults.set(preferences.closedIndicatorStyle.rawValue, forKey: Self.appearanceDefaultsKey(profile, "closedIndicator"))
        defaults.set(preferences.closedWidthOffset, forKey: Self.appearanceDefaultsKey(profile, "closedWidthOffset"))
        defaults.set(preferences.closedHeightOffset, forKey: Self.appearanceDefaultsKey(profile, "closedHeightOffset"))
    }

    // MARK: - Watch Notification

    private static let watchNotificationEnabledKey = "watch.notification.enabled"
    private static let barkConfigurationDefaultsKey = "mobile.bark.configuration"

    var watchNotificationEnabled: Bool = false {
        didSet {
            guard watchNotificationEnabled != oldValue else { return }
            UserDefaults.standard.set(watchNotificationEnabled, forKey: Self.watchNotificationEnabledKey)
            if watchNotificationEnabled {
                startWatchRelay()
            } else {
                stopWatchRelay()
            }
        }
    }

    var barkConfiguration: BarkConfiguration = BarkConfiguration() {
        didSet {
            guard hasFinishedInit, barkConfiguration != oldValue else { return }
            if let data = try? JSONEncoder().encode(barkConfiguration) {
                UserDefaults.standard.set(data, forKey: Self.barkConfigurationDefaultsKey)
            }
        }
    }

    let barkNotifier: BarkPushNotifier
    let localPortMonitor: LocalPortMonitor

    var hostedAppRules: [HostedAppRule] = HostedAppPolicy.defaultRules {
        didSet {
            guard hasFinishedInit, hostedAppRules != oldValue else { return }
            if let data = try? JSONEncoder().encode(hostedAppRules) {
                UserDefaults.standard.set(data, forKey: HostedAppPolicy.defaultsKey)
            }
            syncObserveOnlyHostApps()
        }
    }

    func localPorts(for sessionID: String) -> [LocalListeningPort] {
        localPortMonitor.ports(for: sessionID)
    }

    func openLocalPort(_ port: LocalListeningPort) {
        localPortMonitor.openInBrowser(port)
    }

    @discardableResult
    func stopLocalPort(_ port: LocalListeningPort) -> Bool {
        let stopped = localPortMonitor.stopProcess(port, sessions: state.sessions)
        if stopped {
            lastActionMessage = "Sent SIGTERM to \(port.processName) on localhost:\(port.port)."
        }
        return stopped
    }

    func setHostedAppMode(_ mode: HostedAppHandlingMode, for appID: String) {
        guard let index = hostedAppRules.firstIndex(where: { $0.id == appID }) else { return }
        hostedAppRules[index].mode = mode
    }

    func addHostedAppRule(name: String, mode: HostedAppHandlingMode = .observeOnly) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let newRule = HostedAppRule(appName: trimmed, mode: mode, isBuiltIn: false)
        if let existingIndex = hostedAppRules.firstIndex(where: { $0.id == newRule.id }) {
            hostedAppRules[existingIndex].mode = mode
        } else {
            hostedAppRules.append(newRule)
        }
    }

    func removeHostedAppRule(id: String) {
        hostedAppRules.removeAll { $0.id == id && !$0.isBuiltIn }
    }

    func isObserveOnlyHostedSession(_ session: AgentSession?) -> Bool {
        guard let session else { return false }
        let observeOnlyNames = HostedAppPolicy.observeOnlyAppNames(from: hostedAppRules)
        return HostedAppPolicy.matchedObserveOnlyHostApp(
            explicitHostApp: session.jumpTarget?.terminalApp,
            sessionHostApp: nil,
            observeOnlyNames: observeOnlyNames
        ) != nil
    }

    private static let remoteHostProfilesDefaultsKey = "remote.ssh.hostProfiles"
    private static let remoteSelectedProfileDefaultsKey = "remote.ssh.selectedProfileID"

    var remoteHostProfiles: [RemoteHostProfile] = [] {
        didSet {
            guard hasFinishedInit, remoteHostProfiles != oldValue else { return }
            if let data = try? JSONEncoder().encode(remoteHostProfiles) {
                UserDefaults.standard.set(data, forKey: Self.remoteHostProfilesDefaultsKey)
            }
            if let selected = selectedRemoteHostProfileID,
               !remoteHostProfiles.contains(where: { $0.id == selected }) {
                selectedRemoteHostProfileID = remoteHostProfiles.first?.id
            }
        }
    }

    var selectedRemoteHostProfileID: UUID? {
        didSet {
            guard hasFinishedInit, selectedRemoteHostProfileID != oldValue else { return }
            if let selectedRemoteHostProfileID {
                UserDefaults.standard.set(selectedRemoteHostProfileID.uuidString, forKey: Self.remoteSelectedProfileDefaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.remoteSelectedProfileDefaultsKey)
            }
        }
    }

    var selectedRemoteHostProfile: RemoteHostProfile? {
        guard let selectedRemoteHostProfileID else { return remoteHostProfiles.first }
        return remoteHostProfiles.first { $0.id == selectedRemoteHostProfileID } ?? remoteHostProfiles.first
    }

    func upsertRemoteHostProfile(_ profile: RemoteHostProfile) {
        if let index = remoteHostProfiles.firstIndex(where: { $0.id == profile.id }) {
            remoteHostProfiles[index] = profile
        } else {
            remoteHostProfiles.append(profile)
        }
        selectedRemoteHostProfileID = profile.id
    }

    func deleteRemoteHostProfile(id: UUID) {
        remoteHostProfiles.removeAll { $0.id == id }
        if selectedRemoteHostProfileID == id {
            selectedRemoteHostProfileID = remoteHostProfiles.first?.id
        }
    }

    @discardableResult
    func importRemoteHostsFromSSHConfig(configURL: URL? = nil) -> Int {
        let discovered = configURL.map { SSHConfigHostDiscovery.discoverHosts(configURL: $0) }
            ?? SSHConfigHostDiscovery.discoverHosts()
        var added = 0
        for host in discovered {
            let duplicate = remoteHostProfiles.contains {
                $0.alias == host.alias && $0.host == host.host && $0.port == host.port && $0.user == host.user
            }
            if !duplicate {
                remoteHostProfiles.append(host)
                added += 1
            }
        }
        if selectedRemoteHostProfileID == nil {
            selectedRemoteHostProfileID = remoteHostProfiles.first?.id
        }
        return added
    }

    private func syncObserveOnlyHostApps() {
        bridgeServer.setObserveOnlyHostApps(HostedAppPolicy.observeOnlyAppNames(from: hostedAppRules))
    }

    func sendTestBarkPush() {
        barkNotifier.sendTestPush(configuration: barkConfiguration)
    }

    func generateBarkEncryptionKey() {
        barkConfiguration.encryptionKey = BarkPayloadBuilder.generateAES256Key()
        barkConfiguration.encryptionEnabled = true
    }

    @ObservationIgnored
    private(set) var watchRelay: WatchNotificationRelay?

    /// Current pairing code for display in the settings UI.
    var watchPairingCode: String {
        watchRelay?.endpoint.currentCode() ?? "----"
    }

    /// Number of currently connected iPhone SSE clients.
    var watchConnectedDevices: Int {
        // Placeholder — endpoint doesn't expose count yet
        0
    }

    private func startWatchRelay() {
        guard watchRelay == nil else { return }
        let relay = WatchNotificationRelay()
        setupWatchRelayCallbacks(relay)
        relay.start()
        self.watchRelay = relay
    }

    /// Wire up resolution callbacks so Watch/iPhone actions flow back to the bridge.
    private func setupWatchRelayCallbacks(_ relay: WatchNotificationRelay) {
        relay.onResolvePermission = { [weak self] sessionID, approved in
            Task { @MainActor [weak self] in
                self?.approvePermission(for: sessionID, approved: approved)
            }
        }

        relay.onAnswerQuestion = { [weak self] sessionID, answer in
            Task { @MainActor [weak self] in
                self?.answerQuestion(
                    for: sessionID,
                    answer: QuestionPromptResponse(answer: answer)
                )
            }
        }

        relay.endpoint.activeSessionCountProvider = { [weak self] in
            // Safe to call from any queue — reads a snapshot count.
            guard let self else { return 0 }
            return MainActor.assumeIsolated {
                self.state.sessions.count
            }
        }
    }

    private func stopWatchRelay() {
        watchRelay?.stop()
        watchRelay = nil
    }

    var ignoresPointerExitDuringHarness = false
    var disablesOverlayEventMonitoringDuringHarness = false

    @ObservationIgnored
    private var bridgeTask: Task<Void, Never>?

    @ObservationIgnored
    private var bridgeReconnectTask: Task<Void, Never>?

    @ObservationIgnored
    private var hasStarted = false

    @ObservationIgnored
    private let bridgeServer = BridgeServer()

    @ObservationIgnored
    private var bridgeClient = LocalBridgeClient()

    @ObservationIgnored
    private let terminalJumpAction: @Sendable (JumpTarget) throws -> String

    @ObservationIgnored
    private let isNotificationSessionAlreadyFrontmost: @Sendable (AgentSession) async -> Bool

    @ObservationIgnored
    private let notificationSoundPlayer: @MainActor @Sendable (NotificationSoundEvent, Bool) -> Void

    @ObservationIgnored
    private let bridgeCommandSender: (@Sendable (BridgeCommand) async throws -> Void)?

    @ObservationIgnored
    private let globalHotKeyRegistrar: GlobalHotKeyRegistrar

    @ObservationIgnored
    private let hasCustomGlobalHotKeyRegistrar: Bool


    @ObservationIgnored
    var harnessRuntimeMonitor: HarnessRuntimeMonitor? {
        didSet {
            overlay.harnessRuntimeMonitor = harnessRuntimeMonitor
        }
    }


    @ObservationIgnored
    private var jumpTask: Task<Void, Never>?

    @ObservationIgnored
    private var notificationPresentationTask: Task<Void, Never>?

    @ObservationIgnored
    private var queuedSoundProbeTask: Task<Void, Never>?

    @ObservationIgnored
    private var notificationQueue = IslandNotificationQueue()

    @ObservationIgnored
    private var lastStartSoundPlayedAt: Date?

    @ObservationIgnored
    private var attentionReminderTracker = AttentionReminderTracker()

    @ObservationIgnored
    private var reminderEvaluationTask: Task<Void, Never>?

    private static func appearanceDefaultsKey(_ profile: IslandAppearanceDisplayProfile, _ name: String) -> String {
        "appearance.island.v8.\(profile.rawValue).\(name)"
    }

    private static func loadAppearancePreferences(for profile: IslandAppearanceDisplayProfile) -> IslandAppearancePreferences {
        let defaults = UserDefaults.standard
        return IslandAppearancePreferences(
            closedIndicatorStyle: IslandClosedIndicatorStyle(
                rawValue: defaults.string(forKey: appearanceDefaultsKey(profile, "closedIndicator"))
                    ?? ""
            ) ?? .pixelOx,
            rightSlot: IslandRightSlot(
                rawValue: defaults.string(forKey: appearanceDefaultsKey(profile, "rightSlot"))
                    ?? defaults.string(forKey: islandRightSlotDefaultsKey)
                    ?? ""
            ) ?? .count,
            centerLabel: IslandCenterLabel(
                rawValue: defaults.string(forKey: appearanceDefaultsKey(profile, "centerLabel"))
                    ?? defaults.string(forKey: islandCenterLabelDefaultsKey)
                    ?? ""
            ) ?? .agentAction,
            usageDisplay: IslandUsageDisplay(
                rawValue: defaults.string(forKey: appearanceDefaultsKey(profile, "usageDisplay"))
                    ?? ""
            ) ?? .compact,
            sessionStateIndicator: IslandSessionStateIndicator(
                rawValue: defaults.string(forKey: appearanceDefaultsKey(profile, "stateIndicator"))
                    ?? defaults.string(forKey: legacyIslandSessionStateIndicatorDefaultsKey)
                    ?? ""
            ) ?? .animatedDot,
            sessionGroup: IslandSessionGroup(
                rawValue: defaults.string(forKey: appearanceDefaultsKey(profile, "sessionGroup"))
                    ?? defaults.string(forKey: legacyIslandSessionGroupDefaultsKey)
                    ?? ""
            ) ?? .none,
            sessionSort: IslandSessionSort(
                rawValue: defaults.string(forKey: appearanceDefaultsKey(profile, "sessionSort"))
                    ?? defaults.string(forKey: legacyIslandSessionSortDefaultsKey)
                    ?? ""
            ) ?? .attention,
            completedStaleThreshold: IslandCompletedStaleThreshold(
                rawValue: defaults.string(forKey: appearanceDefaultsKey(profile, "completedStaleThreshold"))
                    ?? defaults.string(forKey: legacyCompletedStaleThresholdDefaultsKey)
                    ?? ""
            ) ?? .fiveMinutes,
            background: IslandBackgroundStyle(
                rawValue: defaults.string(forKey: appearanceDefaultsKey(profile, "background"))
                    ?? ""
            ) ?? .graphite,
            closedWidthOffset: IslandAppearancePreferences.clampedWidthOffset(
                defaults.double(forKey: appearanceDefaultsKey(profile, "closedWidthOffset"))
            ),
            closedHeightOffset: IslandAppearancePreferences.clampedHeightOffset(
                defaults.double(forKey: appearanceDefaultsKey(profile, "closedHeightOffset"))
            )
        )
    }

    init(
        terminalJumpAction: @escaping @Sendable (JumpTarget) throws -> String = { target in
            try TerminalJumpService().jump(to: target)
        },
        isNotificationSessionAlreadyFrontmost: @escaping @Sendable (AgentSession) async -> Bool = { session in
            await ForegroundTerminalSessionProbe().matches(session: session)
        },
        notificationSoundPlayer: @escaping @MainActor @Sendable (NotificationSoundEvent, Bool) -> Void = { event, isMuted in
            NotificationSoundService.playNotification(for: event, isMuted: isMuted)
        },
        quietScenes: QuietSceneMonitor? = nil,
        bridgeCommandSender: (@Sendable (BridgeCommand) async throws -> Void)? = nil,
        globalHotKeyRegistrar: GlobalHotKeyRegistrar? = nil,
        barkNotifier: BarkPushNotifier? = nil,
        localPortMonitor: LocalPortMonitor? = nil
    ) {
        self.terminalJumpAction = terminalJumpAction
        self.isNotificationSessionAlreadyFrontmost = isNotificationSessionAlreadyFrontmost
        self.notificationSoundPlayer = notificationSoundPlayer
        let resolvedQuietScenes = quietScenes ?? QuietSceneMonitor()
        self.quietScenes = resolvedQuietScenes
        self.bridgeCommandSender = bridgeCommandSender
        self.hasCustomGlobalHotKeyRegistrar = (globalHotKeyRegistrar != nil)
        self.globalHotKeyRegistrar = globalHotKeyRegistrar ?? CarbonGlobalHotKeyManager()
        self.barkNotifier = barkNotifier ?? BarkPushNotifier(
            isScreenLockedOrAsleepProvider: { [weak resolvedQuietScenes] in
                resolvedQuietScenes?.isPopupSilenced ?? false
            }
        )
        self.localPortMonitor = localPortMonitor ?? LocalPortMonitor()
        UserDefaults.standard.register(defaults: [
            Self.showDockIconDefaultsKey: true,
            Self.hapticFeedbackEnabledDefaultsKey: false,
            Self.keepNotchOpenUntilDecisionDefaultsKey: true,
            Self.completionReplyEnabledDefaultsKey: false,
            Self.suppressFrontmostNotificationsDefaultsKey: true,
            Self.idleSessionCleanupIntervalDefaultsKey: IdleSessionCleanupInterval.twoHours.rawValue,
            Self.attentionReminderDelayDefaultsKey: AttentionReminderDelay.twoMinutes.rawValue,
            Self.attentionReminderNeedsResponseDefaultsKey: true,
            Self.attentionReminderCompletedTasksDefaultsKey: false,
            Self.shortcutsGlobalEnabledDefaultsKey: true,
            Self.shortcutsPanelNavEnabledDefaultsKey: true,
            Self.shortcutsOptionHintsEnabledDefaultsKey: true,
            Self.labsNotifySubagentCompletionDefaultsKey: false,
            Self.labsExpandSubagentsDefaultsKey: false,
            Self.labsPreferAutoPlanDefaultsKey: false,
            Self.labsTranslucentSurfaceDefaultsKey: false,
            Self.usageWarningThresholdDefaultsKey: 80,
            Self.usageWarningClosedIslandDefaultsKey: true,
            Self.showMenuBarUsageDefaultsKey: true,
        ])
        isSoundMuted = UserDefaults.standard.bool(forKey: Self.soundMutedDefaultsKey)
        NotificationSoundService.applyDefaultThemeMigrationIfNeeded()
        selectedSoundName = NotificationSoundService.selectedSoundName
        isStartSoundEnabled = NotificationSoundService.isStartSoundEnabled
        showDockIcon = UserDefaults.standard.bool(forKey: Self.showDockIconDefaultsKey)
        hapticFeedbackEnabled = UserDefaults.standard.bool(forKey: Self.hapticFeedbackEnabledDefaultsKey)
        keepNotchOpenUntilDecision = UserDefaults.standard.bool(forKey: Self.keepNotchOpenUntilDecisionDefaultsKey)
        suppressFrontmostNotifications = UserDefaults.standard.bool(forKey: Self.suppressFrontmostNotificationsDefaultsKey)
        idleSessionCleanupInterval = IdleSessionCleanupInterval(
            rawValue: UserDefaults.standard.string(forKey: Self.idleSessionCleanupIntervalDefaultsKey) ?? ""
        ) ?? .twoHours
        attentionReminderDelay = AttentionReminderDelay(
            rawValue: UserDefaults.standard.string(forKey: Self.attentionReminderDelayDefaultsKey) ?? ""
        ) ?? .twoMinutes
        attentionReminderIncludesNeedsResponse = UserDefaults.standard.bool(forKey: Self.attentionReminderNeedsResponseDefaultsKey)
        attentionReminderIncludesCompletedTasks = UserDefaults.standard.bool(forKey: Self.attentionReminderCompletedTasksDefaultsKey)
        globalShortcutEnabled = UserDefaults.standard.bool(forKey: Self.shortcutsGlobalEnabledDefaultsKey)
        if let bindingData = UserDefaults.standard.data(forKey: Self.shortcutsGlobalBindingDefaultsKey),
           let decodedBinding = try? JSONDecoder().decode(GlobalShortcutBinding.self, from: bindingData) {
            globalShortcutBinding = decodedBinding
        } else {
            globalShortcutBinding = .defaultToggle
        }
        keyboardNavigationEnabled = UserDefaults.standard.bool(forKey: Self.shortcutsPanelNavEnabledDefaultsKey)
        showOptionKeycapHints = UserDefaults.standard.bool(forKey: Self.shortcutsOptionHintsEnabledDefaultsKey)
        notifyOnSubagentCompletion = UserDefaults.standard.bool(forKey: Self.labsNotifySubagentCompletionDefaultsKey)
        expandSubagentsByDefault = UserDefaults.standard.bool(forKey: Self.labsExpandSubagentsDefaultsKey)
        preferAutoModeForPlanApproval = UserDefaults.standard.bool(forKey: Self.labsPreferAutoPlanDefaultsKey)
        translucentIslandSurface = UserDefaults.standard.bool(forKey: Self.labsTranslucentSurfaceDefaultsKey)
        usageWarningThresholdPercent = UserDefaults.standard.integer(forKey: Self.usageWarningThresholdDefaultsKey)
        showUsageWarningOnClosedIsland = UserDefaults.standard.bool(forKey: Self.usageWarningClosedIslandDefaultsKey)
        showMenuBarUsageItem = UserDefaults.standard.bool(forKey: Self.showMenuBarUsageDefaultsKey)
        if hasCustomGlobalHotKeyRegistrar {
            syncGlobalShortcutRegistration()
        }
        if UserDefaults.standard.object(forKey: Self.showCodexUsageDefaultsKey) != nil {
            showCodexUsage = UserDefaults.standard.bool(forKey: Self.showCodexUsageDefaultsKey)
        } else {
            showCodexUsage = FileManager.default.fileExists(
                atPath: CodexRolloutDiscovery.defaultRootURL.path
            )
        }
        completionReplyEnabled = UserDefaults.standard.bool(forKey: Self.completionReplyEnabledDefaultsKey)
        launchAtLoginEnabled = LaunchAtLoginService.shared.isEnabled
        appearanceSettingsProfile = IslandAppearanceDisplayProfile(
            rawValue: UserDefaults.standard.string(forKey: Self.appearanceProfileSettingsDefaultsKey) ?? ""
        ) ?? .topBar
        notchAppearancePreferences = Self.loadAppearancePreferences(for: .notch)
        topBarAppearancePreferences = Self.loadAppearancePreferences(for: .topBar)
        watchNotificationEnabled = UserDefaults.standard.bool(forKey: Self.watchNotificationEnabledKey)
        if watchNotificationEnabled {
            startWatchRelay()
        }
        if let barkData = UserDefaults.standard.data(forKey: Self.barkConfigurationDefaultsKey),
           let decodedBark = try? JSONDecoder().decode(BarkConfiguration.self, from: barkData) {
            barkConfiguration = decodedBark
        } else {
            barkConfiguration = BarkConfiguration()
        }
        if let hostedData = UserDefaults.standard.data(forKey: HostedAppPolicy.defaultsKey),
           let decodedHosted = try? JSONDecoder().decode([HostedAppRule].self, from: hostedData) {
            hostedAppRules = HostedAppPolicy.mergedWithBuiltIns(decodedHosted)
        } else {
            hostedAppRules = HostedAppPolicy.defaultRules
        }
        if let remoteData = UserDefaults.standard.data(forKey: Self.remoteHostProfilesDefaultsKey),
           let decodedProfiles = try? JSONDecoder().decode([RemoteHostProfile].self, from: remoteData) {
            remoteHostProfiles = decodedProfiles
        }
        if let rawSelectedID = UserDefaults.standard.string(forKey: Self.remoteSelectedProfileDefaultsKey),
           let uuid = UUID(uuidString: rawSelectedID),
           remoteHostProfiles.contains(where: { $0.id == uuid }) {
            selectedRemoteHostProfileID = uuid
        } else {
            selectedRemoteHostProfileID = remoteHostProfiles.first?.id
        }
        syncObserveOnlyHostApps()

        overlay.appModel = self
        overlay.restoreDisplayPreference()
        overlay.startObservingDisplayChanges()
        overlay.onStatusMessage = { [weak self] message in
            self?.lastActionMessage = message
        }
        overlay.activeIslandCardSessionAccessor = { [weak self] in
            self?.activeIslandCardSession
        }
        overlay.isSoundMutedAccessor = { [weak self] in
            self?.effectiveSoundMuted ?? false
        }
        self.quietScenes.onQuietStateChanged = { [weak self] in
            self?.replayQueuedNotifications()
        }
        overlay.ignoresPointerExitAccessor = { [weak self] in
            self?.ignoresPointerExitDuringHarness ?? false
        }

        hooks.onStatusMessage = { [weak self] message in
            self?.lastActionMessage = message
        }

        discovery.syntheticClaudeSessionPrefix = Self.syntheticClaudeSessionPrefix
        discovery.onStatusMessage = { [weak self] message in
            self?.lastActionMessage = message
        }
        discovery.stateAccessor = { [weak self] in self?.state ?? SessionState() }
        discovery.stateUpdater = { [weak self] in self?.state = $0 }
        discovery.onStateChanged = { [weak self] in
            self?.synchronizeSelection()
            self?.refreshOverlayPlacementIfVisible()
        }
        discovery.onAgentEvent = { [weak self] event in
            self?.applyTrackedEvent(
                event,
                updateLastActionMessage: false,
                ingress: .rollout
            )
        }

        discovery.onGrokDesktopEvent = { [weak self] event in
            self?.applyTrackedEvent(
                event,
                updateLastActionMessage: false,
                ingress: .desktopStream
            )
        }

        discovery.grokDesktopWatcher.eventHandler = { [weak self] event in
            Task { @MainActor [weak self] in
                self?.applyTrackedEvent(
                    event,
                    updateLastActionMessage: false,
                    ingress: .desktopStream
                )
            }
        }

        discovery.codexRolloutWatcher.eventHandler = { [weak self] event in
            Task { @MainActor [weak self] in
                self?.applyTrackedEvent(
                    event,
                    updateLastActionMessage: false,
                    ingress: .rollout
                )
            }
        }

        codexAppServer.onEvent = { [weak self] event in
            self?.applyTrackedEvent(event, ingress: .bridge)
        }
        codexAppServer.onStatusMessage = { [weak self] message in
            self?.lastActionMessage = message
        }
        codexAppServer.isSessionTracked = { [weak self] id in
            self?.state.session(id: id) != nil
        }
        codexAppServer.sessionPhase = { [weak self] id in
            self?.state.session(id: id)?.phase
        }
        codexAppServer.shouldSuppressIdleThread = { [weak self] id, updatedAt in
            self?.discovery.isIdleThreadSuppressed(id: id, updatedAt: updatedAt) ?? false
        }

        monitoring.syntheticClaudeSessionPrefix = Self.syntheticClaudeSessionPrefix
        monitoring.stateAccessor = { [weak self] in self?.state ?? SessionState() }
        monitoring.stateUpdater = { [weak self] in self?.state = $0 }
        monitoring.onSessionsReconciled = { [weak self] in
            self?.synchronizeSelection()
            self?.refreshOverlayPlacementIfVisible()
            self?.replayQueuedNotifications()
        }
        monitoring.onInitialLiveResolutionFinished = { [weak self] in
            self?.replayQueuedNotifications()
        }
        monitoring.onPersistenceNeeded = { [weak self] in
            self?.discovery.scheduleCodexSessionPersistence()
            self?.discovery.scheduleClaudeSessionPersistence()
            self?.discovery.scheduleOpenCodeSessionPersistence()
            self?.discovery.scheduleCursorSessionPersistence()
            self?.discovery.schedulePiSessionPersistence()
        }
        monitoring.onCodexAppRunningChanged = { [weak self] isRunning in
            guard let self else { return }
            if isRunning {
                self.codexAppServer.ensureConnected()
            } else {
                self.codexAppServer.disconnect()
            }
        }
        monitoring.onCodexAppMaintenanceTick = { [weak self] in
            self?.codexAppServer.ensureConnected()
            self?.discovery.maintainCodexAppSessionsIfNeeded()
        }
        monitoring.onGrokAppMaintenanceTick = { [weak self] in
            self?.discovery.maintainGrokAppSessionsIfNeeded()
        }
        monitoring.onAntigravityAppMaintenanceTick = { [weak self] isRunning in
            self?.discovery.syncAntigravityStatusMonitor(isAppRunning: isRunning)
            if isRunning {
                self?.discovery.maintainAntigravitySessionsIfNeeded()
            }
        }
        monitoring.idleSessionCleanupIntervalProvider = { [weak self] in
            self?.idleSessionCleanupInterval.seconds
        }
        monitoring.onIdleSessionsExpired = { [weak self] expiredSessions in
            self?.discovery.recordExpiredIdleSessions(expiredSessions)
        }
        discovery.idleSessionCleanupCutoffProvider = { [weak self] in
            guard let seconds = self?.idleSessionCleanupInterval.seconds else { return nil }
            return Date.now.addingTimeInterval(-seconds)
        }
        monitoring.onPeriodicMaintenanceTick = { [weak self] in
            guard let self else { return }
            self.evaluateAttentionReminders()
            self.localPortMonitor.refreshIfNeeded(for: self.state.sessions)
        }
        refreshOverlayDisplayConfiguration()
        hasFinishedInit = true
    }

    var sessions: [AgentSession] {
        state.sessions
    }

    /// Visible child subagent sessions spawned by `parentSessionID`, ordered
    /// with active/running subagents first, then most recently updated.
    func childSubagentSessions(for parentSessionID: String) -> [AgentSession] {
        state.sessions
            .filter { session in
                session.parentSubagentSessionID == parentSessionID && session.isVisibleInIsland
            }
            .sorted { lhs, rhs in
                if (lhs.phase == .running) != (rhs.phase == .running) {
                    return lhs.phase == .running
                }
                if lhs.phase.requiresAttention != rhs.phase.requiresAttention {
                    return lhs.phase.requiresAttention
                }
                return lhs.updatedAt > rhs.updatedAt
            }
    }

    var allSessions: [AgentSession] {
        state.sessions
    }

    /// Measured by SwiftUI GeometryReader in notification mode. Used by panel controller for sizing.
    /// Uses a tolerance of 2pt to avoid infinite layout loops caused by floating-point jitter
    /// in GeometryReader measurements across consecutive layout passes.
    var measuredNotificationContentHeight: CGFloat = 0 {
        didSet {
            let delta = abs(measuredNotificationContentHeight - oldValue)
            if delta >= 2, measuredNotificationContentHeight > 0 {
                overlay.refreshOverlayPlacementIfVisible()
            }
        }
    }

    var surfacedSessions: [AgentSession] {
        sessionBuckets.primary
    }

    var recentSessions: [AgentSession] {
        sessionBuckets.overflow
    }

    var islandListSessions: [AgentSession] {
        islandSessionSections.flatMap(\.sessions)
    }

    var islandSessionSections: [IslandSessionSection] {
        let sessions = sortIslandSessions(surfacedSessions)
        switch islandSessionGroup {
        case .none:
            return [
                IslandSessionSection(
                    id: "all",
                    title: "island.section.sessions",
                    sessions: sessions
                )
            ]
        case .state:
            return stateGroupedSections(for: sessions)
        case .agent:
            return AgentTool.allCases.compactMap { tool in
                let list = sessions.filter { $0.tool == tool }
                guard !list.isEmpty else { return nil }
                return IslandSessionSection(id: "agent-\(tool.rawValue)", title: tool.displayName, sessions: list)
            }
        case .project:
            let names = Set(sessions.map(projectGroupName(for:))).sorted {
                $0.localizedStandardCompare($1) == .orderedAscending
            }
            return names.compactMap { name in
                let list = sessions.filter { projectGroupName(for: $0) == name }
                guard !list.isEmpty else { return nil }
                return IslandSessionSection(id: "project-\(name)", title: name, sessions: list)
            }
        }
    }

    var recentSessionCount: Int {
        recentSessions.count
    }

    var liveSessionCount: Int {
        surfacedSessions.count
    }

    var liveAttentionCount: Int {
        surfacedSessions.filter { $0.phase.requiresAttention }.count
    }

    var liveRunningCount: Int {
        surfacedSessions.filter { $0.phase == .running }.count
    }

    private func sortIslandSessions(_ sessions: [AgentSession]) -> [AgentSession] {
        switch islandSessionSort {
        case .attention:
            return sessions
        case .lastUpdate:
            return sessions.sorted { lhs, rhs in
                if lhs.islandActivityDate == rhs.islandActivityDate {
                    return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
                }
                return lhs.islandActivityDate > rhs.islandActivityDate
            }
        }
    }

    private func stateGroupedSections(for sessions: [AgentSession]) -> [IslandSessionSection] {
        let definitions: [(id: String, title: String, include: (AgentSession) -> Bool)] = [
            ("approval", "island.section.needsApproval", { $0.phase == .waitingForApproval }),
            ("answer", "island.section.needsAnswer", { $0.phase == .waitingForAnswer }),
            ("running", "island.section.inProgress", { $0.phase == .running }),
            ("done", "island.section.justDone", { [completedStaleThreshold] session in
                session.phase == .completed
                    && !session.isStaleCompletedForIsland(at: .now, threshold: completedStaleThreshold.seconds)
            }),
            ("idle", "island.section.idle", { [completedStaleThreshold] session in
                session.phase == .completed
                    && session.isStaleCompletedForIsland(at: .now, threshold: completedStaleThreshold.seconds)
            }),
        ]

        return definitions.compactMap { definition in
            let list = sessions.filter(definition.include)
            guard !list.isEmpty else { return nil }
            return IslandSessionSection(id: "state-\(definition.id)", title: definition.title, sessions: list)
        }
    }

    private func projectGroupName(for session: AgentSession) -> String {
        if let workspace = session.jumpTarget?.workspaceName.trimmingCharacters(in: .whitespacesAndNewlines),
           !workspace.isEmpty {
            return workspace
        }

        let title = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return session.tool.displayName }

        let pieces = title.split(separator: "·", maxSplits: 1).map {
            String($0).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return pieces.last?.isEmpty == false ? pieces.last! : title
    }

    // MARK: - v6 closed-island derivation

    /// The aggregate UnifiedBars state for the closed island. Waiting beats
    /// running; everything else is idle. Completed sessions are absorbed
    /// directly into idle so the pill never stops on a tick glyph.
    var islandClosedMode: UnifiedBars.Mode {
        let sessions = surfacedSessions
        if sessions.contains(where: { $0.phase.requiresAttention }) { return .waiting }
        if sessions.contains(where: { $0.phase == .running })       { return .running }
        return .idle
    }

    /// The spotlight session powering the center label (if any). Attention
    /// sessions first, then the most recent running one, then whatever's
    /// first.
    var islandClosedSpotlight: AgentSession? {
        surfacedSessions.first(where: { $0.phase.requiresAttention })
            ?? surfacedSessions.first(where: { $0.phase == .running })
            ?? surfacedSessions.first
    }

    /// Text to show in the closed island's center label. Respects the
    /// `islandCenterLabel` user preference.
    func islandClosedLabel() -> String? {
        guard islandCenterLabel != .off,
              let session = islandClosedSpotlight else { return nil }

        switch islandCenterLabel {
        case .off:
            return nil
        case .sessionName:
            let workspace = session.jumpTarget?.workspaceName ?? ""
            if !workspace.isEmpty { return workspace }
            return session.title.isEmpty ? session.tool.displayName : session.title
        case .agentAction:
            let action = session.displayCurrentToolName
            if let action, !action.isEmpty {
                return "\(session.tool.displayName) · \(action)"
            }
            return session.tool.displayName
        }
    }

    /// Right-slot payload derived from the user's `islandRightSlot`
    /// preference and current live state. Returns nil when the preference
    /// is `.none` or there's nothing meaningful to show.
    func islandClosedRightSlotContent() -> IslandRightSlotContent? {
        let sessions = surfacedSessions
        switch islandRightSlot {
        case .none:
            return nil
        case .count:
            let n = sessions.count
            guard n > 0 else { return nil }
            return .count(n)
        case .agents:
            // Display order = order-of-first-observation-in-the-island. A
            // session that later flips visibility (e.g. attachment churn,
            // completed↔running) keeps its existing slot instead of being
            // reshuffled by session.firstSeenAt, which tracks the historical
            // event time and can be older than visible peers. Bulk-observing
            // N sessions at once (e.g. at app launch) breaks the tie by
            // session.firstSeenAt so historical order is preserved.
            stampAgentsGridObservationTickets(for: sessions)
            let ordered = sessions.sorted { a, b in
                let ta = _agentsGridObservedSequence[a.id] ?? .max
                let tb = _agentsGridObservedSequence[b.id] ?? .max
                if ta != tb { return ta < tb }
                return a.id < b.id
            }
            var cells: [AgentGridCell] = []
            if ordered.count <= 9 {
                cells = ordered.map(Self.agentsGridCell(for:))
            } else {
                cells = ordered.prefix(7).map(Self.agentsGridCell(for:))
                cells.append(.overflow(ordered.count - 7))
            }
            return cells.isEmpty ? nil : .agents(cells)
        }
    }

    private func stampAgentsGridObservationTickets(for sessions: [AgentSession]) {
        let newcomers = sessions.filter { _agentsGridObservedSequence[$0.id] == nil }
        guard !newcomers.isEmpty else { return }
        let orderedNewcomers = newcomers.sorted { a, b in
            if a.firstSeenAt != b.firstSeenAt { return a.firstSeenAt < b.firstSeenAt }
            return a.id < b.id
        }
        for session in orderedNewcomers {
            _agentsGridObservedSequence[session.id] = _agentsGridNextTicket
            _agentsGridNextTicket += 1
        }
    }

    private func pruneAgentsGridObservationTicketsIfNeeded() {
        guard _agentsGridObservedSequence.count > Self.agentsGridObservedSequenceLimit else {
            return
        }

        let liveIDs = Set(state.sessions.map(\.id))
        let retainedHistoricalCapacity = max(Self.agentsGridObservedSequenceLimit - liveIDs.count, 0)
        let retainedHistoricalIDs = _agentsGridObservedSequence
            .filter { !liveIDs.contains($0.key) }
            .sorted { $0.value > $1.value }
            .prefix(retainedHistoricalCapacity)
            .map(\.key)
        let retainedIDs = liveIDs.union(retainedHistoricalIDs)
        _agentsGridObservedSequence = _agentsGridObservedSequence.filter {
            retainedIDs.contains($0.key)
        }
    }

    private static func agentsGridCell(for session: AgentSession) -> AgentGridCell {
        let color = Color(hex: session.tool.brandColorHex) ?? .gray
        let state: AgentGridCellState
        if session.phase.requiresAttention {
            state = .waiting
        } else if session.phase == .running {
            state = .running
        } else {
            state = .idle
        }
        return .session(color: color, state: state)
    }

    var shouldShowSessionBootstrapPlaceholder: Bool {
        isResolvingInitialLiveSessions
            && liveSessionCount == 0
            && state.sessions.contains(where: \.isTrackedLiveSession)
    }

    var focusedSession: AgentSession? {
        state.session(id: selectedSessionID) ?? surfacedSessions.first ?? state.activeActionableSession ?? state.sessions.first
    }

    var activeIslandCardSession: AgentSession? {
        guard let sessionID = islandSurface.sessionID else {
            return nil
        }

        return state.session(id: sessionID)
    }

    var hasAnySession: Bool {
        !sessions.isEmpty
    }

    var hasCodexSession: Bool {
        sessions.contains(where: { $0.tool == .codex })
    }

    var hasJumpableSession: Bool {
        sessions.contains(where: { $0.jumpTarget != nil })
    }

    var acceptanceSteps: [AcceptanceStep] {
        [
            AcceptanceStep(
                id: "bridge",
                title: "Bridge ready",
                detail: "The app must own the local socket and register as a bridge observer.",
                isComplete: isBridgeReady
            ),
            AcceptanceStep(
                id: "hooks",
                title: "Codex hooks installed",
                detail: "Managed `hooks.json` entries should be present in `~/.codex`.",
                isComplete: hooks.codexHooksInstalled
            ),
            AcceptanceStep(
                id: "overlay",
                title: "Island visible",
                detail: "Show the overlay at least once so the notch/top-bar surface is visible.",
                isComplete: isOverlayVisible
            ),
            AcceptanceStep(
                id: "session",
                title: "A Codex session is observed",
                detail: "Start Codex in Terminal and wait for the first session row to appear.",
                isComplete: hasCodexSession
            ),
            AcceptanceStep(
                id: "jump",
                title: "Jump target captured",
                detail: "At least one session should include terminal jump metadata.",
                isComplete: hasJumpableSession
            ),
        ]
    }

    var acceptanceCompletedCount: Int {
        acceptanceSteps.filter(\.isComplete).count
    }

    var isReadyForFirstAcceptance: Bool {
        acceptanceSteps.prefix(3).allSatisfy(\.isComplete)
    }

    var hasPassedAcceptanceFlow: Bool {
        acceptanceSteps.allSatisfy(\.isComplete)
    }

    var acceptanceStatusTitle: String {
        if hasPassedAcceptanceFlow {
            return "v0.1 acceptance passed"
        }

        if isReadyForFirstAcceptance {
            return "Ready for v0.1 acceptance"
        }

        return "v0.1 acceptance not ready"
    }

    var acceptanceStatusSummary: String {
        if hasPassedAcceptanceFlow {
            return "The current build has completed the first-run checklist end to end."
        }

        if isReadyForFirstAcceptance {
            return "You can start your first acceptance run now. Launch Codex in Terminal and walk the last two steps."
        }

        return "Finish the setup steps in the left column, then start Codex from Terminal."
    }

    func startIfNeeded(
        startBridge: Bool = true,
        shouldPerformBootAnimation: Bool = true,
        loadRuntimeState: Bool = true
    ) {
        guard !hasStarted else {
            return
        }
        hasStarted = true

        if loadRuntimeState {
            isResolvingInitialLiveSessions = true

            Task.detached(priority: .userInitiated) { [weak self] in
                guard let self else { return }
                let payload = self.discovery.loadStartupDiscoveryPayload()
                await MainActor.run {
                    self.applyStartupDiscoveryPayload(payload)
                }
            }

            // These are already async or lightweight — safe to start immediately.
            hooks.refreshCodexHookStatus()
            hooks.refreshClaudeHookStatus()
            hooks.refreshCCForkHookStatuses()
            hooks.refreshOpenCodePluginStatus()
            hooks.refreshPiExtensionStatuses()
            hooks.refreshCursorHookStatus()
            hooks.refreshGrokHookStatus()
            hooks.refreshExtraBranchStatuses()
            hooks.refreshClaudeUsageState()
            hooks.startClaudeUsageMonitoringIfNeeded()
            if showCodexUsage {
                hooks.refreshCodexUsageState()
                hooks.startCodexUsageMonitoringIfNeeded()
            }
            hooks.refreshUsageAnalytics()
            updateChecker.startIfNeeded()

        } else {
            isResolvingInitialLiveSessions = false
        }
        refreshOverlayDisplayConfiguration()
        ensureOverlayPanel()
        if loadRuntimeState || hasCustomGlobalHotKeyRegistrar {
            syncGlobalShortcutRegistration()
        }
        overlay.revealClosedIslandModelChange()
        if shouldPerformBootAnimation {
            performBootAnimation()
        }

        guard startBridge else {
            isBridgeReady = false
            lastActionMessage = loadRuntimeState
                ? "Harness mode active. Bridge startup skipped."
                : "Deterministic harness mode active. Runtime discovery and bridge startup skipped."
            harnessRuntimeMonitor?.recordMilestone("bridgeSkipped", message: lastActionMessage)
            return
        }

        do {
            try bridgeServer.start()
            connectBridgeObserver()
        } catch {
            isBridgeReady = false
            lastActionMessage = "Failed to start local bridge: \(error.localizedDescription)"
            harnessRuntimeMonitor?.recordMilestone("bridgeStartFailed", message: lastActionMessage)
        }
    }

    // MARK: - Bridge observer connection

    private static let bridgeReconnectDelay: Duration = .seconds(2)
    private static let bridgeMaxReconnectDelay: Duration = .seconds(30)

    private func connectBridgeObserver() {
        bridgeTask?.cancel()
        bridgeReconnectTask?.cancel()

        // Explicitly disconnect the old client so its DispatchSource is
        // cancelled deterministically rather than relying on dealloc timing.
        bridgeClient.disconnect()

        // Create a fresh client for each connection attempt so we don't
        // have to worry about stale file-descriptor state.
        let client = LocalBridgeClient()
        bridgeClient = client

        let stream: AsyncThrowingStream<AgentEvent, Error>
        do {
            stream = try client.connect()
        } catch {
            isBridgeReady = false
            lastActionMessage = "Failed to connect bridge observer: \(error.localizedDescription)"
            scheduleBridgeReconnect()
            return
        }

        // A single task handles both registration and event consumption so
        // there is no untracked task that could race with a reconnect.
        bridgeTask = Task { [weak self] in
            guard let self else { return }

            do {
                try await client.send(.registerClient(role: .observer))
                self.isBridgeReady = true
                self.lastActionMessage = "Bridge ready. Waiting for Claude and Codex hook events."
                self.harnessRuntimeMonitor?.recordMilestone("bridgeReady", message: self.lastActionMessage)
            } catch {
                guard !Task.isCancelled else { return }
                self.isBridgeReady = false
                self.lastActionMessage = "Failed to register bridge observer: \(error.localizedDescription)"
                self.harnessRuntimeMonitor?.recordMilestone(
                    "bridgeRegistrationFailed",
                    message: self.lastActionMessage
                )
                self.scheduleBridgeReconnect()
                return
            }

            do {
                for try await event in stream {
                    self.applyTrackedEvent(event)
                }
            } catch {}

            // Stream ended (server closed our connection or transient error).
            // Mark as disconnected and schedule reconnection.
            guard !Task.isCancelled else { return }
            self.isBridgeReady = false
            self.lastActionMessage = "Bridge observer disconnected. Reconnecting…"
            self.harnessRuntimeMonitor?.recordMilestone("bridgeDisconnected", message: self.lastActionMessage)
            self.scheduleBridgeReconnect()
        }
    }

    private func scheduleBridgeReconnect() {
        bridgeReconnectTask?.cancel()
        bridgeReconnectTask = Task { [weak self] in
            var delay = Self.bridgeReconnectDelay
            while !Task.isCancelled {
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled else { return }
                self.connectBridgeObserver()
                // If we're now connected, stop retrying.
                if self.isBridgeReady { return }
                delay = min(delay * 2, Self.bridgeMaxReconnectDelay)
            }
        }
    }

    func select(sessionID: String) {
        selectedSessionID = sessionID
        attentionReminderTracker.markInteracted(sessionID: sessionID)
    }

    func dismissInterruptedActionNotice(for sessionID: String) {
        attentionReminderTracker.markInteracted(sessionID: sessionID)
        state.dismissInterruptedActionNotice(sessionID: sessionID)
        refreshOverlayPlacementIfVisible()
    }

    // MARK: - Overlay forwarding

    func toggleOverlay() { overlay.toggleOverlay() }
    func toggleOverlayFromShortcut() { overlay.toggleOverlay(reason: .shortcut) }
    func notchOpen(reason: NotchOpenReason, surface: IslandSurface = .sessionList()) { overlay.notchOpen(reason: reason, surface: surface) }
    func notchClose() { overlay.notchClose() }

    func setOptionKeyPressed(_ isPressed: Bool) {
        let resolved = isPressed && notchStatus == .opened
        if isOptionKeyPressed != resolved {
            isOptionKeyPressed = resolved
        }
    }

    func resetGlobalShortcutToDefault() {
        globalShortcutBinding = .defaultToggle
    }

    private func syncGlobalShortcutRegistration() {
        guard globalShortcutEnabled else {
            globalHotKeyRegistrar.unregister()
            isGlobalShortcutRegistered = false
            return
        }

        isGlobalShortcutRegistered = globalHotKeyRegistrar.register(binding: globalShortcutBinding) { [weak self] in
            self?.toggleOverlayFromShortcut()
        }
    }

    @discardableResult
    func handlePanelKeyInput(_ input: IslandKeyboardInput) -> Bool {
        guard keyboardNavigationEnabled, notchStatus == .opened else {
            return false
        }

        guard let command = IslandKeyboardInterpreter.interpret(input) else {
            return false
        }

        switch command {
        case .closePanel:
            notchClose()
            return true
        case let .moveSelection(delta):
            cycleSelectedSession(offset: delta)
            return true
        case .confirmPrimaryAction:
            return confirmFocusedKeyboardAction()
        case let .selectOptionNumber(number):
            return triggerQuickOptionNumber(number)
        }
    }

    func cycleSelectedSession(offset: Int) {
        let ordered = islandListSessions
        guard !ordered.isEmpty else { return }

        hasUsedKeyboardNavigation = true
        if let selectedSessionID,
           let currentIndex = ordered.firstIndex(where: { $0.id == selectedSessionID }) {
            let nextIndex = (currentIndex + offset + ordered.count) % ordered.count
            let nextID = ordered[nextIndex].id
            self.selectedSessionID = nextID
            attentionReminderTracker.markInteracted(sessionID: nextID)
        } else {
            let fallbackIndex = offset >= 0 ? 0 : (ordered.count - 1)
            let nextID = ordered[fallbackIndex].id
            self.selectedSessionID = nextID
            attentionReminderTracker.markInteracted(sessionID: nextID)
        }
    }

    private var activeKeyboardSession: AgentSession? {
        if notchOpenReason == .notification, let cardSession = activeIslandCardSession {
            return cardSession
        }
        return focusedSession ?? islandListSessions.first
    }

    @discardableResult
    func confirmFocusedKeyboardAction() -> Bool {
        guard let target = activeKeyboardSession else { return false }
        hasUsedKeyboardNavigation = true

        switch target.phase {
        case .waitingForApproval:
            guard let request = target.permissionRequest else { return false }
            if request.requiresTerminalApproval {
                jumpToSession(target)
                return true
            }
            if request.toolName == "ExitPlanMode", preferAutoModeForPlanApproval {
                approvePermission(
                    for: target.id,
                    action: .allowWithUpdates([.setMode(destination: .session, mode: .auto)])
                )
            } else {
                approvePermission(for: target.id, action: .allowOnce)
            }
            return true

        case .waitingForAnswer:
            latestKeyboardEvent = PanelKeyboardEvent(sessionID: target.id, kind: .submitQuestion)
            return true

        case .running, .completed:
            jumpToSession(target)
            return true
        }
    }

    @discardableResult
    func triggerQuickOptionNumber(_ number: Int) -> Bool {
        guard (1...9).contains(number), let target = activeKeyboardSession else {
            return false
        }
        hasUsedKeyboardNavigation = true

        switch target.phase {
        case .waitingForApproval:
            guard let request = target.permissionRequest, !request.requiresTerminalApproval else {
                return false
            }
            if request.toolName == "ExitPlanMode" {
                switch number {
                case 1:
                    approvePermission(for: target.id, action: .allowWithUpdates([.setMode(destination: .session, mode: .default)]))
                    return true
                case 2:
                    approvePermission(for: target.id, action: .allowWithUpdates([.setMode(destination: .session, mode: .auto)]))
                    return true
                case 3:
                    approvePermission(for: target.id, action: .allowWithUpdates([.setMode(destination: .session, mode: .bypassPermissions)]))
                    return true
                case 4:
                    approvePermission(for: target.id, action: .deny)
                    return true
                default:
                    return false
                }
            }

            switch number {
            case 1:
                approvePermission(for: target.id, action: .deny)
                return true
            case 2:
                approvePermission(for: target.id, action: .allowOnce)
                return true
            case 3:
                guard target.tool.supportsUpdatedPermissions else { return false }
                if let firstSuggestion = request.suggestedUpdates.first {
                    approvePermission(for: target.id, action: .allowWithUpdates([firstSuggestion]))
                    return true
                } else if let toolName = request.toolName {
                    let rule = ClaudePermissionRuleValue(toolName: toolName)
                    let update = ClaudePermissionUpdate.addRules(
                        destination: .session,
                        rules: [rule],
                        behavior: .allow
                    )
                    approvePermission(for: target.id, action: .allowWithUpdates([update]))
                    return true
                }
                return false
            default:
                return false
            }

        case .waitingForAnswer:
            latestKeyboardEvent = PanelKeyboardEvent(
                sessionID: target.id,
                kind: .selectQuestionOption(number - 1)
            )
            return true

        case .running, .completed:
            let sessions = islandListSessions
            let index = number - 1
            guard index >= 0, index < sessions.count else { return false }
            let picked = sessions[index]
            selectedSessionID = picked.id
            jumpToSession(picked)
            return true
        }
    }

    /// Whether click-outside (and similar accidental dismissals) should be
    /// ignored because a session still needs an approve/deny or answer.
    var shouldBlockDismissWhileAwaitingDecision: Bool {
        guard keepNotchOpenUntilDecision else { return false }
        guard notchStatus == .opened else { return false }
        // Only sessions the island actually shows can pin it open; a hidden
        // subagent waiting on its parent must not block dismissal.
        return surfacedSessions.contains { session in
            session.phase.requiresAttention
        }
    }
    func notchPop() { overlay.notchPop() }
    func performBootAnimation() { overlay.performBootAnimation() }
    func ensureOverlayPanel() { overlay.ensureOverlayPanel() }
    func showOverlay() { overlay.showOverlay() }
    func hideOverlay() { overlay.hideOverlay() }
    func expandNotificationToSessionList(clearExpansion: Bool = false) {
        overlay.expandNotificationToSessionList(clearExpansion: clearExpansion)
    }
    func refreshOverlayDisplayConfiguration() { overlay.refreshOverlayDisplayConfiguration() }
    func refreshOverlayPlacement() { overlay.refreshOverlayPlacement() }
    private func refreshOverlayPlacementIfVisible() { overlay.refreshOverlayPlacementIfVisible() }
    func notePointerInsideIslandSurface() { overlay.notePointerInsideIslandSurface() }
    func handlePointerExitedIslandSurface() { overlay.handlePointerExitedIslandSurface() }
    private func presentNotificationSurface(
        _ surface: IslandSurface,
        soundEvent: NotificationSoundEvent? = nil,
        playSound: Bool = true
    ) {
        overlay.presentNotificationSurface(surface, soundEvent: soundEvent, playSound: playSound)
    }

    func playNotificationSound(_ event: NotificationSoundEvent) {
        notificationSoundPlayer(event, effectiveSoundMuted)
    }
    private func reconcileIslandSurfaceAfterStateChange() { overlay.reconcileIslandSurfaceAfterStateChange() }
    private func dismissNotificationSurfaceIfPresent(for sessionID: String) { overlay.dismissNotificationSurfaceIfPresent(for: sessionID) }
    private func dismissOverlayForJump() { overlay.dismissOverlayForJump() }

    var shouldAutoCollapseOnMouseLeave: Bool { overlay.shouldAutoCollapseOnMouseLeave }
    var autoCollapseOnMouseLeaveRequiresPriorSurfaceEntry: Bool { overlay.autoCollapseOnMouseLeaveRequiresPriorSurfaceEntry }
    var showsNotificationCard: Bool { overlay.showsNotificationCard }
    var shouldDeferTimedNotificationAutoCollapse: Bool { overlay.shouldDeferTimedNotificationAutoCollapse }
    var hasPendingNotificationAutoCollapse: Bool { overlay.hasPendingNotificationAutoCollapse }

    func loadDebugSnapshot(
        _ snapshot: IslandDebugSnapshot,
        presentOverlay: Bool = false,
        autoCollapseNotificationCards: Bool = false
    ) {
        state = SessionState(sessions: snapshot.sessions)
        selectedSessionID = snapshot.selectedSessionID ?? snapshot.sessions.first?.id
        lastActionMessage = "Loaded debug scenario: \(snapshot.title)."
        harnessRuntimeMonitor?.recordMilestone("scenarioLoaded", message: snapshot.title)

        overlay.applyOverlayState(from: snapshot, presentOverlay: presentOverlay, autoCollapseNotificationCards: autoCollapseNotificationCards)
    }

    func showSettings() {
        if let opener = openSettingsWindow {
            opener()
        } else {
            // First-launch fallback: SwiftUI's `openWindow` closure is registered
            // by `SettingsWindowContent.onAppear`, which doesn't fire until the
            // settings window renders the first time. Send the standard
            // `showSettingsWindow:` responder action (macOS 13+) so it fires
            // the `CommandGroup(.appSettings)` button that opens the window.
            NSApp.sendAction(NSSelectorFromString("showSettingsWindow:"), to: nil, from: nil)
        }
        if let window = NSApp.windows.first(where: { $0.title == "Open Island Settings" }) {
            window.orderFrontRegardless()
            window.makeKey()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Opens Settings on the Setup tab so the user can install hooks.
    /// Used by every "Set up agents" CTA in the empty-state UI. A
    /// dedicated first-run onboarding window will replace this in a
    /// later PR; until then this is the canonical entry point.
    func showOnboarding() {
        showSettings()
        NotificationCenter.default.post(name: .openIslandSelectSetupTab, object: nil)
    }

    func showUsageDashboard() {
        showSettings()
        NotificationCenter.default.post(name: .openIslandSelectUsageTab, object: nil)
    }

    func toggleSoundMuted() {
        isSoundMuted.toggle()
    }

    func approveFocusedPermission(_ approved: Bool) {
        guard let session = focusedSession else {
            return
        }

        send(
            .resolvePermission(sessionID: session.id, resolution: permissionResolution(for: approved)),
            userMessage: approved
                ? "Approving permission for \(session.title)."
                : "Denying permission for \(session.title)."
        )
    }

    func answerFocusedQuestion(_ answer: String) {
        guard let session = focusedSession else {
            return
        }

        send(
            .answerQuestion(sessionID: session.id, response: QuestionPromptResponse(answer: answer)),
            userMessage: "Sending answer \"\(answer)\" for \(session.title)."
        )
    }

    func jumpToFocusedSession() {
        jump(to: focusedSession?.jumpTarget)
    }

    func jumpToSession(_ session: AgentSession) {
        attentionReminderTracker.markInteracted(sessionID: session.id)
        guard let jumpTarget = session.jumpTarget,
              jumpTarget.terminalApp.lowercased() != "unknown" else {
            lastActionMessage = "Cannot jump: terminal app is unknown."
            return
        }
        jump(to: jumpTarget)
    }

    private func jump(to jumpTarget: JumpTarget?) {
        guard let jumpTarget else {
            lastActionMessage = "No jump target is available yet."
            return
        }

        let shouldDelayForDismissAnimation = isOverlayVisible
        let jumpAction = terminalJumpAction

        dismissOverlayForJump()
        jumpTask?.cancel()
        jumpTask = Task { [weak self] in
            if shouldDelayForDismissAnimation {
                try? await Task.sleep(for: Self.jumpOverlayDismissLeadTime)
            }

            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try jumpAction(jumpTarget)
                }.value

                guard !Task.isCancelled else {
                    return
                }

                self?.lastActionMessage = result
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else {
                    return
                }

                self?.lastActionMessage = "Jump failed: \(error.localizedDescription)"
            }
        }
    }

    func approvePermission(for sessionID: String, approved: Bool) {
        guard let session = state.session(id: sessionID) else {
            return
        }

        let resolution = permissionResolution(for: approved)
        attentionReminderTracker.markInteracted(sessionID: sessionID)
        dismissNotificationSurfaceIfPresent(for: sessionID)
        state.resolvePermission(sessionID: session.id, resolution: resolution)
        synchronizeSelection()
        refreshOverlayPlacementIfVisible()

        send(
            .resolvePermission(sessionID: session.id, resolution: resolution),
            userMessage: approved
                ? "Approving permission for \(session.title)."
                : "Denying permission for \(session.title)."
        )
    }

    var pendingApprovalSessions: [AgentSession] {
        state.sessions.filter { session in
            guard session.isVisibleInIsland,
                  session.phase == .waitingForApproval,
                  let request = session.permissionRequest,
                  !isObserveOnlyHostedSession(session) else {
                return false
            }
            return !request.requiresTerminalApproval
        }
    }

    func approveAllPendingPermissions() {
        for session in pendingApprovalSessions {
            approvePermission(for: session.id, action: .allowOnce)
        }
    }

    func denyAllPendingPermissions() {
        for session in pendingApprovalSessions {
            approvePermission(for: session.id, action: .deny)
        }
    }

    func approvePermission(for sessionID: String, action: ApprovalAction) {
        guard let session = state.session(id: sessionID) else {
            return
        }

        let resolution: PermissionResolution
        let message: String

        switch action {
        case .deny:
            resolution = .deny(message: "Permission denied in Open Island.", interrupt: false)
            message = "Denying permission for \(session.title)."
        case let .denyWithMessage(feedback):
            let trimmed = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
            resolution = .deny(
                message: trimmed.isEmpty ? "Permission denied in Open Island." : trimmed,
                interrupt: false
            )
            message = "Sending feedback for \(session.title)."
        case .denyAndInterrupt:
            resolution = .deny(message: "Permission denied in Open Island.", interrupt: true)
            message = "Denying and stopping \(session.title)."
        case .allowOnce:
            resolution = .allowOnce()
            message = "Approving permission for \(session.title)."
        case let .allowWithUpdates(updates):
            resolution = .allowOnce(updatedPermissions: updates)
            message = "Always allowing for \(session.title)."
        }

        attentionReminderTracker.markInteracted(sessionID: sessionID)
        dismissNotificationSurfaceIfPresent(for: sessionID)
        state.resolvePermission(sessionID: session.id, resolution: resolution)
        synchronizeSelection()
        refreshOverlayPlacementIfVisible()

        send(
            .resolvePermission(sessionID: session.id, resolution: resolution),
            userMessage: message
        )
    }

    func dismissSession(_ sessionID: String) {
        attentionReminderTracker.markInteracted(sessionID: sessionID)
        state.dismissSession(id: sessionID)
        dismissNotificationSurfaceIfPresent(for: sessionID)
        synchronizeSelection()
    }

    func answerQuestion(for sessionID: String, answer: QuestionPromptResponse) {
        guard let session = state.session(id: sessionID) else {
            return
        }

        attentionReminderTracker.markInteracted(sessionID: sessionID)
        dismissNotificationSurfaceIfPresent(for: sessionID)
        state.answerQuestion(sessionID: session.id, response: answer)
        synchronizeSelection()
        refreshOverlayPlacementIfVisible()

        send(
            .answerQuestion(sessionID: sessionID, response: answer),
            userMessage: "Sending answer for \(session.title)."
        )
    }

    func replyToSession(_ session: AgentSession, text: String) {
        attentionReminderTracker.markInteracted(sessionID: session.id)
        dismissNotificationSurfaceIfPresent(for: session.id)
        synchronizeSelection()
        refreshOverlayPlacementIfVisible()

        lastActionMessage = "Sending reply to \(session.title)…"

        Task { [weak self] in
            let success = await Task.detached(priority: .userInitiated) {
                TerminalTextSender.send(text, to: session)
            }.value

            self?.lastActionMessage = success
                ? "Sent reply to \(session.title)."
                : "Failed to send reply to \(session.title)."
        }
    }


    private func send(_ command: BridgeCommand, userMessage: String) {
        lastActionMessage = userMessage

        Task { [weak self] in
            guard let self else {
                return
            }

            do {
                if let bridgeCommandSender = self.bridgeCommandSender {
                    try await bridgeCommandSender(command)
                } else {
                    try await self.bridgeClient.send(command)
                }
            } catch {
                self.lastActionMessage = "Failed to send bridge command: \(error.localizedDescription)"
            }
        }
    }

    private func permissionResolution(for approved: Bool) -> PermissionResolution {
        if approved {
            return .allowOnce()
        }

        return .deny(message: "Permission denied in Open Island.", interrupt: false)
    }

    func applyTrackedEvent(
        _ event: AgentEvent,
        updateLastActionMessage: Bool = true,
        ingress: TrackedEventIngress = .bridge
    ) {
        if case .sessionHeartbeat = event {
            state.apply(event)
            return
        }

        // Snapshot whether this session was already completed before applying
        // the event. Used to suppress duplicate/stale completion notifications
        // (e.g. rollout watcher re-discovering an old completion on startup,
        // or producing a duplicate sessionCompleted that races with the bridge).
        let completionSnapshot: (wasAlreadyCompleted: Bool, updatedAt: Date)? = {
            guard case let .sessionCompleted(payload) = event,
                  let session = state.session(id: payload.sessionID) else {
                return nil
            }
            return (session.phase == .completed, session.updatedAt)
        }()
        let wasAlreadyCompleted = completionSnapshot?.wasAlreadyCompleted ?? false

        // Guard: don't let rollout events downgrade a session from completed
        // back to running. The bridge's sessionCompleted is authoritative; the
        // rollout watcher may have read the JSONL before task_complete was
        // flushed, producing a stale activityUpdated(phase: .running).
        if ingress == .rollout,
           case let .activityUpdated(payload) = event,
           payload.phase == .running,
           state.session(id: payload.sessionID)?.phase == .completed {
            return
        }

        if ingress == .desktopStream {
            discovery.noteGrokDesktopTrackedEvent(event)
        }
        state.apply(event)
        reconcileIslandSurfaceAfterStateChange()
        if ingress == .bridge || ingress == .desktopStream {
            monitoring.markSessionAttached(for: event)
            monitoring.markSessionProcessAlive(for: event)
        }
        synchronizeSelection()
        discovery.refreshCodexRolloutTracking()
        discovery.refreshGrokDesktopTracking()
        refreshOverlayPlacementIfVisible()
        discovery.scheduleCodexSessionPersistence()
        discovery.scheduleClaudeSessionPersistence()
        discovery.scheduleOpenCodeSessionPersistence()
        discovery.scheduleCursorSessionPersistence()
        discovery.schedulePiSessionPersistence()

        // Push relevant events to Watch relay and Bark mobile push
        let eventSession: AgentSession? = (watchRelay != nil || barkConfiguration.isEnabled)
            ? sessionForEvent(event)
            : nil

        if let relay = watchRelay {
            relay.notifyEvent(event, session: eventSession)
        }

        if barkConfiguration.isEnabled {
            let skipSuppressedCompletion: Bool
            if case let .sessionCompleted(completed) = event {
                skipSuppressedCompletion = shouldSuppressCompletion(
                    completed,
                    wasAlreadyCompleted: wasAlreadyCompleted,
                    priorUpdatedAt: completionSnapshot?.updatedAt
                )
            } else {
                skipSuppressedCompletion = false
            }

            if !skipSuppressedCompletion {
                barkNotifier.notifyIfNeeded(
                    for: event,
                    session: eventSession,
                    configuration: barkConfiguration,
                    notifySubagentCompletion: notifyOnSubagentCompletion
                )
            }
        }

        if updateLastActionMessage {
            lastActionMessage = describe(event)
        }

        enqueueNotificationIfNeeded(
            event,
            wasAlreadyCompleted: wasAlreadyCompleted,
            priorUpdatedAt: completionSnapshot?.updatedAt,
            ingress: ingress
        )
    }

    /// Shows the next queued prompt when the island closes, the pointer leaves
    /// a card, or startup probing finishes.
    func replayQueuedNotifications() {
        drainNotificationQueue()
    }

    /// Waits for an in-flight frontmost check so tests can observe the result.
    func finishPendingNotificationWork() async {
        await notificationPresentationTask?.value
        await queuedSoundProbeTask?.value
        await reminderEvaluationTask?.value
    }

    /// Evaluates unresolved waiting prompts and unread completions for a one-shot
    /// follow-up reminder once `attentionReminderDelay` has elapsed.
    func evaluateAttentionReminders(now: Date = .now) {
        guard !quietScenes.isPopupSilenced else { return }

        let currentlyOpenedSessionID: String? = notchStatus == .opened
            ? (islandSurface.sessionID ?? selectedSessionID)
            : nil

        let due = attentionReminderTracker.evaluate(
            sessions: surfacedSessions,
            delay: attentionReminderDelay,
            includeNeedsResponse: attentionReminderIncludesNeedsResponse,
            includeCompletedTasks: attentionReminderIncludesCompletedTasks,
            currentlyOpenedSessionID: currentlyOpenedSessionID,
            now: now
        )
        guard !due.isEmpty else { return }

        reminderEvaluationTask?.cancel()
        reminderEvaluationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for reminder in due {
                guard !Task.isCancelled,
                      !self.quietScenes.isPopupSilenced,
                      let session = self.state.session(id: reminder.sessionID) else { continue }
                if self.suppressFrontmostNotifications,
                   await self.isNotificationSessionAlreadyFrontmost(session) {
                    continue
                }
                guard !Task.isCancelled,
                      let currentSession = self.state.session(id: reminder.sessionID) else { continue }
                if reminder.isDecision, self.isObserveOnlyHostedSession(currentSession) {
                    continue
                }
                let event: NotificationSoundEvent = reminder.isDecision ? .waiting : .completed
                self.playNotificationSound(event)
                if self.notchStatus == .closed {
                    let surface = IslandSurface.sessionList(actionableSessionID: currentSession.id)
                    if surface.matchesCurrentState(of: currentSession) {
                        self.presentNotificationSurface(surface, soundEvent: event, playSound: false)
                    }
                    break
                }
            }
        }
    }

    private func enqueueNotificationIfNeeded(
        _ event: AgentEvent,
        wasAlreadyCompleted: Bool,
        priorUpdatedAt: Date?,
        ingress: TrackedEventIngress
    ) {
        guard let item = notificationItem(
            for: event,
            wasAlreadyCompleted: wasAlreadyCompleted,
            priorUpdatedAt: priorUpdatedAt,
            ingress: ingress
        ) else {
            return
        }

        notificationQueue.enqueue(item)
        drainNotificationQueue()
    }

    private func notificationItem(
        for event: AgentEvent,
        wasAlreadyCompleted: Bool,
        priorUpdatedAt: Date?,
        ingress: TrackedEventIngress
    ) -> IslandNotificationQueue.Item? {
        guard let surface = IslandSurface.notificationSurface(for: event),
              let sessionID = surface.sessionID else {
            return nil
        }

        switch event {
        case let .permissionRequested(payload):
            guard !isObserveOnlyHostedSession(state.session(id: sessionID)) else {
                return nil
            }
            return IslandNotificationQueue.Item(
                kind: .decision,
                surface: surface,
                sessionID: sessionID,
                identity: IslandNotificationQueue.decisionIdentity(
                    sessionID: sessionID,
                    requestID: payload.request.id.uuidString
                ),
                ingress: ingress,
                suppressWhenFrontmost: false
            )
        case let .questionAsked(payload):
            guard !isObserveOnlyHostedSession(state.session(id: sessionID)) else {
                return nil
            }
            return IslandNotificationQueue.Item(
                kind: .decision,
                surface: surface,
                sessionID: sessionID,
                identity: IslandNotificationQueue.decisionIdentity(
                    sessionID: sessionID,
                    requestID: payload.prompt.id.uuidString
                ),
                ingress: ingress,
                suppressWhenFrontmost: false
            )
        case let .sessionCompleted(payload):
            if state.session(id: payload.sessionID)?.isSubagentSession == true, !notifyOnSubagentCompletion {
                return nil
            }
            if state.session(id: payload.sessionID)?.phase.requiresAttention == true {
                return nil
            }
            guard !shouldSuppressCompletion(
                payload,
                wasAlreadyCompleted: wasAlreadyCompleted,
                priorUpdatedAt: priorUpdatedAt
            ) else {
                return nil
            }
            return IslandNotificationQueue.Item(
                kind: .completion,
                surface: surface,
                sessionID: sessionID,
                identity: IslandNotificationQueue.completionIdentity(
                    sessionID: sessionID,
                    timestamp: payload.timestamp,
                    summary: payload.summary
                ),
                ingress: ingress,
                suppressWhenFrontmost: true
            )
        default:
            return nil
        }
    }

    private func sessionForEvent(_ event: AgentEvent) -> AgentSession? {
        let sessionID: String? = switch event {
        case let .sessionStarted(p): p.sessionID
        case let .activityUpdated(p): p.sessionID
        case let .permissionRequested(p): p.sessionID
        case let .questionAsked(p): p.sessionID
        case let .sessionCompleted(p): p.sessionID
        case let .jumpTargetUpdated(p): p.sessionID
        case let .sessionMetadataUpdated(p): p.sessionID
        case let .claudeSessionMetadataUpdated(p): p.sessionID
        case let .geminiSessionMetadataUpdated(p): p.sessionID
        case let .openCodeSessionMetadataUpdated(p): p.sessionID
        case let .cursorSessionMetadataUpdated(p): p.sessionID
        case let .piSessionMetadataUpdated(p): p.sessionID
        case let .hermesSessionMetadataUpdated(p): p.sessionID
        case let .antigravitySessionMetadataUpdated(p): p.sessionID
        case let .grokSessionMetadataUpdated(p): p.sessionID
        case let .sessionHeartbeat(p): p.sessionID
        case let .actionableStateResolved(p): p.sessionID
        }
        return sessionID.flatMap { state.session(id: $0) }
    }

    /// Drops a completion that was already shown, or a rediscovery of a turn
    /// that was already completed before this event. A later turn still notifies.
    private func shouldSuppressCompletion(
        _ payload: SessionCompleted,
        wasAlreadyCompleted: Bool,
        priorUpdatedAt: Date?
    ) -> Bool {
        let identity = IslandNotificationQueue.completionIdentity(
            sessionID: payload.sessionID,
            timestamp: payload.timestamp,
            summary: payload.summary
        )
        if notificationQueue.hasPresentedCompletion(identity) {
            return true
        }
        guard wasAlreadyCompleted, let priorUpdatedAt else {
            return false
        }
        return payload.timestamp <= priorUpdatedAt
    }

    private func drainNotificationQueue() {
        notificationQueue.prune { item in
            guard let session = state.session(id: item.sessionID) else {
                return false
            }
            return item.surface.matchesCurrentState(of: session)
        }

        if quietScenes.isPopupSilenced {
            for item in notificationQueue.items where item.kind == .completion {
                notificationQueue.suppress(item)
            }
            return
        }

        // Play audio right away for items whose visual card must wait behind
        // an open decision or manual list, so concurrent turns are never silent.
        triggerAudioForBlockedQueuedItems()

        guard let item = notificationQueue.next(where: canPresentNotification) else {
            return
        }

        if isAlreadyShowing(item), item.kind == .completion {
            notificationQueue.markPresented(item)
            return
        }

        if item.suppressWhenFrontmost, suppressFrontmostNotifications {
            scheduleFrontmostSuppressedPresentation(item)
            return
        }

        presentDequeuedNotification(item)
    }

    private func triggerAudioForBlockedQueuedItems() {
        var nextCompletionNeedingProbe: IslandNotificationQueue.Item?

        for item in notificationQueue.items where !canPresentNotification(item) {
            if isResolvingInitialLiveSessions && item.ingress != .bridge {
                continue
            }
            guard !notificationQueue.hasPlayedSound(for: item) else {
                continue
            }
            if !item.suppressWhenFrontmost || !suppressFrontmostNotifications {
                notificationQueue.markSoundPlayed(for: item)
                playNotificationSound(item.kind.soundEvent)
            } else if nextCompletionNeedingProbe == nil {
                nextCompletionNeedingProbe = item
            }
        }

        if let probeItem = nextCompletionNeedingProbe {
            scheduleQueuedSoundProbe(probeItem)
        }
    }

    private func presentDequeuedNotification(_ item: IslandNotificationQueue.Item) {
        notificationPresentationTask?.cancel()
        notificationPresentationTask = nil
        let shouldPlaySound = !notificationQueue.hasPlayedSound(for: item)
        notificationQueue.markSoundPlayed(for: item)
        notificationQueue.markPresented(item)
        presentNotificationSurface(
            item.surface,
            soundEvent: item.kind.soundEvent,
            playSound: shouldPlaySound
        )
    }

    private func playStartSoundIfNeeded(
        from previousClosedMode: UnifiedBars.Mode,
        to currentClosedMode: UnifiedBars.Mode,
        now: Date = .now
    ) {
        guard hasFinishedInit,
              !isResolvingInitialLiveSessions,
              isStartSoundEnabled,
              !effectiveSoundMuted,
              previousClosedMode == .idle,
              currentClosedMode == .running else {
            return
        }
        if let lastStartSoundPlayedAt, now.timeIntervalSince(lastStartSoundPlayedAt) < 2.0 {
            return
        }
        lastStartSoundPlayedAt = now
        playNotificationSound(.start)
    }

    private func isAlreadyShowing(_ item: IslandNotificationQueue.Item) -> Bool {
        notchStatus == .opened
            && notchOpenReason == .notification
            && islandSurface == item.surface
    }

    private func canPresentNotification(_ item: IslandNotificationQueue.Item) -> Bool {
        guard !quietScenes.isPopupSilenced else {
            return false
        }
        guard let session = state.session(id: item.sessionID),
              item.surface.matchesCurrentState(of: session) else {
            return false
        }

        // An open approval or question stays until the user acts. A newer
        // prompt waits behind it instead of covering it.
        if isShowingUnansweredDecision(otherThan: item.sessionID) {
            return false
        }

        if item.kind == .decision {
            let pointerIsHoldingAnotherCard = overlay.shouldPreserveCurrentNotificationSurface(against: item.surface)
                && islandSurface.sessionID != item.sessionID
            return !pointerIsHoldingAnotherCard
        }

        if isResolvingInitialLiveSessions && item.ingress != .bridge {
            return false
        }
        if notchStatus != .closed && notchOpenReason != .notification {
            return false
        }
        if notchOpenReason == .notification,
           let currentID = islandSurface.sessionID,
           let current = state.session(id: currentID),
           current.phase.requiresAttention {
            return false
        }
        return !overlay.shouldPreserveCurrentNotificationSurface(against: item.surface)
    }

    private func isShowingUnansweredDecision(otherThan sessionID: String) -> Bool {
        guard notchStatus == .opened,
              notchOpenReason == .notification,
              let currentID = islandSurface.sessionID,
              currentID != sessionID,
              let current = state.session(id: currentID) else {
            return false
        }
        return current.phase.requiresAttention
    }

    private func scheduleFrontmostSuppressedPresentation(_ item: IslandNotificationQueue.Item) {
        notificationPresentationTask?.cancel()
        notificationPresentationTask = Task { @MainActor [weak self] in
            await self?.runFrontmostProbe(for: item, presentWhenUnblocked: true)
        }
    }

    private func scheduleQueuedSoundProbe(_ item: IslandNotificationQueue.Item) {
        queuedSoundProbeTask?.cancel()
        queuedSoundProbeTask = Task { @MainActor [weak self] in
            await self?.runFrontmostProbe(for: item, presentWhenUnblocked: false)
        }
    }

    private func runFrontmostProbe(
        for item: IslandNotificationQueue.Item,
        presentWhenUnblocked: Bool
    ) async {
        let session = state.session(id: item.sessionID)
        let shouldSuppress = if let session {
            await isNotificationSessionAlreadyFrontmost(session)
        } else {
            false
        }
        guard !Task.isCancelled else {
            return
        }
        // A newer prompt for this session may have replaced the item while
        // the frontmost probe was running.
        guard notificationQueue.items.contains(where: { $0.identity == item.identity }) else {
            drainNotificationQueue()
            return
        }

        if shouldSuppress {
            notificationQueue.suppress(item)
            drainNotificationQueue()
            return
        }

        if presentWhenUnblocked && canPresentNotification(item) {
            presentDequeuedNotification(item)
            return
        }

        if !notificationQueue.hasPlayedSound(for: item) {
            notificationQueue.markSoundPlayed(for: item)
            playNotificationSound(item.kind.soundEvent)
        }
        drainNotificationQueue()
    }

    private func synchronizeSelection() {
        let surfacedIDs = Set(surfacedSessions.map(\.id))

        if let activeAction = state.activeActionableSession {
            selectedSessionID = activeAction.id
            return
        }

        guard let selectedSessionID,
              surfacedIDs.contains(selectedSessionID),
              state.session(id: selectedSessionID) != nil else {
            self.selectedSessionID = surfacedSessions.first?.id ?? state.sessions.first?.id
            return
        }
    }

    /// Applies startup discovery results on the main thread after background I/O completes.
    private func applyStartupDiscoveryPayload(_ payload: SessionDiscoveryCoordinator.StartupDiscoveryPayload) {
        discovery.applyStartupDiscoveryPayload(payload)

        // Apply hooks binary URL and update the installed copy if the app ships a newer version.
        hooks.hooksBinaryURL = payload.hooksBinaryURL
        hooks.updateHooksBinaryIfNeeded()

        // Auto-install missing hooks and usage bridge, then run health checks.
        let hooksBinaryLocated = payload.hooksBinaryURL != nil
        Task { @MainActor [weak self] in
            guard let self else { return }

            // Wait for all status reads to complete before checking install state.
            await self.hooks.refreshAllHookStatusAndWait()

            // Reconcile persisted intent with what is actually on disk. For
            // legacy users this records existing hooks as `.installed` and
            // marks first-launch as complete so onboarding does not appear
            // on upgrade. Must run after status reads and before any
            // install decision.
            self.hooks.migrateIntentStoreIfNeeded()
            defer { self.hooks.startHookConfigWatching() }

            // Pi and Oh My Pi load a runtime extension that talks to the
            // bridge socket directly, so they do not depend on the hooks
            // binary and are installed whether or not it was located.
            if self.hooks.shouldAutoInstall(.pi) { self.installPiExtension() }
            if self.hooks.shouldAutoInstall(.ohMyPi) { self.installOhMyPiExtension() }
            if self.hooks.shouldAutoInstall(.openCode) { self.installOpenCodePlugin() }

            // Everything below writes the hooks binary path into agent
            // config, so it only runs once the binary has been located.
            guard hooksBinaryLocated else { return }

            // Install only hooks the user has not explicitly opted out of.
            // `shouldAutoInstall` skips `.uninstalled` agents and agents
            // whose hooks are already present — it is the single checkpoint
            // that fixes #324.
            if self.hooks.shouldAutoInstall(.claudeCode) { self.installClaudeHooks() }
            if self.hooks.shouldAutoInstall(.codex) { self.installCodexHooks() }
            if self.hooks.shouldAutoInstall(.qoder) { self.installQoderHooks() }
            if self.hooks.shouldAutoInstall(.qwenCode) { self.installQwenCodeHooks() }
            if self.hooks.shouldAutoInstall(.factory) { self.installFactoryHooks() }
            if self.hooks.shouldAutoInstall(.codebuddy) { self.installCodebuddyHooks() }
            if self.hooks.shouldAutoInstall(.cursor) { self.installCursorHooks() }
            if self.hooks.shouldAutoInstall(.gemini) { self.installGeminiHooks() }
            if self.hooks.shouldAutoInstall(.kimi) { self.installKimiHooks() }
            if self.hooks.shouldAutoInstall(.grok) { self.installGrokHooks() }
            if self.hooks.shouldAutoInstall(.zcode) { self.installZcodeHooks() }
            if self.hooks.shouldAutoInstall(.hermes) { self.installHermesHooks() }
            if self.hooks.shouldAutoInstall(.antigravity) { self.installAntigravityHooks() }
            if self.hooks.shouldAutoInstall(.claudeUsageBridge) { self.installClaudeUsageBridge() }

            // Run health checks after install to detect stale paths, conflicts, etc.
            try? await Task.sleep(for: .milliseconds(500))
            await self.hooks.repairHooksIfNeeded()
            self.hooks.startHookConfigWatching()
        }

        // Reconcile attachments and start monitoring (requires sessions to be loaded).
        monitoring.reconcileSessionAttachments()
        monitoring.startMonitoringIfNeeded()
        discovery.syncAntigravityStatusMonitor(
            isAppRunning: ProcessMonitoringCoordinator.isAntigravityAppRunning()
        )
    }

    /// The closed panel ignores mouse events, so a phase flip that does not
    /// resize the pill can stay unpainted until the next hover. Schedule the
    /// flush after the current turn so it is not nested inside a SwiftUI update.
    private func publishClosedIslandIfPhaseChanged() {
        guard hasFinishedInit else { return }
        let currentClosedMode = islandClosedMode
        let previousClosedMode = lastObservedClosedMode ?? currentClosedMode
        lastObservedClosedMode = currentClosedMode
        playStartSoundIfNeeded(from: previousClosedMode, to: currentClosedMode)

        let sessionSignatures = state.sessions
            .map { "\($0.id)|\($0.phase.rawValue)|\($0.isProcessAlive)|\($0.isSessionEnded)|\($0.currentToolName ?? "")" }
            .sorted()
            .joined(separator: "\n")
        let signature = "\(currentClosedMode)|\(surfacedSessions.count)|\(islandClosedLabel() ?? "")|\(isUsageWarningTriggered)\n\(sessionSignatures)"
        guard signature != renderedPhaseSignature else { return }
        renderedPhaseSignature = signature
        closedIslandRevealTask?.cancel()
        closedIslandRevealTask = Task { @MainActor [weak self] in
            self?.overlay.revealClosedIslandModelChange()
        }
    }


    private var sessionBuckets: (primary: [AgentSession], overflow: [AgentSession]) {
        // Touch @Observable properties before checking the cache so SwiftUI
        // views reading derived properties after synchronizeSelection() still
        // register dependencies on future state or threshold changes.
        _ = state
        _ = completedStaleThreshold
        if let cached = _cachedSessionBuckets {
            return cached
        }
        let result = computeSessionBuckets()
        _cachedSessionBuckets = result
        return result
    }

    private func computeSessionBuckets() -> (primary: [AgentSession], overflow: [AgentSession]) {
        let now = Date.now
        let rankedSessions = state.sessions.sorted { lhs, rhs in
            let lhsScore = displayPriority(for: lhs, now: now)
            let rhsScore = displayPriority(for: rhs, now: now)

            if lhsScore == rhsScore {
                if lhs.islandActivityDate == rhs.islandActivityDate {
                    return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
                }

                return lhs.islandActivityDate > rhs.islandActivityDate
            }

            return lhsScore > rhsScore
        }

        var primary: [AgentSession] = []
        var claimedLiveAttachmentKeys: Set<String> = []

        for session in rankedSessions where session.isVisibleInIsland {
            guard !session.isSubagentSession else { continue }

            if let liveAttachmentKey = monitoring.liveAttachmentKey(for: session) {
                guard claimedLiveAttachmentKeys.insert(liveAttachmentKey).inserted else {
                    continue
                }
            }

            primary.append(session)
        }

        let primaryIDs = Set(primary.map(\.id))
        let overflow = rankedSessions.filter { !primaryIDs.contains($0.id) && !$0.isSubagentSession }
        return (primary, overflow)
    }

    private func displayPriority(for session: AgentSession, now: Date) -> Int {
        var score = 0

        let presence = session.islandPresence(at: now)

        if session.isProcessAlive {
            score += presence == .inactive ? 3_000 : 12_000
        } else if session.isDemoSession || session.phase.requiresAttention {
            score += 6_000
        }

        if session.phase.requiresAttention {
            score += 10_000
        }

        if session.currentToolName?.isEmpty == false {
            score += 6_000
        }

        if session.jumpTarget != nil {
            score += 4_000
        }

        switch session.phase {
        case .running:
            score += 2_000
        case .waitingForApproval:
            score += 1_500
        case .waitingForAnswer:
            score += 1_200
        case .completed:
            score += 600
        }

        if session.isStaleCompletedForIsland(at: now, threshold: completedStaleThreshold.seconds) {
            score -= 900
        }

        let age = now.timeIntervalSince(session.islandActivityDate)
        switch age {
        case ..<120:
            score += 500
        case ..<900:
            score += 250
        case ..<3_600:
            score += 120
        case ..<21_600:
            score += 40
        default:
            break
        }

        return score
    }

    private func describe(_ event: AgentEvent) -> String {
        switch event {
        case let .sessionStarted(payload):
            return "Session started: \(payload.title)"
        case let .activityUpdated(payload):
            return payload.summary
        case let .permissionRequested(payload):
            return payload.request.summary
        case let .questionAsked(payload):
            return payload.prompt.title
        case let .sessionCompleted(payload):
            return payload.summary
        case let .jumpTargetUpdated(payload):
            return "Jump target updated to \(payload.jumpTarget.terminalApp)."
        case let .sessionMetadataUpdated(payload):
            if let currentTool = payload.codexMetadata.currentTool {
                return "Codex is running \(currentTool)."
            }

            return payload.codexMetadata.lastAssistantMessage ?? "Codex session metadata updated."
        case let .claudeSessionMetadataUpdated(payload):
            if let currentTool = payload.claudeMetadata.currentTool {
                return "Claude is running \(currentTool)."
            }

            return payload.claudeMetadata.lastAssistantMessage ?? "Claude session metadata updated."
        case let .geminiSessionMetadataUpdated(payload):
            return payload.geminiMetadata.lastAssistantMessage ?? "Gemini session metadata updated."
        case let .openCodeSessionMetadataUpdated(payload):
            if let currentTool = payload.openCodeMetadata.currentTool {
                return "OpenCode is running \(currentTool)."
            }

            return payload.openCodeMetadata.lastAssistantMessage ?? "OpenCode session metadata updated."
        case let .cursorSessionMetadataUpdated(payload):
            if let currentTool = payload.cursorMetadata.currentTool {
                return "Cursor is running \(currentTool)."
            }

            return payload.cursorMetadata.lastAssistantMessage ?? "Cursor session metadata updated."
        case let .piSessionMetadataUpdated(payload):
            if let currentTool = payload.piMetadata.currentTool {
                return "\(state.session(id: payload.sessionID)?.tool.displayName ?? "Pi") is running \(currentTool)."
            }
            return payload.piMetadata.lastAssistantMessage ?? "Pi session metadata updated."
        case let .hermesSessionMetadataUpdated(payload):
            return payload.hermesMetadata.lastAssistantMessage ?? "Hermes session metadata updated."
        case let .antigravitySessionMetadataUpdated(payload):
            if let currentTool = payload.antigravityMetadata.currentTool {
                return "Antigravity is running \(currentTool)."
            }
            return payload.antigravityMetadata.lastAssistantMessage ?? "Antigravity session metadata updated."
        case let .grokSessionMetadataUpdated(payload):
            if let currentTool = payload.grokMetadata.currentTool {
                return "Grok is running \(currentTool)."
            }
            return payload.grokMetadata.lastAssistantMessage ?? "Grok session metadata updated."
        case let .sessionHeartbeat(payload):
            return "Heartbeat received for session \(payload.sessionID)."
        case let .actionableStateResolved(payload):
            return "Actionable state resolved for session \(payload.sessionID)."
        }
    }

    func quitApplication() {
        NSApplication.shared.terminate(nil)
    }

}

// MARK: - Hex color helpers

extension String {
    var normalizedHexColorString: String {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard raw.count == 6, raw.allSatisfy(\.isHexDigit) else { return "#6E9FFF" }
        return "#\(raw.uppercased())"
    }
}

extension Color {
    init?(hex: String) {
        let raw = String(hex.normalizedHexColorString.dropFirst())
        guard let value = Int(raw, radix: 16) else { return nil }
        let red = Double((value >> 16) & 0xFF) / 255
        let green = Double((value >> 8) & 0xFF) / 255
        let blue = Double(value & 0xFF) / 255
        self = Color(red: red, green: green, blue: blue)
    }

    var opaqueHexString: String? {
        guard let nsColor = NSColor(self).usingColorSpace(.deviceRGB) else { return nil }
        let r = Int(round(nsColor.redComponent * 255))
        let g = Int(round(nsColor.greenComponent * 255))
        let b = Int(round(nsColor.blueComponent * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

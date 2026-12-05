import Foundation
import Testing
@testable import OpenIslandApp
import OpenIslandCore

@MainActor
private final class NoopUsageHotKeyRegistrar: GlobalHotKeyRegistrar {
    func register(
        binding: GlobalShortcutBinding,
        handler: @escaping @MainActor @Sendable () -> Void
    ) -> Bool {
        true
    }

    func unregister() {}
}

@MainActor
@Suite(.serialized)
struct UsageDashboardAndAlertsTests {
    init() {
        [
            "usage.warning.thresholdPercent",
            "usage.warning.closedIsland",
            "app.showMenuBarUsage",
            "app.showCodexUsage",
        ].forEach(UserDefaults.standard.removeObject(forKey:))
    }

    @Test
    func usageWarningAndMenuBarSummaryRespondToThresholdAndCodexVisibility() {
        let model = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false },
            notificationSoundPlayer: { _, _ in },
            bridgeCommandSender: { _ in },
            globalHotKeyRegistrar: NoopUsageHotKeyRegistrar()
        )
        defer {
            [
                "usage.warning.thresholdPercent",
                "usage.warning.closedIsland",
                "app.showMenuBarUsage",
                "app.showCodexUsage",
            ].forEach(UserDefaults.standard.removeObject(forKey:))
        }

        // Defaults verified
        #expect(model.usageWarningThresholdPercent == 80)
        #expect(model.showUsageWarningOnClosedIsland == true)
        #expect(model.showMenuBarUsageItem == true)
        #expect(model.menuBarUsageSummaryText == "")
        #expect(model.highestUsagePercentage == nil)
        #expect(model.isUsageWarningTriggered == false)

        // Inject snapshots via coordinator
        model.hooks.claudeUsageSnapshot = ClaudeUsageSnapshot(
            fiveHour: ClaudeUsageWindow(usedPercentage: 62, resetsAt: nil),
            sevenDay: ClaudeUsageWindow(usedPercentage: 75, resetsAt: nil),
            cachedAt: .now
        )
        model.hooks.codexUsageSnapshot = CodexUsageSnapshot(
            sourceFilePath: "/tmp/rollout.jsonl",
            capturedAt: .now,
            planType: "plus",
            windows: [
                CodexUsageWindow(
                    key: "primary",
                    label: "5h",
                    usedPercentage: 86,
                    leftPercentage: 14,
                    windowMinutes: 300,
                    resetsAt: nil
                ),
            ]
        )

        model.showCodexUsage = false
        #expect(model.highestUsagePercentage == 75)
        #expect(model.isUsageWarningTriggered == false)
        #expect(model.menuBarUsageSummaryText == "62%")

        // With Codex visible, highest jumps to 86% and breaches 80% default threshold
        model.showCodexUsage = true
        #expect(model.highestUsagePercentage == 86)
        #expect(model.isUsageWarningTriggered == true)

        // Threshold 90 clears warning; closed-island toggle off also clears warning; threshold 0 disables
        model.usageWarningThresholdPercent = 90
        #expect(model.isUsageWarningTriggered == false)

        model.usageWarningThresholdPercent = 70
        #expect(model.isUsageWarningTriggered == true)

        model.showUsageWarningOnClosedIsland = false
        #expect(model.isUsageWarningTriggered == false)

        model.showUsageWarningOnClosedIsland = true
        model.usageWarningThresholdPercent = 0
        #expect(model.isUsageWarningTriggered == false)

        // When only Codex has a snapshot and showCodexUsage is enabled, menu bar falls back to Codex
        model.hooks.claudeUsageSnapshot = nil
        #expect(model.menuBarUsageSummaryText == "86%")
    }

    @Test
    func usageSettingsDefaultsPersistAcrossReload() {
        let model = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false },
            notificationSoundPlayer: { _, _ in },
            bridgeCommandSender: { _ in },
            globalHotKeyRegistrar: NoopUsageHotKeyRegistrar()
        )
        defer {
            [
                "usage.warning.thresholdPercent",
                "usage.warning.closedIsland",
                "app.showMenuBarUsage",
                "app.showCodexUsage",
            ].forEach(UserDefaults.standard.removeObject(forKey:))
        }

        model.usageWarningThresholdPercent = 90
        model.showUsageWarningOnClosedIsland = false
        model.showMenuBarUsageItem = false

        let reloaded = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false },
            notificationSoundPlayer: { _, _ in },
            bridgeCommandSender: { _ in },
            globalHotKeyRegistrar: NoopUsageHotKeyRegistrar()
        )
        #expect(reloaded.usageWarningThresholdPercent == 90)
        #expect(reloaded.showUsageWarningOnClosedIsland == false)
        #expect(reloaded.showMenuBarUsageItem == false)
    }
}

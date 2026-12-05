import AppKit
import SwiftUI

@MainActor
final class OpenIslandAppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private let harnessLaunchConfiguration = HarnessLaunchConfiguration()
    private let launchedAt = Date()
    private lazy var harnessRuntimeMonitor = HarnessRuntimeMonitor(launchedAt: launchedAt)

    func applicationDidFinishLaunching(_ notification: Notification) {
        ProcessInfo.processInfo.disableAutomaticTermination(
            "Open Island should remain active while monitoring local agent sessions."
        )
        ProcessInfo.processInfo.disableSuddenTermination()
        NSApp.setActivationPolicy(model.showDockIcon ? .regular : .accessory)
        harnessRuntimeMonitor.recordMilestone("applicationDidFinishLaunching")

        DispatchQueue.main.async { [self] in
            harnessRuntimeMonitor.recordMilestone("bootstrapStarted")
            model.harnessRuntimeMonitor = harnessRuntimeMonitor
            harnessRuntimeMonitor.recordLog(model.lastActionMessage)

            model.ignoresPointerExitDuringHarness = harnessLaunchConfiguration.scenario != nil
            model.disablesOverlayEventMonitoringDuringHarness =
                harnessLaunchConfiguration.disablesOverlayEventMonitoring
            model.startIfNeeded(
                startBridge: harnessLaunchConfiguration.shouldStartBridge,
                shouldPerformBootAnimation: harnessLaunchConfiguration.shouldPerformBootAnimation,
                loadRuntimeState: harnessLaunchConfiguration.scenario == nil
            )
            harnessRuntimeMonitor.recordMilestone("modelStarted")

            if let scenario = harnessLaunchConfiguration.scenario {
                model.loadDebugSnapshot(
                    scenario.snapshot(),
                    presentOverlay: harnessLaunchConfiguration.presentOverlay
                )
            }

            // Hide all windows on launch — settings opens on demand only.
            OpenIslandAppDelegate.hideAllAppWindows()

            harnessRuntimeMonitor.recordMilestone("bootstrapCompleted")

            if let captureDelay = harnessLaunchConfiguration.captureDelay,
               harnessLaunchConfiguration.artifactDirectoryURL != nil {
                harnessRuntimeMonitor.recordMilestone(
                    "captureScheduled",
                    message: String(format: "%.3fs", captureDelay)
                )
                DispatchQueue.main.asyncAfter(deadline: .now() + captureDelay) { [self] in
                    harnessRuntimeMonitor.recordMilestone("captureStarted")
                    try? HarnessArtifactRecorder.record(
                        configuration: harnessLaunchConfiguration,
                        model: model,
                        launchedAt: launchedAt,
                        runtimeMonitor: harnessRuntimeMonitor
                    )
                }
            }

            if let autoExitAfter = harnessLaunchConfiguration.autoExitAfter {
                harnessRuntimeMonitor.recordMilestone(
                    "autoExitScheduled",
                    message: String(format: "%.3fs", autoExitAfter)
                )
                DispatchQueue.main.asyncAfter(deadline: .now() + autoExitAfter) {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    private static func hideAllAppWindows() {
        for window in NSApp.windows {
            window.orderOut(nil)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        model.showSettings()
        return false
    }
}

@main
struct OpenIslandApp: App {
    @NSApplicationDelegateAdaptor(OpenIslandAppDelegate.self)
    private var appDelegate

    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Open Island Settings", id: "settings") {
            SettingsWindowContent(model: appDelegate.model)
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    openWindow(id: "settings")
                    appDelegate.model.showSettings()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }

        MenuBarExtra(
            isInserted: Binding(
                get: { appDelegate.model.showMenuBarUsageItem },
                set: { appDelegate.model.showMenuBarUsageItem = $0 }
            )
        ) {
            MenuBarUsagePopover(model: appDelegate.model)
        } label: {
            MenuBarUsageLabel(model: appDelegate.model)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuBarUsageLabel: View {
    var model: AppModel

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: model.isUsageWarningTriggered ? "exclamationmark.triangle.fill" : "gauge.with.dots.needle.67percent")
            if !model.menuBarUsageSummaryText.isEmpty {
                Text(model.menuBarUsageSummaryText)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
            }
        }
    }
}

private struct MenuBarUsagePopover: View {
    var model: AppModel

    private var lang: LanguageManager { model.lang }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(lang.t("menubar.title"))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button {
                    model.refreshAllUsage()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.plain)
                .help(lang.t("menubar.refresh"))
            }

            Divider()

            if let claude = model.claudeUsageSnapshot, !claude.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Claude Code")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    if let fiveHour = claude.fiveHour {
                        quotaMeterRow(label: "5h", percentage: fiveHour.usedPercentage)
                    }
                    if let sevenDay = claude.sevenDay {
                        quotaMeterRow(label: "7d", percentage: sevenDay.usedPercentage)
                    }
                }
            }

            if model.showCodexUsage, let codex = model.codexUsageSnapshot, !codex.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("Codex")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        if let plan = codex.planType {
                            Text(plan)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    ForEach(codex.windows) { window in
                        quotaMeterRow(label: window.label, percentage: window.usedPercentage)
                    }
                }
            }

            if let analytics = model.usageAnalyticsSnapshot {
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(lang.t("usage.dashboard.windowTotal", analytics.windowDays))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(UsageFormatting.tokenCount(analytics.total.totalTokens))
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    }
                    Spacer()
                    Text(UsageFormatting.currencyUSD(analytics.total.estimatedCostUSD))
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(.teal)
                }
            }

            Divider()

            VStack(spacing: 4) {
                popoverActionButton(lang.t("menubar.toggleIsland"), systemImage: "macwindow") {
                    model.toggleOverlay()
                }
                popoverActionButton(lang.t("menubar.openDashboard"), systemImage: "chart.bar.xaxis") {
                    model.showUsageDashboard()
                }
                popoverActionButton(lang.t("settings.about.quitApp"), systemImage: "power", role: .destructive) {
                    model.quitApplication()
                }
            }
        }
        .padding(12)
        .frame(width: 260)
    }

    private func quotaMeterRow(label: String, percentage: Double) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .frame(width: 28, alignment: .leading)
            ProgressView(value: min(100, max(0, percentage)), total: 100)
                .tint(percentage >= 90 ? .red : (percentage >= 70 ? .orange : .green))
            Text("\(Int(percentage.rounded()))%")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .frame(width: 36, alignment: .trailing)
        }
    }

    private func popoverActionButton(
        _ title: String,
        systemImage: String,
        role: ButtonRole? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(role: role, action: action) {
            HStack {
                Label(title, systemImage: systemImage)
                    .font(.system(size: 12))
                Spacer()
            }
            .contentShape(Rectangle())
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
        }
        .buttonStyle(.plain)
    }
}

/// Refreshes the `openWindow` registration each time the settings
/// window opens, keeping the closure current after window recreation.
private struct SettingsWindowContent: View {
    var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        SettingsView(model: model)
            .onAppear {
                model.openSettingsWindow = { [openWindow] in
                    openWindow(id: "settings")
                }
            }
    }
}

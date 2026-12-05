import SwiftUI
import AppKit
import ApplicationServices
import OpenIslandCore

// MARK: - Settings tabs

enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case setup
    case display
    case sound
    case appearance
    case usage
    case watch
    case shortcuts
    case lab
    case about

    var id: String { rawValue }

    func label(_ lang: LanguageManager) -> String {
        switch self {
        case .general:    lang.t("settings.tab.general")
        case .setup:      lang.t("settings.tab.setup")
        case .appearance: lang.t("settings.tab.appearance")
        case .display:    lang.t("settings.tab.display")
        case .sound:      lang.t("settings.tab.sound")
        case .usage:      lang.t("settings.tab.usage")
        case .watch:      lang.t("settings.tab.watch")
        case .shortcuts:  lang.t("settings.tab.shortcuts")
        case .lab:        lang.t("settings.tab.lab")
        case .about:      lang.t("settings.tab.about")
        }
    }

    var icon: String {
        switch self {
        case .general:    "gearshape.fill"
        case .setup:      "arrow.down.circle.fill"
        case .appearance: "paintbrush.fill"
        case .display:    "textformat.size"
        case .sound:      "speaker.wave.2.fill"
        case .usage:      "chart.bar.xaxis"
        case .watch:      "applewatch"
        case .shortcuts:  "keyboard.fill"
        case .lab:        "flask.fill"
        case .about:      "info.circle.fill"
        }
    }

    var iconColor: Color {
        switch self {
        case .general:    .gray
        case .setup:      .orange
        case .appearance: .purple
        case .display:    .blue
        case .sound:      .green
        case .usage:      .teal
        case .watch:      .cyan
        case .shortcuts:  .gray
        case .lab:        .pink
        case .about:      .blue
        }
    }

    var section: SettingsSection {
        switch self {
        case .general, .setup, .display, .sound, .appearance, .usage, .watch: .system
        case .shortcuts, .lab:                                        .advanced
        case .about:                                                  .app
        }
    }
}

enum SettingsSection: String, CaseIterable {
    case system
    case advanced
    case app

    func header(_ lang: LanguageManager) -> String {
        switch self {
        case .system:   lang.t("settings.section.system")
        case .advanced: lang.t("settings.section.advanced")
        case .app:      "Open Island"
        }
    }

    var tabs: [SettingsTab] {
        SettingsTab.allCases.filter { $0.section == self }
    }
}

// MARK: - Root settings view

struct SettingsView: View {
    var model: AppModel
    @State private var selectedTab: SettingsTab = .general

    private var lang: LanguageManager { model.lang }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
        } detail: {
            detailView
        }
        .frame(minWidth: 680, idealWidth: 780, minHeight: 480, idealHeight: 560)
        .preferredColorScheme(.dark)
        .onReceive(NotificationCenter.default.publisher(for: .openIslandSelectSetupTab)) { _ in
            selectedTab = .setup
        }
        .onReceive(NotificationCenter.default.publisher(for: .openIslandSelectUsageTab)) { _ in
            selectedTab = .usage
        }
    }

    // MARK: Sidebar

    @ViewBuilder
    private var sidebar: some View {
        List(selection: $selectedTab) {
            ForEach(SettingsSection.allCases, id: \.self) { section in
                Section(section.header(lang)) {
                    ForEach(section.tabs) { tab in
                        Label {
                            Text(tab.label(lang))
                        } icon: {
                            Image(systemName: tab.icon)
                                .foregroundStyle(tab.iconColor)
                        }
                        .tag(tab)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    // MARK: Detail

    @ViewBuilder
    private var detailView: some View {
        ZStack(alignment: .topTrailing) {
            switch selectedTab {
            case .general:
                GeneralSettingsPane(model: model)
            case .setup:
                SetupSettingsPane(model: model)
            case .appearance:
                AppearanceSettingsPane(model: model)
            case .usage:
                UsageSettingsPane(model: model)
            case .display:
                DisplaySettingsPane(model: model)
            case .sound:
                SoundSettingsPane(model: model)
            case .watch:
                WatchSettingsPane(model: model)
            case .shortcuts:
                ShortcutsSettingsPane(model: model)
            case .lab:
                LabsSettingsPane(model: model)
            case .about:
                AboutSettingsPane(model: model)
            }

            if model.updateChecker.hasUpdate, let version = model.updateChecker.latestVersion {
                UpdateBanner(version: version, lang: lang) {
                    model.updateChecker.checkForUpdates()
                }
                .padding(.top, 8)
                .padding(.trailing, 16)
            }
        }
    }
}

// MARK: - General

struct GeneralSettingsPane: View {
    var model: AppModel

    private var lang: LanguageManager { model.lang }

    var body: some View {
        Form {
            Section(lang.t("settings.section.system")) {
                Toggle(lang.t("settings.general.launchAtLogin"), isOn: Binding(
                    get: { model.launchAtLoginEnabled },
                    set: { model.launchAtLoginEnabled = $0 }
                ))

                Picker(lang.t("settings.general.monitor"), selection: Binding(
                    get: { model.overlayDisplaySelectionID },
                    set: { model.overlayDisplaySelectionID = $0 }
                )) {
                    Text(lang.t("settings.general.automatic")).tag(OverlayDisplayOption.automaticID)
                    ForEach(model.overlayDisplayOptions) { option in
                        Text(option.title)
                            .tag(option.id)
                            .disabled(!option.isAvailable)
                    }
                }
            }

            Section(lang.t("settings.general.language")) {
                Picker(lang.t("settings.general.language"), selection: Binding(
                    get: { lang.language },
                    set: { lang.language = $0 }
                )) {
                    Text(lang.t("settings.general.languageSystem")).tag(LanguageManager.AppLanguage.system)
                    Text(lang.t("settings.general.languageEnglish")).tag(LanguageManager.AppLanguage.en)
                    Text(lang.t("settings.general.languageChinese")).tag(LanguageManager.AppLanguage.zhHans)
                    Text(lang.t("settings.general.languageTraditionalChinese")).tag(LanguageManager.AppLanguage.zhHant)
                }
            }

            Section(lang.t("settings.general.behavior")) {
                Toggle(lang.t("settings.general.keepOpenUntilDecision"), isOn: Binding(
                    get: { model.keepNotchOpenUntilDecision },
                    set: { model.keepNotchOpenUntilDecision = $0 }
                ))
                Toggle(lang.t("settings.general.showDockIcon"), isOn: Binding(
                    get: { model.showDockIcon },
                    set: { model.showDockIcon = $0 }
                ))
                Toggle(lang.t("settings.general.hapticFeedback"), isOn: Binding(
                    get: { model.hapticFeedbackEnabled },
                    set: { model.hapticFeedbackEnabled = $0 }
                ))
                Toggle(lang.t("settings.general.completionReply"), isOn: Binding(
                    get: { model.completionReplyEnabled },
                    set: { model.completionReplyEnabled = $0 }
                ))
                Toggle(lang.t("settings.general.suppressFrontmostNotifications"), isOn: Binding(
                    get: { model.suppressFrontmostNotifications },
                    set: { model.suppressFrontmostNotifications = $0 }
                ))
                Picker(lang.t("settings.general.idleTimeout"), selection: Binding(
                    get: { model.idleSessionCleanupInterval },
                    set: { model.idleSessionCleanupInterval = $0 }
                )) {
                    ForEach(IdleSessionCleanupInterval.allCases) { option in
                        Text(lang.t(option.localizationKey)).tag(option)
                    }
                }
            }

            Section {
                Toggle(lang.t("settings.quietScenes.screenLock"), isOn: Binding(
                    get: { model.quietScenes.quietWhenScreenLockedOrAsleep },
                    set: { model.quietScenes.quietWhenScreenLockedOrAsleep = $0 }
                ))
                Toggle(lang.t("settings.quietScenes.screenShare"), isOn: Binding(
                    get: { model.quietScenes.quietWhenScreenSharing },
                    set: { model.quietScenes.quietWhenScreenSharing = $0 }
                ))
            } header: {
                Text(lang.t("settings.quietScenes.section"))
            } footer: {
                Text(lang.t("settings.quietScenes.footer"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker(lang.t("settings.attentionReminder.delay"), selection: Binding(
                    get: { model.attentionReminderDelay },
                    set: { model.attentionReminderDelay = $0 }
                )) {
                    ForEach(AttentionReminderDelay.allCases) { option in
                        Text(lang.t(option.localizationKey)).tag(option)
                    }
                }

                if model.attentionReminderDelay != .off {
                    Toggle(lang.t("settings.attentionReminder.needsResponse"), isOn: Binding(
                        get: { model.attentionReminderIncludesNeedsResponse },
                        set: { model.attentionReminderIncludesNeedsResponse = $0 }
                    ))
                    Toggle(lang.t("settings.attentionReminder.completedTasks"), isOn: Binding(
                        get: { model.attentionReminderIncludesCompletedTasks },
                        set: { model.attentionReminderIncludesCompletedTasks = $0 }
                    ))
                }
            } header: {
                Text(lang.t("settings.attentionReminder.section"))
            } footer: {
                Text(lang.t("settings.attentionReminder.footer"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

        }
        .formStyle(.grouped)
        .navigationTitle(lang.t("settings.tab.general"))
    }
}

// MARK: - Display

struct DisplaySettingsPane: View {
    var model: AppModel

    private var lang: LanguageManager { model.lang }

    var body: some View {
        Form {
            Section(lang.t("settings.display.monitor")) {
                Picker(lang.t("settings.display.position"), selection: Binding(
                    get: { model.overlayDisplaySelectionID },
                    set: { model.overlayDisplaySelectionID = $0 }
                )) {
                    Text(lang.t("settings.general.automatic")).tag(OverlayDisplayOption.automaticID)
                    ForEach(model.overlayDisplayOptions) { option in
                        Text(option.title)
                            .tag(option.id)
                            .disabled(!option.isAvailable)
                    }
                }
            }

            if let diag = model.overlayPlacementDiagnostics {
                Section(lang.t("settings.display.diagnostics")) {
                    LabeledContent(lang.t("settings.display.currentScreen"), value: diag.targetScreenName)
                    LabeledContent(lang.t("settings.display.layoutMode"), value: diag.modeDescription)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(lang.t("settings.tab.display"))
    }
}

// MARK: - Sound

struct SoundSettingsPane: View {
    var model: AppModel

    private var lang: LanguageManager { model.lang }

    private var availableSystemSounds: [String] {
        NotificationSoundService.availableSystemSounds()
    }

    private var isPixelOxSelected: Bool {
        model.selectedSoundName == NotificationSoundService.pixelOxSoundName
    }

    var body: some View {
        Form {
            Section(lang.t("settings.sound.notifications")) {
                Toggle(lang.t("settings.sound.mute"), isOn: Binding(
                    get: { model.isSoundMuted },
                    set: { _ in model.toggleSoundMuted() }
                ))

                Toggle(lang.t("settings.sound.startKeyTap"), isOn: Binding(
                    get: { model.isStartSoundEnabled },
                    set: { next in
                        model.isStartSoundEnabled = next
                        if next && !model.effectiveSoundMuted {
                            NotificationSoundService.play(
                                event: .start,
                                soundName: NotificationSoundService.pixelOxSoundName
                            )
                        }
                    }
                ))
                .disabled(!isPixelOxSelected)
            }

            Section {
                Toggle(lang.t("settings.sound.quietHours.enable"), isOn: Binding(
                    get: { model.quietScenes.quietHoursSchedule.isEnabled },
                    set: { model.quietScenes.quietHoursSchedule.isEnabled = $0 }
                ))

                if model.quietScenes.quietHoursSchedule.isEnabled {
                    DatePicker(
                        lang.t("settings.sound.quietHours.start"),
                        selection: Binding(
                            get: { Self.dateFromMinutes(model.quietScenes.quietHoursSchedule.startMinutes) },
                            set: { model.quietScenes.quietHoursSchedule.startMinutes = Self.minutesFromDate($0) }
                        ),
                        displayedComponents: .hourAndMinute
                    )

                    DatePicker(
                        lang.t("settings.sound.quietHours.end"),
                        selection: Binding(
                            get: { Self.dateFromMinutes(model.quietScenes.quietHoursSchedule.endMinutes) },
                            set: { model.quietScenes.quietHoursSchedule.endMinutes = Self.minutesFromDate($0) }
                        ),
                        displayedComponents: .hourAndMinute
                    )

                    if model.quietScenes.quietHoursSchedule.contains(date: .now) {
                        Label(lang.t("settings.sound.quietHours.activeNow"), systemImage: "moon.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text(lang.t("settings.sound.quietHours.section"))
            } footer: {
                Text(lang.t("settings.sound.quietHours.footer"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Section(lang.t("settings.sound.theme")) {
                Button {
                    model.selectedSoundName = NotificationSoundService.pixelOxSoundName
                    NotificationSoundService.play(
                        event: .completed,
                        soundName: NotificationSoundService.pixelOxSoundName
                    )
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(lang.t("settings.sound.pixelOx.title"))
                                .foregroundStyle(.primary)
                            Text(lang.t("settings.sound.pixelOx.subtitle"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if isPixelOxSelected {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.blue)
                                .fontWeight(.semibold)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                HStack(spacing: 8) {
                    themePreviewButton(
                        title: lang.t("settings.sound.preview.start"),
                        event: .start
                    )
                    themePreviewButton(
                        title: lang.t("settings.sound.preview.waiting"),
                        event: .waiting
                    )
                    themePreviewButton(
                        title: lang.t("settings.sound.preview.completed"),
                        event: .completed
                    )
                }
                .padding(.vertical, 2)
            }

            Section(lang.t("settings.sound.selectSound")) {
                ForEach(availableSystemSounds, id: \.self) { name in
                    Button {
                        model.selectedSoundName = name
                        NotificationSoundService.play(name)
                    } label: {
                        HStack {
                            Text(name)
                                .foregroundStyle(.primary)
                            Spacer()
                            if name == model.selectedSoundName {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.blue)
                                    .fontWeight(.semibold)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(lang.t("settings.tab.sound"))
    }

    private func themePreviewButton(title: String, event: NotificationSoundEvent) -> some View {
        Button {
            model.selectedSoundName = NotificationSoundService.pixelOxSoundName
            NotificationSoundService.play(
                event: event,
                soundName: NotificationSoundService.pixelOxSoundName
            )
        } label: {
            Label(title, systemImage: "play.fill")
                .font(.caption)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private static func dateFromMinutes(_ value: Int) -> Date {
        Calendar.current.date(
            bySettingHour: value / 60,
            minute: value % 60,
            second: 0,
            of: .now
        ) ?? .now
    }

    private static func minutesFromDate(_ date: Date) -> Int {
        let components = Calendar.current.dateComponents([.hour, .minute], from: date)
        let total = (components.hour ?? 0) * 60 + (components.minute ?? 0)
        return SoundQuietHoursSchedule.normalizedMinutes(total)
    }
}

// MARK: - About

struct AboutSettingsPane: View {
    var model: AppModel

    private var lang: LanguageManager { model.lang }
    private let primaryInk = Color.white.opacity(0.94)

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)

                Text(lang.t("app.name"))
                    .font(.title.bold())

                Text(lang.t("app.description"))
                    .foregroundStyle(.secondary)

                if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
                    Text(lang.t("settings.about.version", version))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.top, 24)
            .padding(.bottom, 20)

            Divider()

            Form {
                Section {
                    aboutActionRow(
                        title: lang.t("settings.about.checkForUpdates"),
                        systemImage: "arrow.triangle.2.circlepath",
                        tint: primaryInk,
                        action: {
                            model.updateChecker.checkForUpdates()
                        }
                    )
                    .disabled(!model.updateChecker.canCheckForUpdates)
                    .opacity(model.updateChecker.canCheckForUpdates ? 1 : 0.55)
                    .accessibilityIdentifier("settings.about.checkForUpdates")
                }

                Section {
                    aboutActionRow(
                        title: lang.t("settings.about.quitApp"),
                        systemImage: "rectangle.portrait.and.arrow.right",
                        tint: Color(red: 1.0, green: 0.29, blue: 0.29),
                        action: {
                            model.quitApplication()
                        }
                    )
                    .accessibilityIdentifier("settings.about.quitApp")
                }
            }
            .formStyle(.grouped)

            Spacer()
        }
        .frame(maxWidth: .infinity)
        .navigationTitle(lang.t("settings.tab.about"))
    }

    private func aboutActionRow(
        title: String,
        systemImage: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18, alignment: .leading)

                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))

                Spacer()
            }
            .foregroundStyle(tint)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Setup

struct SetupSettingsPane: View {
    var model: AppModel

    @State private var confirmingUninstallClaude = false
    @State private var confirmingUninstallCodex = false
    @State private var confirmingUninstallOpenCode = false
    @State private var confirmingUninstallQoder = false
    @State private var confirmingUninstallQwenCode = false
    @State private var confirmingUninstallFactory = false
    @State private var confirmingUninstallCodebuddy = false
    @State private var confirmingUninstallCursor = false
    @State private var confirmingUninstallGemini = false
    @State private var confirmingUninstallKimi = false
    @State private var confirmingUninstallGrok = false
    @State private var confirmingUninstallZcode = false
    @State private var confirmingUninstallPi = false
    @State private var confirmingUninstallOhMyPi = false
    @State private var confirmingUninstallHermes = false
    @State private var confirmingUninstallAntigravity = false
    @State private var accessibilityTrusted = AXIsProcessTrusted()
    @State private var confirmingUninstallClaudeUsage = false
    @State private var newCustomHostedAppName = ""

    private var lang: LanguageManager { model.lang }

    var body: some View {
        Form {
            if !model.hasAnyInstalledAgent {
                emptyStateBanner
            }

            if !model.codexUntrustedEvents.isEmpty {
                codexTrustBanner
            }

            if let restoredAgentName = model.hookWatcherRestoredMessage {
                hookWatcherRestoredBanner(agentName: restoredAgentName)
            }

            if !model.rateLimitedHookAgents.isEmpty {
                hookWatcherRateLimitedBanner
            }

            configDirectoriesSection
            hostedAppsSection

            Section(lang.t("setup.section.hooks")) {
                hookRow(
                    name: "Claude Code",
                    installed: model.claudeHooksInstalled,
                    busy: model.isClaudeHookSetupBusy,
                    configLocationURL: model.claudeHookStatus?.settingsURL,
                    installAction: { model.installClaudeHooks() },
                    uninstallAction: { confirmingUninstallClaude = true }
                )
                .alert(lang.t("settings.general.uninstallConfirmTitle"), isPresented: $confirmingUninstallClaude) {
                    Button(lang.t("settings.general.uninstallConfirmAction"), role: .destructive) {
                        model.uninstallClaudeHooks()
                    }
                    Button(lang.t("settings.general.cancel"), role: .cancel) {}
                } message: {
                    Text(lang.t("settings.general.uninstallConfirmMessage.claude"))
                }

                hookRow(
                    name: "Codex",
                    installed: model.codexHooksInstalled,
                    busy: model.isCodexSetupBusy,
                    configLocationURL: codexHookConfigURL,
                    installAction: { model.installCodexHooks() },
                    uninstallAction: { confirmingUninstallCodex = true }
                )
                .alert(lang.t("settings.general.uninstallConfirmTitle"), isPresented: $confirmingUninstallCodex) {
                    Button(lang.t("settings.general.uninstallConfirmAction"), role: .destructive) {
                        model.uninstallCodexHooks()
                    }
                    Button(lang.t("settings.general.cancel"), role: .cancel) {}
                } message: {
                    Text(lang.t("settings.general.uninstallConfirmMessage.codex"))
                }

                hookRow(
                    name: "OpenCode",
                    installed: model.openCodePluginInstalled,
                    updateAvailable: !model.openCodePluginCurrent,
                    busy: model.isOpenCodeSetupBusy,
                    requiresBinary: false,
                    configLocationURL: model.openCodePluginStatus?.configURL,
                    installAction: { model.installOpenCodePlugin() },
                    uninstallAction: { confirmingUninstallOpenCode = true }
                )
                .alert(lang.t("settings.general.uninstallConfirmTitle"), isPresented: $confirmingUninstallOpenCode) {
                    Button(lang.t("settings.general.uninstallConfirmAction"), role: .destructive) {
                        model.uninstallOpenCodePlugin()
                    }
                    Button(lang.t("settings.general.cancel"), role: .cancel) {}
                } message: {
                    Text("This will remove the Open Island plugin from ~/.config/opencode/plugins/.")
                }

                hookRow(
                    name: "Qoder",
                    installed: model.qoderHooksInstalled,
                    busy: model.isQoderHookSetupBusy,
                    configLocationURL: model.qoderHookStatus?.settingsURL,
                    installAction: { model.installQoderHooks() },
                    uninstallAction: { confirmingUninstallQoder = true }
                )
                .alert(lang.t("settings.general.uninstallConfirmTitle"), isPresented: $confirmingUninstallQoder) {
                    Button(lang.t("settings.general.uninstallConfirmAction"), role: .destructive) {
                        model.uninstallQoderHooks()
                    }
                    Button(lang.t("settings.general.cancel"), role: .cancel) {}
                } message: {
                    Text("This will remove Open Island hooks from ~/.qoder/settings.json.")
                }

                hookRow(
                    name: "Qwen Code",
                    installed: model.qwenCodeHooksInstalled,
                    busy: model.isQwenCodeHookSetupBusy,
                    configLocationURL: model.qwenCodeHookStatus?.settingsURL,
                    installAction: { model.installQwenCodeHooks() },
                    uninstallAction: { confirmingUninstallQwenCode = true }
                )
                .alert(lang.t("settings.general.uninstallConfirmTitle"), isPresented: $confirmingUninstallQwenCode) {
                    Button(lang.t("settings.general.uninstallConfirmAction"), role: .destructive) {
                        model.uninstallQwenCodeHooks()
                    }
                    Button(lang.t("settings.general.cancel"), role: .cancel) {}
                } message: {
                    Text("This will remove Open Island hooks from ~/.qwen/settings.json.")
                }

                hookRow(
                    name: "Factory",
                    installed: model.factoryHooksInstalled,
                    busy: model.isFactoryHookSetupBusy,
                    configLocationURL: model.factoryHookStatus?.settingsURL,
                    installAction: { model.installFactoryHooks() },
                    uninstallAction: { confirmingUninstallFactory = true }
                )
                .alert(lang.t("settings.general.uninstallConfirmTitle"), isPresented: $confirmingUninstallFactory) {
                    Button(lang.t("settings.general.uninstallConfirmAction"), role: .destructive) {
                        model.uninstallFactoryHooks()
                    }
                    Button(lang.t("settings.general.cancel"), role: .cancel) {}
                } message: {
                    Text("This will remove Open Island hooks from ~/.factory/settings.json.")
                }

                hookRow(
                    name: "CodeBuddy",
                    installed: model.codebuddyHooksInstalled,
                    busy: model.isCodebuddyHookSetupBusy,
                    configLocationURL: model.codebuddyHookStatus?.settingsURL,
                    installAction: { model.installCodebuddyHooks() },
                    uninstallAction: { confirmingUninstallCodebuddy = true }
                )
                .alert(lang.t("settings.general.uninstallConfirmTitle"), isPresented: $confirmingUninstallCodebuddy) {
                    Button(lang.t("settings.general.uninstallConfirmAction"), role: .destructive) {
                        model.uninstallCodebuddyHooks()
                    }
                    Button(lang.t("settings.general.cancel"), role: .cancel) {}
                } message: {
                    Text("This will remove Open Island hooks from ~/.codebuddy/settings.json.")
                }

                hookRow(
                    name: "Cursor",
                    installed: model.cursorHooksInstalled,
                    busy: model.isCursorHookSetupBusy,
                    requiresBinary: true,
                    configLocationURL: model.cursorHookStatus?.hooksURL,
                    installAction: { model.installCursorHooks() },
                    uninstallAction: { confirmingUninstallCursor = true }
                )
                .alert(lang.t("settings.general.uninstallConfirmTitle"), isPresented: $confirmingUninstallCursor) {
                    Button(lang.t("settings.general.uninstallConfirmAction"), role: .destructive) {
                        model.uninstallCursorHooks()
                    }
                    Button(lang.t("settings.general.cancel"), role: .cancel) {}
                } message: {
                    Text("This will remove the Open Island hooks from ~/.cursor/hooks.json.")
                }

                hookRow(
                    name: "Gemini CLI",
                    installed: model.geminiHooksInstalled,
                    busy: model.isGeminiHookSetupBusy,
                    configLocationURL: geminiHookConfigURL,
                    installAction: { model.installGeminiHooks() },
                    uninstallAction: { confirmingUninstallGemini = true }
                )
                .alert(lang.t("settings.general.uninstallConfirmTitle"), isPresented: $confirmingUninstallGemini) {
                    Button(lang.t("settings.general.uninstallConfirmAction"), role: .destructive) {
                        model.uninstallGeminiHooks()
                    }
                    Button(lang.t("settings.general.cancel"), role: .cancel) {}
                } message: {
                    Text("This will remove Open Island hooks from ~/.gemini/settings.json.")
                }

                hookRow(
                    name: "Kimi CLI",
                    installed: model.kimiHooksInstalled,
                    busy: model.isKimiHookSetupBusy,
                    configLocationURL: model.kimiHookStatus?.configURL,
                    installAction: { model.installKimiHooks() },
                    uninstallAction: { confirmingUninstallKimi = true }
                )
                .alert(lang.t("settings.general.uninstallConfirmTitle"), isPresented: $confirmingUninstallKimi) {
                    Button(lang.t("settings.general.uninstallConfirmAction"), role: .destructive) {
                        model.uninstallKimiHooks()
                    }
                    Button(lang.t("settings.general.cancel"), role: .cancel) {}
                } message: {
                    Text("This will remove Open Island hooks from ~/.kimi/config.toml.")
                }

                hookRow(
                    name: "Grok Build",
                    installed: model.grokHooksInstalled,
                    busy: model.isGrokHookSetupBusy,
                    requiresBinary: true,
                    configLocationURL: model.grokHookStatus?.hooksURL,
                    installAction: { model.installGrokHooks() },
                    uninstallAction: { confirmingUninstallGrok = true }
                )
                .alert(lang.t("settings.general.uninstallConfirmTitle"), isPresented: $confirmingUninstallGrok) {
                    Button(lang.t("settings.general.uninstallConfirmAction"), role: .destructive) {
                        model.uninstallGrokHooks()
                    }
                    Button(lang.t("settings.general.cancel"), role: .cancel) {}
                } message: {
                    Text("This will remove Open Island hooks from ~/.grok/hooks/open-island.json.")
                }

                hookRow(
                    name: "ZCode",
                    installed: model.zcodeHooksInstalled,
                    busy: model.isZcodeHookSetupBusy,
                    configLocationURL: model.zcodeHookStatus?.configURL,
                    installAction: { model.installZcodeHooks() },
                    uninstallAction: { confirmingUninstallZcode = true }
                )
                .alert(lang.t("settings.general.uninstallConfirmTitle"), isPresented: $confirmingUninstallZcode) {
                    Button(lang.t("settings.general.uninstallConfirmAction"), role: .destructive) {
                        model.uninstallZcodeHooks()
                    }
                    Button(lang.t("settings.general.cancel"), role: .cancel) {}
                } message: {
                    Text("This will remove Open Island hooks from ~/.zcode/cli/config.json.")
                }

                hookRow(
                    name: "Pi",
                    installed: model.piExtensionInstalled,
                    busy: model.isPiSetupBusy,
                    requiresBinary: false,
                    configLocationURL: model.piExtensionStatus?.extensionURL,
                    installAction: { model.installPiExtension() },
                    uninstallAction: { confirmingUninstallPi = true }
                )
                .alert(lang.t("settings.general.uninstallConfirmTitle"), isPresented: $confirmingUninstallPi) {
                    Button(lang.t("settings.general.uninstallConfirmAction"), role: .destructive) {
                        model.uninstallPiExtension()
                    }
                    Button(lang.t("settings.general.cancel"), role: .cancel) {}
                } message: {
                    Text("This will remove the Open Island extension from ~/.pi/agent/extensions/.")
                }

                hookRow(
                    name: "Oh My Pi",
                    installed: model.ohMyPiExtensionInstalled,
                    busy: model.isOhMyPiSetupBusy,
                    requiresBinary: false,
                    configLocationURL: model.ohMyPiExtensionStatus?.extensionURL,
                    installAction: { model.installOhMyPiExtension() },
                    uninstallAction: { confirmingUninstallOhMyPi = true }
                )
                .alert(lang.t("settings.general.uninstallConfirmTitle"), isPresented: $confirmingUninstallOhMyPi) {
                    Button(lang.t("settings.general.uninstallConfirmAction"), role: .destructive) {
                        model.uninstallOhMyPiExtension()
                    }
                    Button(lang.t("settings.general.cancel"), role: .cancel) {}
                } message: {
                    Text("This will remove the Open Island extension from ~/.omp/agent/extensions/.")
                }

                hookRow(
                    name: "Hermes",
                    installed: model.hermesHooksInstalled,
                    busy: model.isHermesHookSetupBusy,
                    configLocationURL: hermesHookConfigURL,
                    installAction: { model.installHermesHooks() },
                    uninstallAction: { confirmingUninstallHermes = true }
                )
                .alert(lang.t("settings.general.uninstallConfirmTitle"), isPresented: $confirmingUninstallHermes) {
                    Button(lang.t("settings.general.uninstallConfirmAction"), role: .destructive) {
                        model.uninstallHermesHooks()
                    }
                    Button(lang.t("settings.general.cancel"), role: .cancel) {}
                } message: {
                    Text("This will remove Open Island hooks from ~/.hermes/config.yaml.")
                }

                hookRow(
                    name: "Antigravity",
                    installed: model.antigravityHooksInstalled,
                    busy: model.isAntigravityHookSetupBusy,
                    configLocationURL: antigravityHookConfigURL,
                    installAction: { model.installAntigravityHooks() },
                    uninstallAction: { confirmingUninstallAntigravity = true }
                )
                .alert(lang.t("settings.general.uninstallConfirmTitle"), isPresented: $confirmingUninstallAntigravity) {
                    Button(lang.t("settings.general.uninstallConfirmAction"), role: .destructive) {
                        model.uninstallAntigravityHooks()
                    }
                    Button(lang.t("settings.general.cancel"), role: .cancel) {}
                } message: {
                    Text("This will remove Open Island hooks from ~/.gemini/config/hooks.json.")
                }
            }

            Section {
                HStack {
                    Label(lang.t("setup.usageBridge"), systemImage: "chart.bar")
                    Spacer()
                    if model.claudeUsageInstalled {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Text(lang.t("setup.usageBridgeReady"))
                                .foregroundStyle(.secondary)
                        }
                        Button(lang.t("settings.general.uninstall")) {
                            confirmingUninstallClaudeUsage = true
                        }
                    } else if model.isClaudeUsageSetupBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Button(lang.t("settings.general.install")) {
                            model.installClaudeUsageBridge()
                        }
                    }
                }
                .alert(lang.t("settings.general.uninstallConfirmTitle"), isPresented: $confirmingUninstallClaudeUsage) {
                    Button(lang.t("settings.general.uninstallConfirmAction"), role: .destructive) {
                        model.uninstallClaudeUsageBridge()
                    }
                    Button(lang.t("settings.general.cancel"), role: .cancel) {}
                } message: {
                    Text(lang.t("settings.general.uninstallConfirmMessage.claudeUsage"))
                }

                Toggle(lang.t("settings.general.showCodexUsage"), isOn: Binding(
                    get: { model.showCodexUsage },
                    set: { model.showCodexUsage = $0 }
                ))
            } header: {
                HStack(spacing: 4) {
                    Text(lang.t("setup.section.usage"))
                    Text(lang.t("setup.optional"))
                        .foregroundStyle(.tertiary)
                }
            }

            Section(lang.t("setup.section.permissions")) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: accessibilityTrusted ? "checkmark.shield.fill" : "lock.shield")
                            .font(.title3)
                            .foregroundStyle(accessibilityTrusted ? .green : .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(lang.t("setup.permissionsTitle"))
                                    .fontWeight(.medium)
                                Text(
                                    accessibilityTrusted
                                        ? lang.t("setup.permissions.statusGranted")
                                        : lang.t("setup.permissions.statusMissing")
                                )
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule()
                                        .fill((accessibilityTrusted ? Color.green : Color.orange).opacity(0.16))
                                )
                                .foregroundStyle(accessibilityTrusted ? .green : .orange)
                            }
                            Text(lang.t("setup.permissionsDesc"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.triangle.branch")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(lang.t("setup.permissions.comparisonTitle"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                        }
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(lang.t("setup.permissions.withoutLabel"))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text(lang.t("setup.permissions.withoutDesc"))
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))

                            VStack(alignment: .leading, spacing: 2) {
                                Text(lang.t("setup.permissions.withLabel"))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.green)
                                Text(lang.t("setup.permissions.withDesc"))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.green.opacity(0.08)))
                        }
                    }

                    HStack(spacing: 8) {
                        if let url = AccessibilitySettingsGuide.privacyAccessibilityURL {
                            Button(lang.t("setup.permissions.openSettings")) {
                                NSWorkspace.shared.open(url)
                            }
                            .controlSize(.small)
                        }
                        Button(lang.t("setup.permissions.recheck")) {
                            accessibilityTrusted = AXIsProcessTrusted()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 2)
                .onAppear {
                    accessibilityTrusted = AXIsProcessTrusted()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    accessibilityTrusted = AXIsProcessTrusted()
                }
            }

            hookDiagnosticsSection

            RemoteConnectionSection(model: model)

            Section {
                Button(lang.t("setup.installAll")) {
                    if !model.claudeHooksInstalled { model.installClaudeHooks() }
                    if !model.codexHooksInstalled { model.installCodexHooks() }
                    if !model.openCodePluginCurrent { model.installOpenCodePlugin() }
                    if !model.qoderHooksInstalled { model.installQoderHooks() }
                    if !model.qwenCodeHooksInstalled { model.installQwenCodeHooks() }
                    if !model.factoryHooksInstalled { model.installFactoryHooks() }
                    if !model.codebuddyHooksInstalled { model.installCodebuddyHooks() }
                    if !model.cursorHooksInstalled { model.installCursorHooks() }
                    if !model.geminiHooksInstalled { model.installGeminiHooks() }
                    if !model.kimiHooksInstalled { model.installKimiHooks() }
                    if !model.grokHooksInstalled { model.installGrokHooks() }
                    if !model.zcodeHooksInstalled { model.installZcodeHooks() }
                    if !model.hermesHooksInstalled { model.installHermesHooks() }
                    if !model.antigravityHooksInstalled { model.installAntigravityHooks() }
                    if !model.piExtensionInstalled { model.installPiExtension() }
                    if !model.ohMyPiExtensionInstalled { model.installOhMyPiExtension() }
                    if !model.claudeUsageInstalled { model.installClaudeUsageBridge() }
                }
                .disabled(model.hooksBinaryURL == nil || allReady)
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(lang.t("settings.tab.setup"))
    }

    @ViewBuilder
    private var configDirectoriesSection: some View {
        Section {
            ForEach(MultiConfigAgent.allCases) { agent in
                multiConfigDirectoryRow(for: agent)
            }
        } header: {
            HStack(spacing: 4) {
                Text(lang.t("setup.configDirs.section"))
                Text(lang.t("setup.optional"))
                    .foregroundStyle(.tertiary)
            }
        } footer: {
            Text(lang.t("setup.configDirs.footer"))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder
    private func multiConfigDirectoryRow(for agent: MultiConfigAgent) -> some View {
        let primaryURL = model.primaryConfigDirectory(for: agent)
        let hasCustomPrimary = model.customPrimaryConfigDirectory(for: agent) != nil
        let branches = model.extraConfigBranches(for: agent)

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(agent.displayName)
                        Text(primaryURL.path)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                } icon: {
                    Image(systemName: "folder")
                }

                Spacer()

                if hasCustomPrimary {
                    Button(lang.t("setup.claudeConfigDir.reset")) {
                        model.updatePrimaryConfigDirectory(nil, for: agent)
                    }
                    .font(.caption)
                }

                Button(lang.t("setup.claudeConfigDir.choose")) {
                    if let url = pickDirectory(prompt: lang.t("setup.claudeConfigDir.choose")) {
                        model.updatePrimaryConfigDirectory(url, for: agent)
                    }
                }
                .font(.caption)

                Button(lang.t("setup.configDirs.addBranch")) {
                    if let url = pickDirectory(prompt: lang.t("setup.configDirs.addBranch")) {
                        model.addExtraConfigDirectory(url, for: agent)
                    }
                }
                .font(.caption)
            }

            if !branches.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(branches) { branch in
                        HStack(spacing: 8) {
                            Circle()
                                .fill(branch.hooksInstalled && branch.isHealthy ? Color.green : Color.orange)
                                .frame(width: 6, height: 6)

                            Text(branch.directoryURL.path)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            Spacer()

                            Text(branch.hooksInstalled ? lang.t("setup.configDirs.branchReady") : lang.t("setup.configDirs.branchMissing"))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)

                            if branch.hooksInstalled {
                                Button(lang.t("setup.configDirs.removeBranchHooks")) {
                                    model.uninstallHooksFromExtraBranch(branch.directoryURL, for: agent)
                                }
                                .font(.caption2)
                            } else {
                                Button(lang.t("setup.configDirs.installBranch")) {
                                    model.installHooksOnExtraBranch(branch.directoryURL, for: agent)
                                }
                                .font(.caption2)
                            }

                            Button {
                                model.removeExtraConfigDirectory(branch.directoryURL, for: agent)
                            } label: {
                                Image(systemName: "minus.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(lang.t("setup.configDirs.removeBranch"))
                        }
                    }

                    Button(lang.t("setup.configDirs.syncBranches")) {
                        model.syncHooksToAllExtraBranches(for: agent)
                    }
                    .font(.caption2)
                }
                .padding(.leading, 26)
            }
        }
        .padding(.vertical, 2)
    }

    private func pickDirectory(prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.showsHiddenFiles = true
        panel.prompt = prompt
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    @ViewBuilder
    private var hostedAppsSection: some View {
        Section {
            ForEach(model.hostedAppRules) { rule in
                HStack(spacing: 8) {
                    Text(rule.appName)
                        .lineLimit(1)

                    Spacer()

                    Picker("", selection: Binding(
                        get: { rule.mode },
                        set: { model.setHostedAppMode($0, for: rule.id) }
                    )) {
                        Text(lang.t("setup.hostedApps.mode.interactive")).tag(HostedAppHandlingMode.interactive)
                        Text(lang.t("setup.hostedApps.mode.observeOnly")).tag(HostedAppHandlingMode.observeOnly)
                    }
                    .labelsHidden()
                    .frame(width: 210)

                    if !rule.isBuiltIn {
                        Button {
                            model.removeHostedAppRule(id: rule.id)
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 8) {
                TextField(lang.t("setup.hostedApps.customPlaceholder"), text: $newCustomHostedAppName)
                    .textFieldStyle(.roundedBorder)

                Button(lang.t("setup.hostedApps.add")) {
                    let trimmed = newCustomHostedAppName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    model.addHostedAppRule(name: trimmed, mode: .observeOnly)
                    newCustomHostedAppName = ""
                }
                .disabled(newCustomHostedAppName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        } header: {
            Text(lang.t("setup.hostedApps.section"))
        } footer: {
            Text(lang.t("setup.hostedApps.footer"))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private var allReady: Bool {
        model.claudeHooksInstalled && model.codexHooksInstalled && model.openCodePluginCurrent
            && model.qoderHooksInstalled && model.qwenCodeHooksInstalled && model.factoryHooksInstalled && model.codebuddyHooksInstalled
            && model.cursorHooksInstalled && model.geminiHooksInstalled && model.kimiHooksInstalled
            && model.grokHooksInstalled && model.zcodeHooksInstalled
            && model.hermesHooksInstalled && model.antigravityHooksInstalled
            && model.piExtensionInstalled && model.ohMyPiExtensionInstalled && model.claudeUsageInstalled
    }

    @ViewBuilder
    private var emptyStateBanner: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 4) {
                    Text(lang.t("setup.banner.noHooks.title"))
                        .font(.system(size: 13, weight: .semibold))
                    Text(lang.t("setup.banner.noHooks.message"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()
            }
            .padding(.vertical, 4)
        }
    }

    private var codexHookConfigURL: URL? {
        if let hooksURL = model.codexHookStatus?.hooksURL, FileManager.default.fileExists(atPath: hooksURL.path) {
            return hooksURL
        }
        return model.codexHookStatus?.configURL ?? model.codexHookStatus?.hooksURL
    }

    private var geminiHookConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/settings.json")
    }

    private var hermesHookConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".hermes/config.yaml")
    }

    private var antigravityHookConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/config/hooks.json")
    }

    private var hasErrors: Bool {
        model.healthReports.contains { !$0.errors.isEmpty }
    }

    private var hasRepairableIssues: Bool {
        model.healthReports.contains { !$0.repairableIssues.isEmpty }
    }

    @ViewBuilder
    private var codexTrustBanner: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.orange)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 6) {
                    Text(lang.t("setup.codexTrust.title"))
                        .font(.system(size: 13, weight: .semibold))
                    Text(lang.t("setup.codexTrust.message"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button(lang.t("setup.diagnostics.recheck")) {
                            model.runHealthChecks()
                        }
                        .font(.caption)
                    }
                    .padding(.top, 2)
                }

                Spacer()
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func hookWatcherRestoredBanner(agentName: String) -> some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .foregroundStyle(.blue)
                Text(lang.t("setup.hookWatcher.restored", agentName))
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(lang.t("setup.hookWatcher.dismiss")) {
                    model.dismissHookWatcherNotice()
                }
                .font(.caption)
            }
        }
    }

    @ViewBuilder
    private var hookWatcherRateLimitedBanner: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(lang.t("setup.hookWatcher.rateLimitedTitle"))
                            .font(.system(size: 13, weight: .semibold))
                        Text(lang.t("setup.hookWatcher.rateLimitedMessage"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                ForEach(model.rateLimitedHookAgents, id: \.self) { agent in
                    HStack {
                        Text(agent.displayName)
                            .font(.caption.weight(.medium))
                        Spacer()
                        Button(lang.t("setup.hookWatcher.retry")) {
                            model.retryRateLimitedHookRepair(for: agent)
                        }
                        .font(.caption)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private var hookDiagnosticsSection: some View {
        Section {
            ForEach(model.healthReports.filter { !$0.issues.isEmpty }) { report in
                issueList(report: report)
            }

            if model.healthReports.isEmpty {
                HStack {
                    Text(lang.t("setup.diagnostics.notRun"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(lang.t("setup.diagnostics.runCheck")) {
                        model.runHealthChecks()
                    }
                }
            } else if !hasErrors {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(lang.t("setup.diagnostics.allHealthy"))
                    Spacer()
                    Button(lang.t("setup.diagnostics.recheck")) {
                        model.runHealthChecks()
                    }
                    .font(.caption)
                }
            } else {
                HStack(spacing: 10) {
                    Button(lang.t("setup.diagnostics.recheck")) {
                        model.runHealthChecks()
                    }

                    if hasRepairableIssues {
                        Button(lang.t("setup.diagnostics.repair")) {
                            model.repairHooks()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
        } header: {
            HStack(spacing: 4) {
                Text(lang.t("setup.section.diagnostics"))
                if hasErrors {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption2)
                }
            }
        }
    }

    @ViewBuilder
    private func issueList(report: HookHealthReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(report.agent.displayName)
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)

            ForEach(Array(report.issues.enumerated()), id: \.offset) { _, issue in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: issueIcon(for: issue))
                        .font(.caption2)
                        .foregroundStyle(issueColor(for: issue))
                        .frame(width: 14)

                    Text(issue.description)
                        .font(.caption)
                        .foregroundStyle(issue.severity == .info ? .secondary : .primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let binaryPath = report.binaryPath {
                Text("Binary: \(binaryPath)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func issueIcon(for issue: HookHealthReport.Issue) -> String {
        switch issue.severity {
        case .info: "info.circle.fill"
        case .error: issue.isAutoRepairable ? "wrench.fill" : "exclamationmark.triangle.fill"
        }
    }

    private func issueColor(for issue: HookHealthReport.Issue) -> Color {
        switch issue.severity {
        case .info: .blue
        case .error: issue.isAutoRepairable ? .orange : .red
        }
    }

    @ViewBuilder
    private func hookRow(
        name: String,
        installed: Bool,
        updateAvailable: Bool = false,
        busy: Bool,
        requiresBinary: Bool = true,
        configLocationURL: URL? = nil,
        installAction: @escaping () -> Void,
        uninstallAction: @escaping () -> Void
    ) -> some View {
        HStack {
            Label(name, systemImage: "terminal")
            Spacer()
            if installed {
                HStack(spacing: 8) {
                    if let configLocationURL {
                        Button {
                            revealInFinder(configLocationURL)
                        } label: {
                            Image(systemName: "arrow.up.forward.square")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(lang.t("setup.revealConfigLocation"))
                    }
                    HStack(spacing: 4) {
                        Image(systemName: updateAvailable ? "arrow.triangle.2.circlepath.circle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(updateAvailable ? .orange : .green)
                        Text(updateAvailable ? lang.t("settings.general.updateAvailable") : lang.t("settings.general.activated"))
                            .foregroundStyle(.secondary)
                    }
                    if updateAvailable {
                        Button(lang.t("settings.general.update")) {
                            installAction()
                        }
                        .font(.caption)
                        .disabled(busy)
                    }
                    Button(lang.t("settings.general.uninstall")) {
                        uninstallAction()
                    }
                    .foregroundStyle(.red)
                    .font(.caption)
                    .disabled(busy)
                }
            } else if busy {
                ProgressView().controlSize(.small)
            } else {
                Button(lang.t("settings.general.install")) {
                    installAction()
                }
                .disabled(requiresBinary && model.hooksBinaryURL == nil)
            }
        }
    }

    private func revealInFinder(_ url: URL) {
        let fileManager = FileManager.default
        let standardizedURL = url.standardizedFileURL

        if fileManager.fileExists(atPath: standardizedURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([standardizedURL])
            return
        }

        let directoryURL = standardizedURL.deletingLastPathComponent()
        if fileManager.fileExists(atPath: directoryURL.path) {
            NSWorkspace.shared.open(directoryURL)
        }
    }
}

// MARK: - Watch

struct WatchSettingsPane: View {
    var model: AppModel

    @State private var pairingCode: String = "----"

    private var lang: LanguageManager { model.lang }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(
                    get: { model.barkConfiguration.isEnabled },
                    set: { model.barkConfiguration.isEnabled = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(lang.t("settings.bark.enable"))
                        Text(lang.t("settings.bark.enableDesc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text(lang.t("settings.bark.section"))
            }

            if model.barkConfiguration.isEnabled {
                Section(lang.t("settings.bark.endpointSection")) {
                    TextField(lang.t("settings.bark.endpointPlaceholder"), text: Binding(
                        get: { model.barkConfiguration.endpointURL },
                        set: { model.barkConfiguration.endpointURL = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)

                    let rawEndpoint = model.barkConfiguration.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !rawEndpoint.isEmpty && BarkPayloadBuilder.normalizedEndpointURL(from: rawEndpoint) == nil {
                        Label(lang.t("settings.bark.invalidEndpoint"), systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    TextField(lang.t("settings.bark.group"), text: Binding(
                        get: { model.barkConfiguration.groupName },
                        set: { model.barkConfiguration.groupName = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)

                    TextField(lang.t("settings.bark.soundPlaceholder"), text: Binding(
                        get: { model.barkConfiguration.soundName },
                        set: { model.barkConfiguration.soundName = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                }

                Section(lang.t("settings.bark.deliverySection")) {
                    Toggle(lang.t("settings.bark.onlyAway"), isOn: Binding(
                        get: { model.barkConfiguration.onlyWhenAwayFromMac },
                        set: { model.barkConfiguration.onlyWhenAwayFromMac = $0 }
                    ))

                    if model.barkConfiguration.onlyWhenAwayFromMac {
                        Picker(lang.t("settings.bark.awayThreshold"), selection: Binding(
                            get: { model.barkConfiguration.awayIdleMinutes },
                            set: { model.barkConfiguration.awayIdleMinutes = $0 }
                        )) {
                            ForEach(BarkConfiguration.allowedIdleMinutes, id: \.self) { mins in
                                Text(lang.t("settings.bark.minutes", mins)).tag(mins)
                            }
                        }

                        Text(lang.t("settings.bark.onlyAwayDesc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section(lang.t("settings.bark.eventsSection")) {
                    Toggle(lang.t("settings.bark.event.approvals"), isOn: Binding(
                        get: { model.barkConfiguration.events.approvals },
                        set: { model.barkConfiguration.events.approvals = $0 }
                    ))
                    Toggle(lang.t("settings.bark.event.questions"), isOn: Binding(
                        get: { model.barkConfiguration.events.questions },
                        set: { model.barkConfiguration.events.questions = $0 }
                    ))
                    Toggle(lang.t("settings.bark.event.completions"), isOn: Binding(
                        get: { model.barkConfiguration.events.completions },
                        set: { model.barkConfiguration.events.completions = $0 }
                    ))
                    Toggle(lang.t("settings.bark.event.interruptions"), isOn: Binding(
                        get: { model.barkConfiguration.events.interruptions },
                        set: { model.barkConfiguration.events.interruptions = $0 }
                    ))
                }

                Section(lang.t("settings.bark.encryptionSection")) {
                    Toggle(lang.t("settings.bark.encryptionEnable"), isOn: Binding(
                        get: { model.barkConfiguration.encryptionEnabled },
                        set: { model.barkConfiguration.encryptionEnabled = $0 }
                    ))

                    if model.barkConfiguration.encryptionEnabled {
                        HStack(spacing: 8) {
                            TextField(lang.t("settings.bark.encryptionKeyPlaceholder"), text: Binding(
                                get: { model.barkConfiguration.encryptionKey },
                                set: { model.barkConfiguration.encryptionKey = $0 }
                            ))
                            .font(.system(.body, design: .monospaced))
                            .textFieldStyle(.roundedBorder)

                            Button(lang.t("settings.bark.generateKey")) {
                                model.generateBarkEncryptionKey()
                            }
                            .buttonStyle(.bordered)
                        }

                        let keyBytes = Data(model.barkConfiguration.encryptionKey.utf8).count
                        if !BarkPayloadBuilder.isValidEncryptionKey(model.barkConfiguration.encryptionKey) {
                            Label(lang.t("settings.bark.invalidKeyLength", keyBytes), systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else {
                            Text(lang.t("settings.bark.encryptionHint", keyBytes))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack {
                        Button(lang.t("settings.bark.sendTest")) {
                            model.sendTestBarkPush()
                        }
                        .disabled(BarkPayloadBuilder.normalizedEndpointURL(from: model.barkConfiguration.endpointURL) == nil)

                        Spacer()

                        barkDeliveryStatusView
                    }
                }
            }

            Section {
                Toggle("Watch Notifications", isOn: Binding(
                    get: { model.watchNotificationEnabled },
                    set: { model.watchNotificationEnabled = $0 }
                ))

                if model.watchNotificationEnabled {
                    Text("When enabled, the macOS app broadcasts a Bonjour service that your iPhone can discover on the same WiFi network.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Apple Watch (Bonjour)")
            }

            if model.watchNotificationEnabled {
                Section("Pairing") {
                    HStack {
                        Text("Pairing Code")
                        Spacer()
                        Text(pairingCode)
                            .font(.system(size: 24, weight: .bold, design: .monospaced))
                            .foregroundStyle(.blue)
                    }

                    Text("Enter this code on your iPhone app to pair. Code expires after 2 minutes.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Button("Refresh Code") {
                        model.watchRelay?.endpoint.regeneratePairingCode()
                        pairingCode = model.watchPairingCode
                    }
                }

                Section("Paired Devices") {
                    if model.watchConnectedDevices > 0 {
                        HStack {
                            Label("iPhone", systemImage: "iphone")
                            Spacer()
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(.green)
                                    .frame(width: 7, height: 7)
                                Text("Connected")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        HStack {
                            Label("No devices paired", systemImage: "iphone.slash")
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button("Revoke All Pairings", role: .destructive) {
                        model.watchRelay?.endpoint.revokeAllTokens()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(lang.t("settings.tab.watch"))
        .onAppear {
            pairingCode = model.watchPairingCode
        }
    }

    @ViewBuilder
    private var barkDeliveryStatusView: some View {
        switch model.barkNotifier.deliveryStatus {
        case .idle:
            EmptyView()
        case .sending:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text(lang.t("settings.bark.status.sending"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case let .succeeded(date):
            Label("\(lang.t("settings.bark.status.sent")) · \(date.formatted(date: .omitted, time: .shortened))", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        case let .failed(reason):
            Text(reason)
                .font(.caption)
                .foregroundStyle(.orange)
                .lineLimit(2)
        }
    }
}

// MARK: - Usage & Cost Dashboard

enum UsageFormatting {
    static func tokenCount(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.2fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000.0)
        }
        return "\(count)"
    }

    static func currencyUSD(_ amount: Double) -> String {
        if amount < 0.01 && amount > 0 {
            return "<$0.01"
        }
        return String(format: "$%.2f", amount)
    }
}

struct UsageSettingsPane: View {
    var model: AppModel

    private var lang: LanguageManager { model.lang }
    private static let warningThresholds: [Int] = [0, 70, 80, 90]

    var body: some View {
        Form {
            Section(lang.t("usage.liveQuotas.section")) {
                if let claude = model.claudeUsageSnapshot, !claude.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Claude Code")
                            .font(.system(size: 12.5, weight: .semibold))
                        if let five = claude.fiveHour {
                            usageQuotaBar(label: "5h", percentage: five.usedPercentage, resetsAt: five.resetsAt)
                        }
                        if let seven = claude.sevenDay {
                            usageQuotaBar(label: "7d", percentage: seven.usedPercentage, resetsAt: seven.resetsAt)
                        }
                    }
                    .padding(.vertical, 2)
                } else {
                    Text(lang.t("usage.liveQuotas.claudeMissing"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if model.showCodexUsage {
                    if let codex = model.codexUsageSnapshot, !codex.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Codex")
                                    .font(.system(size: 12.5, weight: .semibold))
                                if let plan = codex.planType {
                                    Text(plan)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            ForEach(codex.windows) { window in
                                usageQuotaBar(label: window.label, percentage: window.usedPercentage, resetsAt: window.resetsAt)
                            }
                        }
                        .padding(.vertical, 2)
                    } else {
                        Text(lang.t("usage.liveQuotas.codexMissing"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack {
                    Button(lang.t("usage.actions.refresh")) {
                        model.refreshAllUsage()
                    }
                    Spacer()
                    if model.isScanningUsageAnalytics {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }

            Section(lang.t("usage.alerts.section")) {
                Toggle(lang.t("usage.alerts.menuBarItem"), isOn: Binding(
                    get: { model.showMenuBarUsageItem },
                    set: { model.showMenuBarUsageItem = $0 }
                ))

                Toggle(lang.t("usage.alerts.showCodex"), isOn: Binding(
                    get: { model.showCodexUsage },
                    set: { model.showCodexUsage = $0 }
                ))

                Picker(lang.t("usage.alerts.threshold"), selection: Binding(
                    get: { model.usageWarningThresholdPercent },
                    set: { model.usageWarningThresholdPercent = $0 }
                )) {
                    ForEach(Self.warningThresholds, id: \.self) { threshold in
                        if threshold == 0 {
                            Text(lang.t("settings.attentionReminder.off")).tag(0)
                        } else {
                            Text("\(threshold)%").tag(threshold)
                        }
                    }
                }

                if model.usageWarningThresholdPercent > 0 {
                    Toggle(lang.t("usage.alerts.closedIslandIndicator"), isOn: Binding(
                        get: { model.showUsageWarningOnClosedIsland },
                        set: { model.showUsageWarningOnClosedIsland = $0 }
                    ))
                }
            }

            Section(lang.t("usage.dashboard.section")) {
                if let snapshot = model.usageAnalyticsSnapshot {
                    HStack(spacing: 12) {
                        analyticsStatBox(
                            title: lang.t("usage.dashboard.totalTokens"),
                            value: UsageFormatting.tokenCount(snapshot.total.totalTokens),
                            subtitle: "\(UsageFormatting.tokenCount(snapshot.total.inputTokens)) in · \(UsageFormatting.tokenCount(snapshot.total.outputTokens)) out",
                            tint: .teal
                        )
                        analyticsStatBox(
                            title: lang.t("usage.dashboard.estimatedSpend"),
                            value: UsageFormatting.currencyUSD(snapshot.total.estimatedCostUSD),
                            subtitle: "Claude \(UsageFormatting.currencyUSD(snapshot.claude.estimatedCostUSD)) · Codex \(UsageFormatting.currencyUSD(snapshot.codex.estimatedCostUSD))",
                            tint: .orange
                        )
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(lang.t("usage.dashboard.dailyActivity", snapshot.windowDays))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(lang.t("usage.dashboard.filesScanned", snapshot.scannedFileCount))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        dailyActivityBars(snapshot)
                    }
                    .padding(.vertical, 4)

                    if !snapshot.modelBreakdown.isEmpty {
                        ForEach(snapshot.modelBreakdown.prefix(8)) { entry in
                            HStack(spacing: 8) {
                                Text(entry.provider == .claude ? "Claude" : "Codex")
                                    .font(.caption2.monospaced())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        (entry.provider == .claude ? Color.orange : Color.blue).opacity(0.18),
                                        in: Capsule()
                                    )
                                Text(entry.model)
                                    .font(.caption.monospaced())
                                    .lineLimit(1)
                                Spacer()
                                Text(UsageFormatting.tokenCount(entry.totals.totalTokens))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                Text(UsageFormatting.currencyUSD(entry.totals.estimatedCostUSD))
                                    .font(.caption.monospaced().bold())
                                    .frame(width: 58, alignment: .trailing)
                            }
                        }
                    } else {
                        Text(lang.t("usage.dashboard.empty"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text(lang.t("usage.dashboard.scanning"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(lang.t("settings.tab.usage"))
        .onAppear {
            if model.usageAnalyticsSnapshot == nil {
                model.refreshUsageAnalytics()
            }
        }
    }

    private func usageQuotaBar(label: String, percentage: Double, resetsAt: Date?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label)
                    .font(.caption.monospaced().bold())
                ProgressView(value: min(100, max(0, percentage)), total: 100)
                    .tint(percentage >= 90 ? .red : (percentage >= 70 ? .orange : .green))
                Text("\(Int(percentage.rounded()))%")
                    .font(.caption.monospaced().bold())
                    .frame(width: 38, alignment: .trailing)
                if let resetsAt, resetsAt > .now {
                    Text(resetsAt, style: .relative)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func analyticsStatBox(title: String, value: String, subtitle: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 20, weight: .bold, design: .monospaced))
                .foregroundStyle(tint)
            Text(subtitle)
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func dailyActivityBars(_ snapshot: UsageAnalyticsSnapshot) -> some View {
        let peak = max(1, snapshot.peakDailyTokens)
        return HStack(alignment: .bottom, spacing: 4) {
            ForEach(snapshot.dailyActivity) { day in
                let ratio = CGFloat(day.totalTokens) / CGFloat(peak)
                VStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(day.totalTokens == 0 ? Color.white.opacity(0.08) : Color.teal.opacity(0.35 + (0.65 * ratio)))
                        .frame(maxWidth: .infinity)
                        .frame(height: max(4, 48 * ratio))
                    Text(String(day.dayKey.suffix(2)))
                        .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                .help("\(day.dayKey): \(UsageFormatting.tokenCount(day.totalTokens)) (\(UsageFormatting.currencyUSD(day.totalCostUSD)))")
            }
        }
        .frame(height: 64, alignment: .bottom)
    }
}

// MARK: - Shortcuts

struct ShortcutsSettingsPane: View {
    var model: AppModel

    private var lang: LanguageManager { model.lang }

    var body: some View {
        Form {
            Section(lang.t("settings.shortcuts.globalSection")) {
                Toggle(lang.t("settings.shortcuts.globalEnable"), isOn: Binding(
                    get: { model.globalShortcutEnabled },
                    set: { model.globalShortcutEnabled = $0 }
                ))

                if model.globalShortcutEnabled {
                    HStack(spacing: 10) {
                        Text(lang.t("settings.shortcuts.hotkey"))
                        Spacer()
                        HStack(spacing: 4) {
                            ForEach(Array(model.globalShortcutBinding.displayTokens.enumerated()), id: \.offset) { _, token in
                                ShortcutKeycapPill(token)
                            }
                        }
                        ShortcutRecorderControl(
                            lang: lang,
                            binding: Binding(
                                get: { model.globalShortcutBinding },
                                set: { model.globalShortcutBinding = $0 }
                            )
                        )
                    }

                    HStack(spacing: 8) {
                        Text(lang.t("settings.shortcuts.presets"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        ForEach(GlobalShortcutBinding.presets, id: \.self) { preset in
                            Button(preset.displayString) {
                                model.globalShortcutBinding = preset
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(model.globalShortcutBinding == preset ? .accentColor : nil)
                        }
                        if model.globalShortcutBinding != .defaultToggle {
                            Button(lang.t("settings.shortcuts.reset")) {
                                model.resetGlobalShortcutToDefault()
                            }
                            .buttonStyle(.borderless)
                            .controlSize(.small)
                        }
                    }

                    if !model.isGlobalShortcutRegistered {
                        Label(lang.t("settings.shortcuts.registrationFailed"), systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }

            Section(lang.t("settings.shortcuts.panelSection")) {
                Toggle(lang.t("settings.shortcuts.panelEnable"), isOn: Binding(
                    get: { model.keyboardNavigationEnabled },
                    set: { model.keyboardNavigationEnabled = $0 }
                ))

                Toggle(lang.t("settings.shortcuts.optionHints"), isOn: Binding(
                    get: { model.showOptionKeycapHints },
                    set: { model.showOptionKeycapHints = $0 }
                ))
                .disabled(!model.keyboardNavigationEnabled)
            }

            Section(lang.t("settings.shortcuts.referenceSection")) {
                shortcutReferenceRow(keycaps: ["↑", "↓", "⇥"], title: lang.t("settings.shortcuts.ref.navigate"))
                shortcutReferenceRow(keycaps: ["1–9"], title: lang.t("settings.shortcuts.ref.choose"))
                shortcutReferenceRow(keycaps: ["⏎"], title: lang.t("settings.shortcuts.ref.confirm"))
                shortcutReferenceRow(keycaps: ["Esc"], title: lang.t("settings.shortcuts.ref.close"))
                shortcutReferenceRow(keycaps: ["⌥"], title: lang.t("settings.shortcuts.ref.hints"))
            }
        }
        .formStyle(.grouped)
        .navigationTitle(lang.t("settings.tab.shortcuts"))
    }

    private func shortcutReferenceRow(keycaps: [String], title: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            HStack(spacing: 4) {
                ForEach(keycaps, id: \.self) { token in
                    ShortcutKeycapPill(token)
                }
            }
        }
    }
}

private struct ShortcutKeycapPill: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.white.opacity(0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
            )
    }
}

private struct ShortcutRecorderControl: View {
    var lang: LanguageManager
    @Binding var binding: GlobalShortcutBinding

    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            if isRecording {
                stopRecording()
            } else {
                startRecording()
            }
        } label: {
            Text(isRecording ? lang.t("settings.shortcuts.recording") : lang.t("settings.shortcuts.record"))
                .frame(minWidth: 92)
        }
        .buttonStyle(.bordered)
        .tint(isRecording ? .orange : nil)
        .onDisappear {
            stopRecording()
        }
    }

    private func startRecording() {
        stopRecording()
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let keyCode = event.keyCode
            let modifierRawValue = event.modifierFlags.rawValue
            let consumed = MainActor.assumeIsolated {
                if keyCode == 53 { // Esc cancels recording
                    self.stopRecording()
                    return true
                }
                let flags = NSEvent.ModifierFlags(rawValue: modifierRawValue)
                guard let captured = GlobalShortcutBinding.from(
                    keyCode: keyCode,
                    cocoaModifiers: flags
                ) else {
                    return false
                }
                self.binding = captured
                self.stopRecording()
                return true
            }
            return consumed ? nil : event
        }
    }

    private func stopRecording() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        isRecording = false
    }
}

// MARK: - Labs

struct LabsSettingsPane: View {
    var model: AppModel

    private var lang: LanguageManager { model.lang }

    var body: some View {
        Form {
            Section {
                Label(lang.t("settings.lab.banner"), systemImage: "flask.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(lang.t("settings.lab.subagentSection")) {
                Toggle(isOn: Binding(
                    get: { model.notifyOnSubagentCompletion },
                    set: { model.notifyOnSubagentCompletion = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(lang.t("settings.lab.notifySubagentCompletion"))
                        Text(lang.t("settings.lab.notifySubagentCompletionDesc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: Binding(
                    get: { model.expandSubagentsByDefault },
                    set: { model.expandSubagentsByDefault = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(lang.t("settings.lab.expandSubagentsDefault"))
                        Text(lang.t("settings.lab.expandSubagentsDefaultDesc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: Binding(
                    get: { model.preferAutoModeForPlanApproval },
                    set: { model.preferAutoModeForPlanApproval = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(lang.t("settings.lab.preferAutoPlan"))
                        Text(lang.t("settings.lab.preferAutoPlanDesc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section(lang.t("settings.lab.surfaceSection")) {
                Toggle(isOn: Binding(
                    get: { model.translucentIslandSurface },
                    set: { model.translucentIslandSurface = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(lang.t("settings.lab.translucentSurface"))
                        Text(lang.t("settings.lab.translucentSurfaceDesc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(lang.t("settings.tab.lab"))
    }
}

// MARK: - Remote Connection

struct RemoteConnectionSection: View {
    var model: AppModel

    @State private var copiedCommand: String?
    @State private var isEditingProfile = false
    @State private var draftProfileID: UUID?
    @State private var draftAlias = ""
    @State private var draftUser = ""
    @State private var draftHost = ""
    @State private var draftPort = "22"
    @State private var draftIdentityFile = ""
    @State private var draftScope: RemoteHookAgentScope = .claude
    @State private var importFeedback: String?
    @State private var isRunningPreflight = false
    @State private var preflightReport: RemoteSSHPreflightReport?

    private var lang: LanguageManager { model.lang }

    private var remoteSessionCount: Int {
        model.state.sessions.filter(\.isRemote).count
    }

    private var socketHealth: LocalBridgeSocketHealth {
        RemoteSSHPreflightRunner.localSocketHealth()
    }

    private var selectedProfile: RemoteHostProfile? {
        model.selectedRemoteHostProfile
    }

    private var setupCommand: String {
        RemoteSSHCommandBuilder.deployCommand(for: selectedProfile)
    }

    private var sshCommand: String {
        RemoteSSHCommandBuilder.tunnelCommand(for: selectedProfile)
    }

    private var sshConfigSnippet: String {
        RemoteSSHCommandBuilder.sshConfigBlock(for: selectedProfile)
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                // Status header: active remote sessions + local Unix socket readiness
                HStack {
                    Label(lang.t("setup.remote.title"), systemImage: "network")
                    Spacer()
                    socketHealthBadge
                    if remoteSessionCount > 0 {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(.green)
                                .frame(width: 7, height: 7)
                            Text(lang.t("setup.remote.activeCount", "\(remoteSessionCount)"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text(lang.t("setup.remote.noSessions"))
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }

                Text(lang.t("setup.remote.desc"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                // Saved SSH Host Profiles + ~/.ssh/config import
                profilesBar

                if isEditingProfile {
                    profileEditorCard
                }

                // Step 1
                remoteSetupStep(
                    number: "1",
                    title: lang.t("setup.remote.step1.title"),
                    description: lang.t("setup.remote.step1.desc"),
                    command: setupCommand
                )

                // Step 2
                remoteSetupStep(
                    number: "2",
                    title: lang.t("setup.remote.step2.title"),
                    description: lang.t("setup.remote.step2.desc"),
                    command: sshConfigSnippet,
                    multiline: true
                )

                // Step 2 alternative
                VStack(alignment: .leading, spacing: 4) {
                    Text(lang.t("setup.remote.step2.direct"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                    copyableCommand(sshCommand)
                }

                // Step 3: Non-blocking SSH preflight test for selected host
                if let profile = selectedProfile {
                    preflightSection(for: profile)
                }

                // Tip
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 10))
                        .foregroundStyle(.blue.opacity(0.8))
                        .padding(.top, 1)
                    Text(lang.t("setup.remote.sshdTip"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            HStack(spacing: 4) {
                Text(lang.t("setup.remote.section"))
                Text(lang.t("setup.remote.beta"))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    @ViewBuilder
    private var socketHealthBadge: some View {
        let listening = socketHealth.isListening
        Text(listening ? lang.t("setup.remote.socketReady") : lang.t("setup.remote.socketMissing"))
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill((listening ? Color.green : Color.orange).opacity(0.14)))
            .foregroundStyle(listening ? .green : .orange)
            .help(socketHealth.legacyPath)
    }

    @ViewBuilder
    private var profilesBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(lang.t("setup.remote.profiles.title"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(lang.t("setup.remote.profiles.importSSH")) {
                    let count = model.importRemoteHostsFromSSHConfig()
                    importFeedback = count > 0
                        ? lang.t("setup.remote.profiles.importedCount", "\(count)")
                        : lang.t("setup.remote.profiles.importedNone")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button(lang.t("setup.remote.profiles.add")) {
                    beginNewProfileDraft()
                }
                .controlSize(.mini)
            }

            if let importFeedback {
                Text(importFeedback)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if model.remoteHostProfiles.isEmpty {
                Text(lang.t("setup.remote.profiles.empty"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.remoteHostProfiles) { profile in
                            let selected = selectedProfile?.id == profile.id
                            HStack(spacing: 5) {
                                Button {
                                    model.selectedRemoteHostProfileID = profile.id
                                    preflightReport = nil
                                } label: {
                                    Text(profile.displayTitle)
                                        .font(.system(size: 11, weight: selected ? .semibold : .regular))
                                        .lineLimit(1)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    beginEditingProfile(profile)
                                } label: {
                                    Image(systemName: "pencil")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    model.deleteRemoteHostProfile(id: profile.id)
                                    if preflightReport?.destination == profile.sshDestination {
                                        preflightReport = nil
                                    }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule().fill(selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.10))
                            )
                            .overlay(
                                Capsule().stroke(selected ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1)
                            )
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var profileEditorCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TextField(lang.t("setup.remote.editor.alias"), text: $draftAlias)
                        .textFieldStyle(.roundedBorder)
                    TextField(lang.t("setup.remote.editor.port"), text: $draftPort)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 72)
                }
                HStack(spacing: 8) {
                    TextField(lang.t("setup.remote.editor.user"), text: $draftUser)
                        .textFieldStyle(.roundedBorder)
                    TextField(lang.t("setup.remote.editor.host"), text: $draftHost)
                        .textFieldStyle(.roundedBorder)
                }
                HStack(spacing: 8) {
                    TextField(lang.t("setup.remote.editor.identity"), text: $draftIdentityFile)
                        .textFieldStyle(.roundedBorder)
                    Picker("", selection: $draftScope) {
                        Text("Claude").tag(RemoteHookAgentScope.claude)
                        Text("Codex").tag(RemoteHookAgentScope.codex)
                        Text(lang.t("setup.remote.scope.all")).tag(RemoteHookAgentScope.all)
                    }
                    .labelsHidden()
                    .frame(width: 110)
                }
                HStack {
                    Spacer()
                    Button(lang.t("setup.remote.editor.cancel")) {
                        isEditingProfile = false
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button(lang.t("setup.remote.editor.save")) {
                        let parsedPort = Int(draftPort.trimmingCharacters(in: .whitespaces)) ?? 22
                        let saved = RemoteHostProfile(
                            id: draftProfileID ?? UUID(),
                            alias: draftAlias,
                            user: draftUser,
                            host: draftHost.isEmpty ? draftAlias : draftHost,
                            port: parsedPort,
                            identityFile: draftIdentityFile,
                            agentScope: draftScope
                        )
                        model.upsertRemoteHostProfile(saved)
                        preflightReport = nil
                        isEditingProfile = false
                    }
                    .controlSize(.small)
                    .disabled(draftHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draftAlias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(4)
        }
    }

    @ViewBuilder
    private func preflightSection(for profile: RemoteHostProfile) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    guard !isRunningPreflight else { return }
                    isRunningPreflight = true
                    preflightReport = nil
                    let targetProfile = profile
                    Task {
                        let report = await Task.detached(priority: .utility) {
                            RemoteSSHPreflightRunner.runPreflight(for: targetProfile)
                        }.value
                        await MainActor.run {
                            preflightReport = report
                            isRunningPreflight = false
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        if isRunningPreflight {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "stethoscope")
                        }
                        Text(isRunningPreflight ? lang.t("setup.remote.preflight.running") : lang.t("setup.remote.preflight.button"))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isRunningPreflight)

                Text(profile.sshDestination)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }

            if let report = preflightReport {
                GroupBox {
                    VStack(alignment: .leading, spacing: 4) {
                        preflightStatusRow(
                            ok: report.reachable,
                            label: report.reachable
                                ? lang.t("setup.remote.preflight.sshOk")
                                : (report.rawError ?? lang.t("setup.remote.preflight.sshFail"))
                        )
                        if report.reachable {
                            preflightStatusRow(
                                ok: report.pythonVersion != nil,
                                label: report.pythonVersion ?? lang.t("setup.remote.preflight.pyMissing")
                            )
                            preflightStatusRow(
                                ok: report.hookScriptPresent,
                                label: report.hookScriptPresent
                                    ? lang.t("setup.remote.preflight.hookOk")
                                    : lang.t("setup.remote.preflight.hookMissing")
                            )
                            preflightStatusRow(
                                ok: report.forwardedSocketPresent,
                                label: report.forwardedSocketPresent
                                    ? lang.t("setup.remote.preflight.sockOk")
                                    : lang.t("setup.remote.preflight.sockMissing")
                            )
                            if let unlink = report.streamLocalBindUnlinkEnabled {
                                preflightStatusRow(
                                    ok: unlink,
                                    label: unlink
                                        ? lang.t("setup.remote.preflight.unlinkOk")
                                        : lang.t("setup.remote.preflight.unlinkOff")
                                )
                            }
                        }
                    }
                    .font(.caption2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func preflightStatusRow(ok: Bool, label: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? .green : .orange)
            Text(label)
                .foregroundStyle(.primary)
        }
    }

    private func beginNewProfileDraft() {
        draftProfileID = nil
        draftAlias = ""
        draftUser = ""
        draftHost = ""
        draftPort = "22"
        draftIdentityFile = ""
        draftScope = .claude
        isEditingProfile = true
    }

    private func beginEditingProfile(_ profile: RemoteHostProfile) {
        draftProfileID = profile.id
        draftAlias = profile.alias
        draftUser = profile.user
        draftHost = profile.host
        draftPort = "\(profile.port)"
        draftIdentityFile = profile.identityFile
        draftScope = profile.agentScope
        isEditingProfile = true
    }

    @ViewBuilder
    private func remoteSetupStep(
        number: String,
        title: String,
        description: String,
        command: String,
        multiline: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(number)
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(.blue.opacity(0.7)))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            Text(description)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            copyableCommand(command, multiline: multiline)
        }
    }

    @ViewBuilder
    private func copyableCommand(_ command: String, multiline: Bool = false) -> some View {
        let isCopied = copiedCommand == command
        GroupBox {
            HStack(alignment: multiline ? .top : .center) {
                Text(command)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.primary)
                    .lineLimit(multiline ? nil : 1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 8)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                    copiedCommand = command
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        if copiedCommand == command {
                            copiedCommand = nil
                        }
                    }
                } label: {
                    Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10))
                        .foregroundStyle(isCopied ? .green : .secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, multiline ? 2 : 0)
        }
    }
}

// MARK: - Update Banner

struct UpdateBanner: View {
    let version: String
    let lang: LanguageManager
    var onUpdate: () -> Void

    var body: some View {
        Button(action: onUpdate) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                Text(lang.t("settings.update.available", version))
                    .font(.system(size: 12, weight: .medium))
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 10, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(Color.blue)
            )
        }
        .buttonStyle(.plain)
        .shadow(color: .blue.opacity(0.3), radius: 4, y: 2)
    }
}

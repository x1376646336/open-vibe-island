import Foundation

/// Structured diagnostic result for a single hook integration.
public struct HookHealthReport: Equatable, Sendable, Identifiable {
    public enum Severity: Equatable, Sendable {
        /// A real problem that may prevent hooks from working.
        case error
        /// Informational notice — hooks still work fine.
        case info
    }

    public enum Issue: Equatable, Sendable, CustomStringConvertible {
        /// The hooks binary is not found at any candidate location.
        case binaryNotFound
        /// The hooks binary exists but is not executable.
        case binaryNotExecutable(path: String)
        /// The config file (settings.json / hooks.json) contains invalid JSON.
        case configMalformedJSON(path: String)
        /// The command path recorded in the config doesn't point to an existing binary.
        case staleCommandPath(recorded: String, configPath: String)
        /// Other hooks detected alongside Open Island hooks (informational).
        case otherHooksDetected(names: [String])
        /// The manifest file is missing even though hooks appear installed.
        case manifestMissing(expectedPath: String)
        /// The OpenCode plugin file is missing even though it should be installed.
        case pluginMissing(expectedPath: String)
        /// Managed hooks were removed externally despite recorded install intent or manifest.
        case managedHooksRemoved(configPath: String)
        /// Codex hooks feature flag is disabled in config.toml.
        case codexHooksFeatureDisabled(configPath: String)
        /// Codex has not yet trusted one or more Open Island hooks in config.toml.
        case codexHooksUntrusted(events: [String], configPath: String)

        public var description: String {
            switch self {
            case .binaryNotFound:
                "Hook binary not found at any candidate location."
            case .binaryNotExecutable(let path):
                "Hook binary exists but is not executable: \(path)"
            case .configMalformedJSON(let path):
                "Config file is not valid JSON: \(path)"
            case .staleCommandPath(let recorded, let configPath):
                "Command path in \(configPath) points to missing binary: \(recorded)"
            case .otherHooksDetected(let names):
                "Other hooks coexist: \(names.joined(separator: ", "))"
            case .manifestMissing(let expectedPath):
                "Installation manifest missing: \(expectedPath)"
            case .pluginMissing(let expectedPath):
                "Extension or plugin file is missing: \(expectedPath)"
            case .managedHooksRemoved(let configPath):
                "Open Island hooks are missing from \(configPath)."
            case .codexHooksFeatureDisabled(let configPath):
                "Codex hooks feature flag is disabled in \(configPath)."
            case .codexHooksUntrusted(let events, _):
                "Codex has not trusted Open Island hooks (\(events.joined(separator: ", "))). Run /hooks in Codex CLI or Trust in Codex Desktop settings."
            }
        }

        public var severity: Severity {
            switch self {
            case .otherHooksDetected, .codexHooksUntrusted:
                .info
            default:
                .error
            }
        }

        public var isAutoRepairable: Bool {
            switch self {
            case .staleCommandPath,
                 .binaryNotExecutable,
                 .manifestMissing,
                 .pluginMissing,
                 .managedHooksRemoved,
                 .codexHooksFeatureDisabled:
                true
            default:
                false
            }
        }
    }

    /// The integration a report covers. Adding an agent here is what makes it
    /// show up correctly in Settings diagnostics — the UI reads `displayName`
    /// instead of pattern-matching identifiers.
    public enum Agent: String, CaseIterable, Codable, Sendable {
        case claude
        case codex
        case openCode = "opencode"
        case cursor
        case gemini
        case qoder
        case qwenCode = "qwencode"
        case factory
        case codebuddy
        case kimi
        case grok
        case zcode
        case hermes
        case antigravity
        case pi
        case ohMyPi = "oh-my-pi"

        public var displayName: String {
            switch self {
            case .claude:      "Claude Code"
            case .codex:       "Codex"
            case .openCode:    "OpenCode"
            case .cursor:      "Cursor"
            case .gemini:      "Gemini CLI"
            case .qoder:       "Qoder"
            case .qwenCode:    "Qwen Code"
            case .factory:     "Factory"
            case .codebuddy:   "CodeBuddy"
            case .kimi:        "Kimi CLI"
            case .grok:        "Grok Build"
            case .zcode:       "ZCode"
            case .hermes:      "Hermes"
            case .antigravity: "Antigravity"
            case .pi:          "Pi"
            case .ohMyPi:      "Oh My Pi"
            }
        }

        public var agentIdentifier: AgentIdentifier {
            switch self {
            case .claude:      .claudeCode
            case .codex:       .codex
            case .openCode:    .openCode
            case .cursor:      .cursor
            case .gemini:      .gemini
            case .qoder:       .qoder
            case .qwenCode:    .qwenCode
            case .factory:     .factory
            case .codebuddy:   .codebuddy
            case .kimi:        .kimi
            case .grok:        .grok
            case .zcode:       .zcode
            case .hermes:      .hermes
            case .antigravity: .antigravity
            case .pi:          .pi
            case .ohMyPi:      .ohMyPi
            }
        }
    }

    public var agent: Agent
    public var issues: [Issue]
    public var binaryPath: String?
    public var configPath: String?

    public var id: Agent { agent }

    /// True when there are no errors (info-level notices are fine).
    public var isHealthy: Bool { errors.isEmpty }

    /// Only error-severity issues.
    public var errors: [Issue] {
        issues.filter { $0.severity == .error }
    }

    /// Only info-severity notices.
    public var notices: [Issue] {
        issues.filter { $0.severity == .info }
    }

    /// Issues that can be fixed by re-running install.
    public var repairableIssues: [Issue] {
        issues.filter(\.isAutoRepairable)
    }

    public init(agent: Agent, issues: [Issue] = [], binaryPath: String? = nil, configPath: String? = nil) {
        self.agent = agent
        self.issues = issues
        self.binaryPath = binaryPath
        self.configPath = configPath
    }
}

/// Performs deep health checks on hook installations, beyond the simple "managed hooks present" check.
public enum HookHealthCheck {
    /// Check Claude Code hook health.
    public static func checkClaude(
        claudeDirectory: URL = ClaudeConfigDirectory.resolved(),
        hooksBinaryURL: URL? = nil,
        managedHooksBinaryURL: URL = ManagedHooksBinary.defaultURL(),
        expectInstalled: Bool = false,
        fileManager: FileManager = .default
    ) -> HookHealthReport {
        let settingsURL = claudeDirectory.appendingPathComponent("settings.json")
        let manifestURL = claudeDirectory.appendingPathComponent(ClaudeHookInstallerManifest.fileName)
        let legacyManifestURL = claudeDirectory.appendingPathComponent(ClaudeHookInstallerManifest.legacyFileName)

        return checkJSONHooksAgent(
            agent: .claude,
            configURL: settingsURL,
            manifestURLs: [manifestURL, legacyManifestURL],
            expectInstalled: expectInstalled,
            requirePresenceCheck: true,
            detectClaudeIsland: true,
            managedHooksPresent: { data in
                let mutation = try? ClaudeHookInstaller.uninstallSettingsJSON(
                    existingData: data,
                    managedCommand: nil
                )
                return mutation?.managedHooksPresent == true
            },
            hooksBinaryURL: hooksBinaryURL,
            managedHooksBinaryURL: managedHooksBinaryURL,
            fileManager: fileManager
        )
    }

    /// Check Codex hook health.
    public static func checkCodex(
        codexDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true),
        hooksBinaryURL: URL? = nil,
        managedHooksBinaryURL: URL = ManagedHooksBinary.defaultURL(),
        expectInstalled: Bool = false,
        fileManager: FileManager = .default
    ) -> HookHealthReport {
        let hooksURL = codexDirectory.appendingPathComponent("hooks.json")
        let configURL = codexDirectory.appendingPathComponent("config.toml")
        let manifestURL = codexDirectory.appendingPathComponent(CodexHookInstallerManifest.fileName)
        let legacyManifestURL = codexDirectory.appendingPathComponent(CodexHookInstallerManifest.legacyFileName)

        var report = checkJSONHooksAgent(
            agent: .codex,
            configURL: hooksURL,
            manifestURLs: [manifestURL, legacyManifestURL],
            expectInstalled: expectInstalled,
            requirePresenceCheck: true,
            detectClaudeIsland: false,
            managedHooksPresent: { data in
                CodexHookInstaller.managedHooksPresent(in: data, managedCommand: nil)
            },
            hooksBinaryURL: hooksBinaryURL,
            managedHooksBinaryURL: managedHooksBinaryURL,
            fileManager: fileManager
        )

        let hooksData = try? Data(contentsOf: hooksURL)
        let hasManagedHooks = CodexHookInstaller.managedHooksPresent(in: hooksData, managedCommand: nil)
            || hasOpenIslandHooks(in: hooksURL, fileManager: fileManager)

        if hasManagedHooks || expectInstalled {
            let configContents = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
            if !CodexHookInstaller.isCodexHooksFeatureEnabled(in: configContents) {
                report.issues.append(.codexHooksFeatureDisabled(configPath: configURL.path))
            }

            if let hooksData, hasManagedHooks {
                let untrusted = untrustedCodexEvents(
                    hooksData: hooksData,
                    configContents: configContents,
                    hooksURL: hooksURL
                )
                if !untrusted.isEmpty {
                    report.issues.append(.codexHooksUntrusted(events: untrusted, configPath: configURL.path))
                }
            }
        }

        return report
    }

    /// Check OpenCode plugin health.
    public static func checkOpenCode(
        opencodeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/opencode", isDirectory: true),
        expectInstalled: Bool = false,
        fileManager: FileManager = .default
    ) -> HookHealthReport {
        var issues: [HookHealthReport.Issue] = []
        let pluginsDir = opencodeDirectory.appendingPathComponent("plugins", isDirectory: true)
        let pluginFileURL = pluginsDir.appendingPathComponent("open-island.js")

        if !fileManager.fileExists(atPath: pluginFileURL.path) {
            // Report when OpenCode already exists on disk or the user explicitly installed it.
            if expectInstalled || fileManager.fileExists(atPath: opencodeDirectory.path) {
                issues.append(.pluginMissing(expectedPath: pluginFileURL.path))
            }
        }

        return HookHealthReport(
            agent: .openCode,
            issues: issues,
            binaryPath: nil,
            configPath: pluginFileURL.path
        )
    }

    /// Runs health checks across all 16 supported hook and extension integrations.
    public static func checkAll(
        claudeDirectory: URL = ClaudeConfigDirectory.resolved(),
        codexDirectory: URL? = nil,
        grokDirectory: URL? = nil,
        kimiDirectory: URL? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        hooksBinaryURL: URL? = nil,
        managedHooksBinaryURL: URL = ManagedHooksBinary.defaultURL(),
        installedIntents: Set<AgentIdentifier> = [],
        fileManager: FileManager = .default
    ) -> [HookHealthReport] {
        var reports: [HookHealthReport] = []

        reports.append(
            checkClaude(
                claudeDirectory: claudeDirectory,
                hooksBinaryURL: hooksBinaryURL,
                managedHooksBinaryURL: managedHooksBinaryURL,
                expectInstalled: installedIntents.contains(.claudeCode),
                fileManager: fileManager
            )
        )
        reports.append(
            checkCodex(
                codexDirectory: codexDirectory ?? homeDirectory.appendingPathComponent(".codex", isDirectory: true),
                hooksBinaryURL: hooksBinaryURL,
                managedHooksBinaryURL: managedHooksBinaryURL,
                expectInstalled: installedIntents.contains(.codex),
                fileManager: fileManager
            )
        )
        reports.append(
            checkOpenCode(
                opencodeDirectory: homeDirectory.appendingPathComponent(".config/opencode", isDirectory: true),
                expectInstalled: installedIntents.contains(.openCode),
                fileManager: fileManager
            )
        )

        let optionalAgents: [HookHealthReport] = [
            checkCursor(
                cursorDirectory: homeDirectory.appendingPathComponent(".cursor", isDirectory: true),
                hooksBinaryURL: hooksBinaryURL,
                managedHooksBinaryURL: managedHooksBinaryURL,
                expectInstalled: installedIntents.contains(.cursor),
                fileManager: fileManager
            ),
            checkGemini(
                geminiDirectory: homeDirectory.appendingPathComponent(".gemini", isDirectory: true),
                hooksBinaryURL: hooksBinaryURL,
                managedHooksBinaryURL: managedHooksBinaryURL,
                expectInstalled: installedIntents.contains(.gemini),
                fileManager: fileManager
            ),
            checkClaudeFork(
                agent: .qoder,
                directory: homeDirectory.appendingPathComponent(".qoder", isDirectory: true),
                hooksBinaryURL: hooksBinaryURL,
                managedHooksBinaryURL: managedHooksBinaryURL,
                expectInstalled: installedIntents.contains(.qoder),
                fileManager: fileManager
            ),
            checkClaudeFork(
                agent: .qwenCode,
                directory: homeDirectory.appendingPathComponent(".qwen", isDirectory: true),
                hooksBinaryURL: hooksBinaryURL,
                managedHooksBinaryURL: managedHooksBinaryURL,
                expectInstalled: installedIntents.contains(.qwenCode),
                fileManager: fileManager
            ),
            checkClaudeFork(
                agent: .factory,
                directory: homeDirectory.appendingPathComponent(".factory", isDirectory: true),
                hooksBinaryURL: hooksBinaryURL,
                managedHooksBinaryURL: managedHooksBinaryURL,
                expectInstalled: installedIntents.contains(.factory),
                fileManager: fileManager
            ),
            checkClaudeFork(
                agent: .codebuddy,
                directory: homeDirectory.appendingPathComponent(".codebuddy", isDirectory: true),
                hooksBinaryURL: hooksBinaryURL,
                managedHooksBinaryURL: managedHooksBinaryURL,
                expectInstalled: installedIntents.contains(.codebuddy),
                fileManager: fileManager
            ),
            checkKimi(
                kimiDirectory: kimiDirectory ?? homeDirectory.appendingPathComponent(".kimi", isDirectory: true),
                hooksBinaryURL: hooksBinaryURL,
                managedHooksBinaryURL: managedHooksBinaryURL,
                expectInstalled: installedIntents.contains(.kimi),
                fileManager: fileManager
            ),
            checkGrok(
                grokDirectory: grokDirectory ?? homeDirectory.appendingPathComponent(".grok", isDirectory: true),
                hooksBinaryURL: hooksBinaryURL,
                managedHooksBinaryURL: managedHooksBinaryURL,
                expectInstalled: installedIntents.contains(.grok),
                fileManager: fileManager
            ),
            checkZCode(
                zcodeDirectory: homeDirectory.appendingPathComponent(".zcode/cli", isDirectory: true),
                hooksBinaryURL: hooksBinaryURL,
                managedHooksBinaryURL: managedHooksBinaryURL,
                expectInstalled: installedIntents.contains(.zcode),
                fileManager: fileManager
            ),
            checkHermes(
                hermesDirectory: homeDirectory.appendingPathComponent(".hermes", isDirectory: true),
                hooksBinaryURL: hooksBinaryURL,
                managedHooksBinaryURL: managedHooksBinaryURL,
                expectInstalled: installedIntents.contains(.hermes),
                fileManager: fileManager
            ),
            checkAntigravity(
                configDirectory: homeDirectory.appendingPathComponent(".gemini/config", isDirectory: true),
                hooksBinaryURL: hooksBinaryURL,
                managedHooksBinaryURL: managedHooksBinaryURL,
                expectInstalled: installedIntents.contains(.antigravity),
                fileManager: fileManager
            ),
            checkPiExtension(
                agent: .pi,
                agentDirectory: homeDirectory.appendingPathComponent(".pi/agent", isDirectory: true),
                expectInstalled: installedIntents.contains(.pi),
                fileManager: fileManager
            ),
            checkPiExtension(
                agent: .ohMyPi,
                agentDirectory: homeDirectory.appendingPathComponent(".omp/agent", isDirectory: true),
                expectInstalled: installedIntents.contains(.ohMyPi),
                fileManager: fileManager
            ),
        ]

        reports.append(contentsOf: optionalAgents)
        return reports
    }

    public static func checkClaudeFork(
        agent: HookHealthReport.Agent,
        directory: URL,
        hooksBinaryURL: URL? = nil,
        managedHooksBinaryURL: URL = ManagedHooksBinary.defaultURL(),
        expectInstalled: Bool = false,
        fileManager: FileManager = .default
    ) -> HookHealthReport {
        checkJSONHooksAgent(
            agent: agent,
            configURL: directory.appendingPathComponent("settings.json"),
            manifestURLs: [
                directory.appendingPathComponent(ClaudeHookInstallerManifest.fileName),
                directory.appendingPathComponent(ClaudeHookInstallerManifest.legacyFileName),
            ],
            expectInstalled: expectInstalled,
            requirePresenceCheck: false,
            detectClaudeIsland: false,
            managedHooksPresent: { data in
                let mutation = try? ClaudeHookInstaller.uninstallSettingsJSON(existingData: data, managedCommand: nil)
                return mutation?.managedHooksPresent == true
            },
            hooksBinaryURL: hooksBinaryURL,
            managedHooksBinaryURL: managedHooksBinaryURL,
            fileManager: fileManager
        )
    }

    public static func checkCursor(
        cursorDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cursor", isDirectory: true),
        hooksBinaryURL: URL? = nil,
        managedHooksBinaryURL: URL = ManagedHooksBinary.defaultURL(),
        expectInstalled: Bool = false,
        fileManager: FileManager = .default
    ) -> HookHealthReport {
        checkJSONHooksAgent(
            agent: .cursor,
            configURL: cursorDirectory.appendingPathComponent("hooks.json"),
            manifestURLs: [cursorDirectory.appendingPathComponent(CursorHookInstallerManifest.fileName)],
            expectInstalled: expectInstalled,
            requirePresenceCheck: false,
            detectClaudeIsland: false,
            managedHooksPresent: { data in
                let mutation = try? CursorHookInstaller.uninstallHooksJSON(existingData: data, managedCommand: nil)
                return mutation?.managedHooksPresent == true
            },
            hooksBinaryURL: hooksBinaryURL,
            managedHooksBinaryURL: managedHooksBinaryURL,
            fileManager: fileManager
        )
    }

    public static func checkGemini(
        geminiDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini", isDirectory: true),
        hooksBinaryURL: URL? = nil,
        managedHooksBinaryURL: URL = ManagedHooksBinary.defaultURL(),
        expectInstalled: Bool = false,
        fileManager: FileManager = .default
    ) -> HookHealthReport {
        checkJSONHooksAgent(
            agent: .gemini,
            configURL: geminiDirectory.appendingPathComponent("settings.json"),
            manifestURLs: [geminiDirectory.appendingPathComponent(GeminiHookInstallerManifest.fileName)],
            expectInstalled: expectInstalled,
            requirePresenceCheck: false,
            detectClaudeIsland: false,
            managedHooksPresent: { data in
                let mutation = try? GeminiHookInstaller.uninstallSettingsJSON(existingData: data, managedCommand: nil)
                return mutation?.managedHooksPresent == true
            },
            hooksBinaryURL: hooksBinaryURL,
            managedHooksBinaryURL: managedHooksBinaryURL,
            fileManager: fileManager
        )
    }

    public static func checkGrok(
        grokDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".grok", isDirectory: true),
        hooksBinaryURL: URL? = nil,
        managedHooksBinaryURL: URL = ManagedHooksBinary.defaultURL(),
        expectInstalled: Bool = false,
        fileManager: FileManager = .default
    ) -> HookHealthReport {
        let hooksURL = grokDirectory
            .appendingPathComponent("hooks", isDirectory: true)
            .appendingPathComponent(GrokHookInstaller.managedHooksFileName)
        return checkJSONHooksAgent(
            agent: .grok,
            configURL: hooksURL,
            manifestURLs: [grokDirectory.appendingPathComponent(GrokHookInstallerManifest.fileName)],
            expectInstalled: expectInstalled,
            requirePresenceCheck: false,
            detectClaudeIsland: false,
            managedHooksPresent: { data in
                GrokHookInstaller.managedHooksPresent(in: data, managedCommand: nil)
            },
            hooksBinaryURL: hooksBinaryURL,
            managedHooksBinaryURL: managedHooksBinaryURL,
            fileManager: fileManager
        )
    }

    public static func checkZCode(
        zcodeDirectory: URL = ZCodeHookInstallationManager.defaultDirectory,
        hooksBinaryURL: URL? = nil,
        managedHooksBinaryURL: URL = ManagedHooksBinary.defaultURL(),
        expectInstalled: Bool = false,
        fileManager: FileManager = .default
    ) -> HookHealthReport {
        checkJSONHooksAgent(
            agent: .zcode,
            configURL: zcodeDirectory.appendingPathComponent("config.json"),
            manifestURLs: [zcodeDirectory.appendingPathComponent(ZCodeHookInstallerManifest.fileName)],
            expectInstalled: expectInstalled,
            requirePresenceCheck: false,
            detectClaudeIsland: false,
            managedHooksPresent: { data in
                let mutation = try? ZCodeHookInstaller.uninstallConfigJSON(existingData: data, managedCommand: nil)
                return mutation?.managedHooksPresent == true
            },
            hooksBinaryURL: hooksBinaryURL,
            managedHooksBinaryURL: managedHooksBinaryURL,
            fileManager: fileManager
        )
    }

    public static func checkAntigravity(
        configDirectory: URL = AntigravityHookInstallationManager.defaultDirectory,
        hooksBinaryURL: URL? = nil,
        managedHooksBinaryURL: URL = ManagedHooksBinary.defaultURL(),
        expectInstalled: Bool = false,
        fileManager: FileManager = .default
    ) -> HookHealthReport {
        checkJSONHooksAgent(
            agent: .antigravity,
            configURL: configDirectory.appendingPathComponent("hooks.json"),
            manifestURLs: [configDirectory.appendingPathComponent(AntigravityHookInstallerManifest.fileName)],
            expectInstalled: expectInstalled,
            requirePresenceCheck: false,
            detectClaudeIsland: false,
            managedHooksPresent: { data in
                AntigravityHookInstaller.managedHooksPresent(in: data, managedCommand: nil)
            },
            hooksBinaryURL: hooksBinaryURL,
            managedHooksBinaryURL: managedHooksBinaryURL,
            fileManager: fileManager
        )
    }

    public static func checkKimi(
        kimiDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".kimi", isDirectory: true),
        hooksBinaryURL: URL? = nil,
        managedHooksBinaryURL: URL = ManagedHooksBinary.defaultURL(),
        expectInstalled: Bool = false,
        fileManager: FileManager = .default
    ) -> HookHealthReport {
        let configURL = kimiDirectory.appendingPathComponent("config.toml")
        let manifestURL = kimiDirectory.appendingPathComponent(KimiHookInstallerManifest.fileName)
        return checkTextHooksAgent(
            agent: .kimi,
            configURL: configURL,
            manifestURLs: [manifestURL],
            expectInstalled: expectInstalled,
            managedHooksPresent: { data in
                guard let text = String(data: data, encoding: .utf8) else { return false }
                return KimiHookInstaller.uninstallConfigTOML(existingContents: text, managedCommand: nil).managedHooksPresent
                    || containsOpenIslandTextHook(in: text)
            },
            hooksBinaryURL: hooksBinaryURL,
            managedHooksBinaryURL: managedHooksBinaryURL,
            fileManager: fileManager
        )
    }

    public static func checkHermes(
        hermesDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".hermes", isDirectory: true),
        hooksBinaryURL: URL? = nil,
        managedHooksBinaryURL: URL = ManagedHooksBinary.defaultURL(),
        expectInstalled: Bool = false,
        fileManager: FileManager = .default
    ) -> HookHealthReport {
        let configURL = hermesDirectory.appendingPathComponent("config.yaml")
        let manifestURL = hermesDirectory.appendingPathComponent(HermesHookInstallationManifest.fileName)
        return checkTextHooksAgent(
            agent: .hermes,
            configURL: configURL,
            manifestURLs: [manifestURL],
            expectInstalled: expectInstalled,
            managedHooksPresent: { data in
                let mutation = try? HermesHookInstaller.uninstallConfigYAML(existingData: data, managedCommand: nil)
                if mutation?.managedHooksPresent == true { return true }
                guard let text = String(data: data, encoding: .utf8) else { return false }
                return containsOpenIslandTextHook(in: text)
            },
            hooksBinaryURL: hooksBinaryURL,
            managedHooksBinaryURL: managedHooksBinaryURL,
            fileManager: fileManager
        )
    }

    public static func checkPiExtension(
        agent: HookHealthReport.Agent,
        agentDirectory: URL,
        expectInstalled: Bool = false,
        fileManager: FileManager = .default
    ) -> HookHealthReport {
        let extensionURL = agentDirectory
            .appendingPathComponent("extensions", isDirectory: true)
            .appendingPathComponent(PiExtensionInstallationManager.extensionFileName)
        let manifestURL = agentDirectory.appendingPathComponent(PiExtensionInstallerManifest.fileName)
        let hasManifest = fileManager.fileExists(atPath: manifestURL.path)
        let hasExtension = fileManager.fileExists(atPath: extensionURL.path)

        var issues: [HookHealthReport.Issue] = []
        if expectInstalled || hasManifest {
            if !hasExtension {
                issues.append(.pluginMissing(expectedPath: extensionURL.path))
            } else if !hasManifest {
                issues.append(.manifestMissing(expectedPath: manifestURL.path))
            }
        }

        return HookHealthReport(
            agent: agent,
            issues: issues,
            binaryPath: nil,
            configPath: extensionURL.path
        )
    }

    /// Inspects `config.toml` `[hooks.state]` sections and returns Codex hook event names
    /// that contain an Open Island command in `hooks.json` without a `trusted_hash` entry.
    public static func untrustedCodexEvents(
        hooksData: Data,
        configContents: String,
        hooksURL: URL
    ) -> [String] {
        // Older Codex versions without `[hooks.state]` do not store trust hashes on disk.
        guard configContents.contains("[hooks.state.") else {
            return []
        }

        guard let root = try? JSONSerialization.jsonObject(with: hooksData) as? [String: Any],
              let hooks = root["hooks"] as? [String: Any] else {
            return []
        }

        let trustedKeys = trustedCodexHookSuffixes(in: configContents, hooksURL: hooksURL)
        var untrusted: Set<String> = []

        for (eventName, value) in hooks {
            guard let groups = value as? [[String: Any]] else { continue }
            let snakeEvent = camelCaseToSnakeCase(eventName)

            for (groupIndex, group) in groups.enumerated() {
                guard let hookEntries = group["hooks"] as? [[String: Any]] else { continue }
                for (hookIndex, hook) in hookEntries.enumerated() {
                    guard let command = hook["command"] as? String else { continue }
                    let normalized = command.lowercased()
                    guard normalized.contains("openislandhooks") || normalized.contains("vibeislandhooks") else {
                        continue
                    }

                    let suffix = "\(snakeEvent):\(groupIndex):\(hookIndex)"
                    if !trustedKeys.contains(suffix) {
                        untrusted.insert(eventName)
                    }
                }
            }
        }

        return untrusted.sorted()
    }

    // MARK: - Private helpers

    private static func checkJSONHooksAgent(
        agent: HookHealthReport.Agent,
        configURL: URL,
        manifestURLs: [URL],
        expectInstalled: Bool,
        requirePresenceCheck: Bool,
        detectClaudeIsland: Bool,
        managedHooksPresent: (Data) -> Bool,
        hooksBinaryURL: URL?,
        managedHooksBinaryURL: URL,
        fileManager: FileManager
    ) -> HookHealthReport {
        let configExists = fileManager.fileExists(atPath: configURL.path)
        let manifestExists = manifestURLs.contains { fileManager.fileExists(atPath: $0.path) }
        let isRelevant = requirePresenceCheck || expectInstalled || manifestExists || configExists

        guard isRelevant else {
            return HookHealthReport(agent: agent, issues: [], binaryPath: nil, configPath: configURL.path)
        }

        var issues: [HookHealthReport.Issue] = []
        let configData = configExists ? (try? Data(contentsOf: configURL)) : nil
        let hasManagedHooks = configData.map { managedHooksPresent($0) || hasOpenIslandHooks(in: $0) } ?? false

        var resolvedBinaryPath: String?
        if requirePresenceCheck || expectInstalled || manifestExists || hasManagedHooks {
            resolvedBinaryPath = resolveBinaryPath(
                explicit: hooksBinaryURL,
                managed: managedHooksBinaryURL,
                fileManager: fileManager
            )
            if let path = resolvedBinaryPath {
                if !fileManager.isExecutableFile(atPath: path) {
                    issues.append(.binaryNotExecutable(path: path))
                }
            } else {
                issues.append(.binaryNotFound)
            }
        }

        if let data = configData {
            if (try? JSONSerialization.jsonObject(with: data)) == nil {
                issues.append(.configMalformedJSON(path: configURL.path))
            } else {
                for cmd in findStaleCommandPaths(in: data, fileManager: fileManager) {
                    issues.append(.staleCommandPath(recorded: cmd, configPath: configURL.path))
                }

                var otherNames = findThirdPartyHookNames(in: data)
                if detectClaudeIsland, containsClaudeIslandHook(in: data) {
                    otherNames.append("claude-island")
                }
                if !otherNames.isEmpty {
                    issues.append(.otherHooksDetected(names: otherNames.sorted()))
                }
            }
        }

        if (expectInstalled || manifestExists), !hasManagedHooks {
            let malformedAlreadyReported = issues.contains {
                if case .configMalformedJSON = $0 { return true }
                return false
            }
            if !malformedAlreadyReported {
                issues.append(.managedHooksRemoved(configPath: configURL.path))
            }
        }

        if hasManagedHooks, !manifestExists, let primaryManifest = manifestURLs.first {
            issues.append(.manifestMissing(expectedPath: primaryManifest.path))
        }

        return HookHealthReport(
            agent: agent,
            issues: issues,
            binaryPath: resolvedBinaryPath,
            configPath: configURL.path
        )
    }

    private static func checkTextHooksAgent(
        agent: HookHealthReport.Agent,
        configURL: URL,
        manifestURLs: [URL],
        expectInstalled: Bool,
        managedHooksPresent: (Data) -> Bool,
        hooksBinaryURL: URL?,
        managedHooksBinaryURL: URL,
        fileManager: FileManager
    ) -> HookHealthReport {
        let configExists = fileManager.fileExists(atPath: configURL.path)
        let manifestExists = manifestURLs.contains { fileManager.fileExists(atPath: $0.path) }
        guard expectInstalled || manifestExists || configExists else {
            return HookHealthReport(agent: agent, issues: [], binaryPath: nil, configPath: configURL.path)
        }

        var issues: [HookHealthReport.Issue] = []
        let configData = configExists ? (try? Data(contentsOf: configURL)) : nil
        let hasManagedHooks = configData.map(managedHooksPresent) ?? false

        var resolvedBinaryPath: String?
        if expectInstalled || manifestExists || hasManagedHooks {
            resolvedBinaryPath = resolveBinaryPath(
                explicit: hooksBinaryURL,
                managed: managedHooksBinaryURL,
                fileManager: fileManager
            )
            if let path = resolvedBinaryPath {
                if !fileManager.isExecutableFile(atPath: path) {
                    issues.append(.binaryNotExecutable(path: path))
                }
            } else {
                issues.append(.binaryNotFound)
            }
        }

        if let configData, let text = String(data: configData, encoding: .utf8) {
            for cmd in findStaleTextCommandPaths(in: text, fileManager: fileManager) {
                issues.append(.staleCommandPath(recorded: cmd, configPath: configURL.path))
            }
        }

        if (expectInstalled || manifestExists), !hasManagedHooks {
            issues.append(.managedHooksRemoved(configPath: configURL.path))
        }

        if hasManagedHooks, !manifestExists, let primaryManifest = manifestURLs.first {
            issues.append(.manifestMissing(expectedPath: primaryManifest.path))
        }

        return HookHealthReport(
            agent: agent,
            issues: issues,
            binaryPath: resolvedBinaryPath,
            configPath: configURL.path
        )
    }

    private static func resolveBinaryPath(
        explicit: URL?,
        managed: URL,
        fileManager: FileManager
    ) -> String? {
        if let explicit, fileManager.fileExists(atPath: explicit.path) {
            return explicit.path
        }

        if fileManager.fileExists(atPath: managed.path) {
            return managed.path
        }

        // Check all candidate URLs
        for candidate in ManagedHooksBinary.candidateURLs(fileManager: fileManager) {
            if fileManager.fileExists(atPath: candidate.path) {
                return candidate.path
            }
        }

        return nil
    }

    /// Recursively collects every string value associated with a `"command"` key in a JSON tree.
    private static func collectCommandStrings(in value: Any) -> [String] {
        var commands: [String] = []
        if let dict = value as? [String: Any] {
            if let command = dict["command"] as? String {
                commands.append(command)
            }
            for (_, nested) in dict {
                commands.append(contentsOf: collectCommandStrings(in: nested))
            }
        } else if let array = value as? [Any] {
            for element in array {
                commands.append(contentsOf: collectCommandStrings(in: element))
            }
        }
        return commands
    }

    /// Extracts command paths from hooks JSON and checks if they point to existing files.
    private static func findStaleCommandPaths(
        in data: Data,
        fileManager: FileManager
    ) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }

        var staleCommands: [String] = []
        var seenCommands: Set<String> = []

        for command in collectCommandStrings(in: root) {
            let normalized = command.lowercased()
            guard isOpenIslandHookCommand(normalized) else { continue }

            let binaryPath = extractBinaryPath(from: command)
            guard !binaryPath.isEmpty, !seenCommands.contains(binaryPath) else { continue }
            seenCommands.insert(binaryPath)

            if !fileManager.fileExists(atPath: binaryPath) {
                staleCommands.append(binaryPath)
            }
        }

        return staleCommands
    }

    private static func findStaleTextCommandPaths(
        in contents: String,
        fileManager: FileManager
    ) -> [String] {
        var staleCommands: [String] = []
        var seenCommands: Set<String> = []

        for rawLine in contents.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard let command = extractTextConfigCommandValue(from: trimmed) else { continue }
            let normalized = command.lowercased()
            guard isOpenIslandHookCommand(normalized) else { continue }

            let binaryPath = extractBinaryPath(from: command)
            guard !binaryPath.isEmpty, !seenCommands.contains(binaryPath) else { continue }
            seenCommands.insert(binaryPath)

            if !fileManager.fileExists(atPath: binaryPath) {
                staleCommands.append(binaryPath)
            }
        }

        return staleCommands
    }

    private static func extractTextConfigCommandValue(from trimmedLine: String) -> String? {
        guard !trimmedLine.isEmpty, !trimmedLine.hasPrefix("#") else { return nil }
        for prefix in ["command =", "command=", "command:"] {
            if let range = trimmedLine.range(of: prefix),
               range.lowerBound == trimmedLine.startIndex || trimmedLine.hasPrefix("- command:") {
                let rawValue = trimmedLine[range.upperBound...].trimmingCharacters(in: .whitespaces)
                return unquoteOuterQuotes(rawValue)
            }
        }
        return nil
    }

    private static func unquoteOuterQuotes(_ raw: String) -> String {
        if raw.count >= 2,
           (raw.hasPrefix("\"") && raw.hasSuffix("\"")) || (raw.hasPrefix("'") && raw.hasSuffix("'")) {
            return String(raw.dropFirst().dropLast())
        }
        return raw
    }

    private static func containsOpenIslandTextHook(in contents: String) -> Bool {
        let lower = contents.lowercased()
        return lower.contains("openislandhooks") || lower.contains("vibeislandhooks")
    }

    private static func isOpenIslandHookCommand(_ normalizedLowercased: String) -> Bool {
        normalizedLowercased.contains("openislandhooks")
            || normalizedLowercased.contains("vibeislandhooks")
            || normalizedLowercased.contains("open-island")
            || normalizedLowercased.contains("vibe-island")
    }

    /// Finds third-party (non-Open Island) hook command names for display.
    private static func findThirdPartyHookNames(in data: Data) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }

        var names: Set<String> = []
        for command in collectCommandStrings(in: root) {
            let normalized = command.lowercased()
            if isOpenIslandHookCommand(normalized) || normalized.contains("claude-island") {
                continue
            }
            let name = extractCommandName(from: command)
            if !name.isEmpty {
                names.insert(name)
            }
        }

        return names.sorted()
    }

    /// Checks if settings.json contains claude-island hooks.
    private static func containsClaudeIslandHook(in data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            return false
        }
        return collectCommandStrings(in: root).contains { $0.contains("claude-island-state.py") }
    }

    /// Checks whether any Open Island managed hooks exist in a config file.
    private static func hasOpenIslandHooks(in url: URL, fileManager: FileManager) -> Bool {
        guard let data = try? Data(contentsOf: url) else {
            return false
        }
        return hasOpenIslandHooks(in: data)
    }

    private static func hasOpenIslandHooks(in data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            return false
        }
        return collectCommandStrings(in: root).contains { command in
            let normalized = command.lowercased()
            return normalized.contains("openislandhooks") || normalized.contains("vibeislandhooks")
        }
    }

    private static func trustedCodexHookSuffixes(in configContents: String, hooksURL: URL) -> Set<String> {
        let candidatePrefixes = Set([
            hooksURL.path,
            hooksURL.standardizedFileURL.path,
            hooksURL.resolvingSymlinksInPath().path,
        ].map { "\($0):" })

        var currentSection: String?
        var trusted: Set<String> = []

        for rawLine in configContents.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("["), trimmed.hasSuffix("]") {
                currentSection = trimmed
                continue
            }

            guard let section = currentSection,
                  section.hasPrefix("[hooks.state."),
                  trimmed.hasPrefix("trusted_hash") else {
                continue
            }

            let eqParts = trimmed.split(separator: "=", maxSplits: 1)
            guard eqParts.count == 2 else { continue }
            let hashValue = eqParts[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            guard !hashValue.isEmpty else { continue }

            var inner = String(section.dropFirst("[hooks.state.".count).dropLast())
            inner = unquoteOuterQuotes(inner)

            for prefix in candidatePrefixes where inner.hasPrefix(prefix) {
                trusted.insert(String(inner.dropFirst(prefix.count)))
            }
        }

        return trusted
    }

    private static func camelCaseToSnakeCase(_ input: String) -> String {
        var result = ""
        for char in input {
            if char.isUppercase {
                if !result.isEmpty { result.append("_") }
                result.append(char.lowercased())
            } else {
                result.append(char)
            }
        }
        return result
    }

    /// Extracts the binary path from a potentially shell-quoted command string.
    /// e.g. "'/path/to/binary' --source claude" → "/path/to/binary"
    private static func extractBinaryPath(from command: String) -> String {
        let trimmed = command.trimmingCharacters(in: .whitespaces)

        if trimmed.hasPrefix("'") {
            // Shell-quoted path: find closing quote
            if let endQuote = trimmed.dropFirst().firstIndex(of: "'") {
                return String(trimmed[trimmed.index(after: trimmed.startIndex)..<endQuote])
            }
        }

        if trimmed.hasPrefix("\"") {
            if let endQuote = trimmed.dropFirst().firstIndex(of: "\"") {
                return String(trimmed[trimmed.index(after: trimmed.startIndex)..<endQuote])
            }
        }

        // No quoting — take the first word
        return String(trimmed.prefix(while: { !$0.isWhitespace }))
    }

    /// Extracts a human-readable name from a hook command.
    private static func extractCommandName(from command: String) -> String {
        let binaryPath = extractBinaryPath(from: command)
        let lastComponent = (binaryPath as NSString).lastPathComponent
        return lastComponent.isEmpty ? binaryPath : lastComponent
    }
}

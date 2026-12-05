import Foundation

/// Agents that support customizable primary config directories as well as
/// multiple secondary/enterprise profile directories.
public enum MultiConfigAgent: String, CaseIterable, Identifiable, Codable, Sendable {
    case claude
    case codex
    case grok
    case kimi

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex:  "Codex"
        case .grok:   "Grok"
        case .kimi:   "Kimi CLI"
        }
    }

    public var defaultFolderName: String {
        switch self {
        case .claude: ".claude"
        case .codex:  ".codex"
        case .grok:   ".grok"
        case .kimi:   ".kimi"
        }
    }

    public var agentIdentifier: AgentIdentifier {
        switch self {
        case .claude: .claudeCode
        case .codex:  .codex
        case .grok:   .grok
        case .kimi:   .kimi
        }
    }

    public var environmentOverrideKey: String {
        switch self {
        case .claude: "CLAUDE_CONFIG_DIR"
        case .codex:  "CODEX_HOME"
        case .grok:   "GROK_CONFIG_DIR"
        case .kimi:   "KIMI_CONFIG_DIR"
        }
    }

    public var customDirectoryDefaultsKey: String {
        switch self {
        case .claude: ClaudeConfigDirectory.defaultsKey
        case .codex:  "codex.configDirectory"
        case .grok:   "grok.configDirectory"
        case .kimi:   "kimi.configDirectory"
        }
    }

    public var extraDirectoriesDefaultsKey: String {
        "agentConfig.extraDirectories.\(rawValue)"
    }
}

/// Manages primary + extra branch configuration directories for multi-profile
/// CLI agents (`Claude`, `Codex`, `Grok`, `Kimi`).
public enum AgentConfigDirectories {
    public static func customPrimaryDirectory(
        for agent: MultiConfigAgent,
        defaults: UserDefaults = .standard
    ) -> URL? {
        guard let rawPath = defaults.string(forKey: agent.customDirectoryDefaultsKey),
              !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let expanded = (rawPath as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
    }

    public static func setCustomPrimaryDirectory(
        _ directory: URL?,
        for agent: MultiConfigAgent,
        defaults: UserDefaults = .standard
    ) {
        if let path = directory?.standardizedFileURL.path, !path.isEmpty {
            defaults.set(path, forKey: agent.customDirectoryDefaultsKey)
        } else {
            defaults.removeObject(forKey: agent.customDirectoryDefaultsKey)
        }
    }

    public static func primaryDirectory(
        for agent: MultiConfigAgent,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) -> URL {
        if let custom = customPrimaryDirectory(for: agent, defaults: defaults) {
            return custom
        }
        if let envPath = environment[agent.environmentOverrideKey],
           !envPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expanded = (envPath as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
        }
        return homeDirectory
            .appendingPathComponent(agent.defaultFolderName, isDirectory: true)
            .standardizedFileURL
    }

    public static func extraDirectories(
        for agent: MultiConfigAgent,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) -> [URL] {
        let primaryPath = primaryDirectory(
            for: agent,
            homeDirectory: homeDirectory,
            environment: environment,
            defaults: defaults
        ).path
        let rawList = defaults.stringArray(forKey: agent.extraDirectoriesDefaultsKey) ?? []
        var seen: Set<String> = [primaryPath]
        var result: [URL] = []

        for raw in rawList {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let url = URL(
                fileURLWithPath: (trimmed as NSString).expandingTildeInPath,
                isDirectory: true
            ).standardizedFileURL
            if seen.insert(url.path).inserted {
                result.append(url)
            }
        }
        return result
    }

    public static func addExtraDirectory(
        _ directory: URL,
        for agent: MultiConfigAgent,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) {
        let standardized = directory.standardizedFileURL
        let primaryPath = primaryDirectory(
            for: agent,
            homeDirectory: homeDirectory,
            environment: environment,
            defaults: defaults
        ).path
        guard standardized.path != primaryPath else { return }

        var existing = extraDirectories(
            for: agent,
            homeDirectory: homeDirectory,
            environment: environment,
            defaults: defaults
        ).map(\.path)
        if !existing.contains(standardized.path) {
            existing.append(standardized.path)
            defaults.set(existing, forKey: agent.extraDirectoriesDefaultsKey)
        }
    }

    public static func removeExtraDirectory(
        _ directory: URL,
        for agent: MultiConfigAgent,
        defaults: UserDefaults = .standard
    ) {
        let targetPath = directory.standardizedFileURL.path
        let filtered = (defaults.stringArray(forKey: agent.extraDirectoriesDefaultsKey) ?? [])
            .filter { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL.path != targetPath }
        if filtered.isEmpty {
            defaults.removeObject(forKey: agent.extraDirectoriesDefaultsKey)
        } else {
            defaults.set(filtered, forKey: agent.extraDirectoriesDefaultsKey)
        }
    }

    public static func allDirectories(
        for agent: MultiConfigAgent,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) -> [URL] {
        let primary = primaryDirectory(
            for: agent,
            homeDirectory: homeDirectory,
            environment: environment,
            defaults: defaults
        )
        let extras = extraDirectories(
            for: agent,
            homeDirectory: homeDirectory,
            environment: environment,
            defaults: defaults
        )
        return [primary] + extras
    }
}

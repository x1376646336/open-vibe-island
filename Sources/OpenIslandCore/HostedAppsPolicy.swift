import Foundation

public enum HostedAppHandlingMode: String, CaseIterable, Codable, Sendable {
    /// Open Island handles interactive permission prompts and questions as usual.
    case interactive
    /// Host IDE keeps ownership of approvals; Open Island passes hooks through without blocking
    /// and continues observing session progress & completion notifications.
    case observeOnly
}

public struct HostedAppRule: Equatable, Hashable, Identifiable, Codable, Sendable {
    public var appName: String
    public var mode: HostedAppHandlingMode
    public var isBuiltIn: Bool

    public var id: String {
        HostedAppPolicy.normalizeAppName(appName)
    }

    public init(
        appName: String,
        mode: HostedAppHandlingMode = .interactive,
        isBuiltIn: Bool = false
    ) {
        self.appName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.mode = mode
        self.isBuiltIn = isBuiltIn
    }
}

public enum HostedAppPolicy {
    public static let defaultsKey = "hostedApps.rules"

    public static let defaultRules: [HostedAppRule] = [
        HostedAppRule(appName: "Cursor", mode: .interactive, isBuiltIn: true),
        HostedAppRule(appName: "Antigravity", mode: .interactive, isBuiltIn: true),
        HostedAppRule(appName: "Visual Studio Code", mode: .interactive, isBuiltIn: true),
        HostedAppRule(appName: "Windsurf", mode: .interactive, isBuiltIn: true),
        HostedAppRule(appName: "Zed", mode: .interactive, isBuiltIn: true),
        HostedAppRule(appName: "Trae", mode: .interactive, isBuiltIn: true),
    ]

    public static func normalizeAppName(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasSuffix(".app") {
            trimmed = String(trimmed.dropLast(4))
        }
        return trimmed.lowercased()
    }

    public static func mergedWithBuiltIns(_ stored: [HostedAppRule]) -> [HostedAppRule] {
        var byID: [String: HostedAppRule] = [:]
        var orderedIDs: [String] = []

        for builtIn in defaultRules {
            byID[builtIn.id] = builtIn
            orderedIDs.append(builtIn.id)
        }
        for custom in stored {
            let id = custom.id
            guard !id.isEmpty else { continue }
            if let existing = byID[id] {
                byID[id] = HostedAppRule(
                    appName: existing.appName,
                    mode: custom.mode,
                    isBuiltIn: existing.isBuiltIn
                )
            } else {
                byID[id] = HostedAppRule(
                    appName: custom.appName,
                    mode: custom.mode,
                    isBuiltIn: false
                )
                orderedIDs.append(id)
            }
        }
        return orderedIDs.compactMap { byID[$0] }
    }

    public static func observeOnlyAppNames(from rules: [HostedAppRule]) -> Set<String> {
        Set(
            rules
                .filter { $0.mode == .observeOnly }
                .map { normalizeAppName($0.appName) }
                .filter { !$0.isEmpty }
        )
    }

    /// Returns a human-readable host app name if either `explicitHostApp` or
    /// `sessionHostApp` matches an app configured for `.observeOnly`.
    public static func matchedObserveOnlyHostApp(
        explicitHostApp: String?,
        sessionHostApp: String?,
        observeOnlyNames: Set<String>
    ) -> String? {
        guard !observeOnlyNames.isEmpty else { return nil }

        let candidates = [explicitHostApp, sessionHostApp].compactMap { raw -> String? in
            guard let raw else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        for candidate in candidates {
            let normalized = normalizeAppName(candidate)
            if observeOnlyNames.contains(normalized) {
                return candidate
            }
            if normalized == "code" && observeOnlyNames.contains("visual studio code") {
                return "Visual Studio Code"
            }
            if normalized == "visual studio code" && observeOnlyNames.contains("code") {
                return candidate
            }
        }
        return nil
    }
}

import Darwin
import Foundation

// MARK: - SSH Remote Host Profile & Command Builder

public enum RemoteHookAgentScope: String, Codable, CaseIterable, Identifiable, Sendable {
    case claude
    case codex
    case all

    public var id: String { rawValue }
}

public struct RemoteHostProfile: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var alias: String
    public var user: String
    public var host: String
    public var port: Int
    public var identityFile: String
    public var remoteSocketPath: String
    public var agentScope: RemoteHookAgentScope

    public init(
        id: UUID = UUID(),
        alias: String = "",
        user: String = "",
        host: String,
        port: Int = 22,
        identityFile: String = "",
        remoteSocketPath: String = "",
        agentScope: RemoteHookAgentScope = .claude
    ) {
        self.id = id
        self.alias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        self.user = user.trimmingCharacters(in: .whitespacesAndNewlines)
        self.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        self.port = (1...65535).contains(port) ? port : 22
        self.identityFile = identityFile.trimmingCharacters(in: .whitespacesAndNewlines)
        self.remoteSocketPath = remoteSocketPath.trimmingCharacters(in: .whitespacesAndNewlines)
        self.agentScope = agentScope
    }

    public var displayTitle: String {
        if !alias.isEmpty { return alias }
        if !host.isEmpty { return sshDestination }
        return "SSH Host"
    }

    public var sshDestination: String {
        if !user.isEmpty && !host.isEmpty {
            return "\(user)@\(host)"
        }
        if !host.isEmpty {
            return host
        }
        return alias.isEmpty ? "user@host" : alias
    }

    public func effectiveRemoteSocketPath(defaultSocketPath: String) -> String {
        remoteSocketPath.isEmpty ? defaultSocketPath : remoteSocketPath
    }
}

public enum RemoteSSHCommandBuilder {
    public static var defaultLocalSocketName: String {
        "open-island-\(getuid()).sock"
    }

    public static var defaultLocalSocketPath: String {
        "/tmp/\(defaultLocalSocketName)"
    }

    public static func shellQuote(_ value: String) -> String {
        guard !value.isEmpty else { return "''" }
        let safeSet = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-/@:~")
        if value.unicodeScalars.allSatisfy({ safeSet.contains($0) }) {
            return value
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    public static func deployCommand(
        for profile: RemoteHostProfile?,
        scriptPath: String = "./scripts/remote-setup.sh",
        defaultSocketPath: String = defaultLocalSocketPath
    ) -> String {
        var parts = [scriptPath]
        if let profile {
            if profile.port != 22 {
                parts.append(contentsOf: ["--port", "\(profile.port)"])
            }
            if !profile.identityFile.isEmpty {
                parts.append(contentsOf: ["--identity", shellQuote(profile.identityFile)])
            }
            if profile.agentScope != .claude {
                parts.append(contentsOf: ["--source", profile.agentScope.rawValue])
            }
            let remoteSock = profile.effectiveRemoteSocketPath(defaultSocketPath: defaultSocketPath)
            if remoteSock != defaultSocketPath {
                parts.append(contentsOf: ["--socket", shellQuote(remoteSock)])
            }
            parts.append(shellQuote(profile.sshDestination))
        } else {
            parts.append("user@host")
        }
        return parts.joined(separator: " ")
    }

    public static func tunnelCommand(
        for profile: RemoteHostProfile?,
        localSocketPath: String = defaultLocalSocketPath
    ) -> String {
        let dest = profile.map { shellQuote($0.sshDestination) } ?? "user@host"
        let remoteSock = profile?.effectiveRemoteSocketPath(defaultSocketPath: localSocketPath) ?? localSocketPath

        var parts = ["ssh"]
        if let profile, profile.port != 22 {
            parts.append(contentsOf: ["-p", "\(profile.port)"])
        }
        if let profile, !profile.identityFile.isEmpty {
            parts.append(contentsOf: ["-i", shellQuote(profile.identityFile)])
        }
        parts.append(contentsOf: [
            "-o", "ExitOnForwardFailure=yes",
            "-R", "\(shellQuote(remoteSock)):\(shellQuote(localSocketPath))",
            dest,
        ])
        return parts.joined(separator: " ")
    }

    public static func sshConfigBlock(
        for profile: RemoteHostProfile?,
        localSocketPath: String = defaultLocalSocketPath
    ) -> String {
        let hostAlias = profile?.displayTitle ?? "myserver"
        let remoteSock = profile?.effectiveRemoteSocketPath(defaultSocketPath: localSocketPath) ?? localSocketPath

        var lines = ["Host \(hostAlias)"]
        if let profile {
            if !profile.host.isEmpty && profile.host != hostAlias {
                lines.append("    HostName \(profile.host)")
            }
            if !profile.user.isEmpty {
                lines.append("    User \(profile.user)")
            }
            if profile.port != 22 {
                lines.append("    Port \(profile.port)")
            }
            if !profile.identityFile.isEmpty {
                lines.append("    IdentityFile \(profile.identityFile)")
            }
        }
        lines.append("    RemoteForward \(remoteSock) \(localSocketPath)")
        lines.append("    ServerAliveInterval 30")
        return lines.joined(separator: "\n")
    }

    public static func preflightShellSnippet(remoteSocketPath: String) -> String {
        let quotedSock = shellQuote(remoteSocketPath)
        return """
        python_ver="$(python3 --version 2>&1 | head -n 1 || true)"; \
        echo "OPEN_ISLAND_PY=${python_ver}"; \
        if [ -S \(quotedSock) ]; then echo "OPEN_ISLAND_SOCK=1"; else echo "OPEN_ISLAND_SOCK=0"; fi; \
        if [ -x "$HOME/.local/bin/open-island-hooks.py" ]; then echo "OPEN_ISLAND_HOOK=1"; else echo "OPEN_ISLAND_HOOK=0"; fi; \
        unlink_line="$(grep -hi '^StreamLocalBindUnlink' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null | tail -n 1 || true)"; \
        echo "OPEN_ISLAND_UNLINK=${unlink_line}"
        """
    }
}

// MARK: - ~/.ssh/config Discovery

public enum SSHConfigHostDiscovery {
    public static func discoverHosts(
        configURL: URL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".ssh/config"),
        fileManager: FileManager = .default
    ) -> [RemoteHostProfile] {
        guard fileManager.fileExists(atPath: configURL.path),
              let content = try? String(contentsOf: configURL, encoding: .utf8) else {
            return []
        }
        return parse(content)
    }

    public static func parse(_ contents: String) -> [RemoteHostProfile] {
        var result: [RemoteHostProfile] = []
        var currentAlias: String?
        var currentHostName: String?
        var currentUser: String = ""
        var currentPort: Int = 22
        var currentIdentityFile: String = ""

        func flushCurrent() {
            guard let alias = currentAlias, !alias.isEmpty else { return }
            let resolvedHost = (currentHostName?.isEmpty == false) ? currentHostName! : alias
            if !result.contains(where: { $0.alias == alias && $0.host == resolvedHost }) {
                result.append(
                    RemoteHostProfile(
                        alias: alias,
                        user: currentUser,
                        host: resolvedHost,
                        port: currentPort,
                        identityFile: currentIdentityFile
                    )
                )
            }
            currentAlias = nil
            currentHostName = nil
            currentUser = ""
            currentPort = 22
            currentIdentityFile = ""
        }

        for rawLine in contents.components(separatedBy: .newlines) {
            let uncommented = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            let trimmed = uncommented.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            guard let (key, value) = splitOption(trimmed) else { continue }
            switch key.lowercased() {
            case "host":
                flushCurrent()
                let patterns = value.split(whereSeparator: \.isWhitespace).map(String.init)
                if let concrete = patterns.first(where: { !$0.contains("*") && !$0.contains("?") && !$0.hasPrefix("!") }) {
                    currentAlias = concrete
                } else {
                    currentAlias = nil
                }
            case "match":
                flushCurrent()
                currentAlias = nil
            case "hostname":
                guard currentAlias != nil else { continue }
                currentHostName = value
            case "user":
                guard currentAlias != nil else { continue }
                currentUser = value
            case "port":
                guard currentAlias != nil, let parsed = Int(value), (1...65535).contains(parsed) else { continue }
                currentPort = parsed
            case "identityfile":
                guard currentAlias != nil, currentIdentityFile.isEmpty else { continue }
                currentIdentityFile = value.replacingOccurrences(of: "\"", with: "")
            default:
                break
            }
        }

        flushCurrent()
        return result
    }

    private static func splitOption(_ line: String) -> (String, String)? {
        if let eqIndex = line.firstIndex(of: "=") {
            let key = line[..<eqIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = line[line.index(after: eqIndex)...].trimmingCharacters(in: .whitespacesAndNewlines)
            return key.isEmpty || value.isEmpty ? nil : (key, value)
        }
        guard let wsIndex = line.firstIndex(where: \.isWhitespace) else { return nil }
        let key = String(line[..<wsIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
        let value = String(line[wsIndex...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty || value.isEmpty ? nil : (key, value)
    }
}

// MARK: - Local Socket & Remote SSH Preflight

public struct LocalBridgeSocketHealth: Equatable, Sendable {
    public let primaryPath: String
    public let primaryExists: Bool
    public let legacyPath: String
    public let legacyExists: Bool

    public var isListening: Bool {
        primaryExists || legacyExists
    }
}

public struct RemoteSSHPreflightReport: Equatable, Sendable {
    public let destination: String
    public let reachable: Bool
    public let pythonVersion: String?
    public let forwardedSocketPresent: Bool
    public let hookScriptPresent: Bool
    public let streamLocalBindUnlinkEnabled: Bool?
    public let rawError: String?
}

public enum RemoteSSHPreflightRunner {
    public static func localSocketHealth(fileManager: FileManager = .default) -> LocalBridgeSocketHealth {
        let primaryPath = BridgeSocketLocation.defaultURL.path
        let legacyPath = BridgeSocketLocation.legacyURL.path
        return LocalBridgeSocketHealth(
            primaryPath: primaryPath,
            primaryExists: fileManager.fileExists(atPath: primaryPath),
            legacyPath: legacyPath,
            legacyExists: fileManager.fileExists(atPath: legacyPath)
        )
    }

    public static func parsePreflightOutput(
        _ output: String,
        destination: String,
        exitStatus: Int32,
        timedOut: Bool
    ) -> RemoteSSHPreflightReport {
        if timedOut {
            return RemoteSSHPreflightReport(
                destination: destination,
                reachable: false,
                pythonVersion: nil,
                forwardedSocketPresent: false,
                hookScriptPresent: false,
                streamLocalBindUnlinkEnabled: nil,
                rawError: "SSH connection timed out"
            )
        }

        var values: [String: String] = [:]
        for line in output.components(separatedBy: .newlines) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
            let val = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if key.hasPrefix("OPEN_ISLAND_") {
                values[key] = val
            }
        }

        let reachable = exitStatus == 0 && values["OPEN_ISLAND_PY"] != nil
        guard reachable else {
            return RemoteSSHPreflightReport(
                destination: destination,
                reachable: false,
                pythonVersion: nil,
                forwardedSocketPresent: false,
                hookScriptPresent: false,
                streamLocalBindUnlinkEnabled: nil,
                rawError: "SSH exit \(exitStatus)"
            )
        }

        let rawPy = values["OPEN_ISLAND_PY"] ?? ""
        let pythonVersion = rawPy.isEmpty ? nil : rawPy
        let sockPresent = values["OPEN_ISLAND_SOCK"] == "1"
        let hookPresent = values["OPEN_ISLAND_HOOK"] == "1"

        let unlinkRaw = (values["OPEN_ISLAND_UNLINK"] ?? "").lowercased()
        let unlinkEnabled: Bool?
        if unlinkRaw.contains("yes") {
            unlinkEnabled = true
        } else if unlinkRaw.contains("no") {
            unlinkEnabled = false
        } else {
            unlinkEnabled = nil
        }

        return RemoteSSHPreflightReport(
            destination: destination,
            reachable: true,
            pythonVersion: pythonVersion,
            forwardedSocketPresent: sockPresent,
            hookScriptPresent: hookPresent,
            streamLocalBindUnlinkEnabled: unlinkEnabled,
            rawError: nil
        )
    }

    public static func runPreflight(
        for profile: RemoteHostProfile,
        defaultSocketPath: String = RemoteSSHCommandBuilder.defaultLocalSocketPath,
        sshExecutable: String = "/usr/bin/ssh",
        timeout: TimeInterval = 5.0
    ) -> RemoteSSHPreflightReport {
        var args = [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=4",
        ]
        if profile.port != 22 {
            args.append(contentsOf: ["-p", "\(profile.port)"])
        }
        if !profile.identityFile.isEmpty {
            args.append(contentsOf: ["-i", profile.identityFile])
        }
        let remoteSock = profile.effectiveRemoteSocketPath(defaultSocketPath: defaultSocketPath)
        args.append(profile.sshDestination)
        args.append(RemoteSSHCommandBuilder.preflightShellSnippet(remoteSocketPath: remoteSock))

        guard let result = SubprocessRunner.run(
            executablePath: sshExecutable,
            arguments: args,
            timeout: timeout
        ) else {
            return RemoteSSHPreflightReport(
                destination: profile.sshDestination,
                reachable: false,
                pythonVersion: nil,
                forwardedSocketPresent: false,
                hookScriptPresent: false,
                streamLocalBindUnlinkEnabled: nil,
                rawError: "Unable to spawn ssh"
            )
        }

        return parsePreflightOutput(
            result.standardOutput ?? "",
            destination: profile.sshDestination,
            exitStatus: result.exitStatus,
            timedOut: result.timedOut
        )
    }
}

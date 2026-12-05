import AppKit
import Darwin
import Foundation
import OpenIslandCore

struct LocalListeningPort: Equatable, Hashable, Identifiable, Sendable {
    var id: String { "\(pid):\(port)" }
    let pid: Int32
    let port: Int
    let processName: String
    let workingDirectory: String?

    var browserURL: URL? {
        URL(string: "http://localhost:\(port)")
    }
}

enum LocalPortDiscovery {
    struct RawSocket: Equatable, Sendable {
        let pid: Int32
        let processName: String
        let port: Int
    }

    typealias CommandRunner = @Sendable (_ executablePath: String, _ arguments: [String]) -> String?

    static func defaultCommandRunner(executablePath: String, arguments: [String]) -> String? {
        // Guard locally via POSIX process spawn to avoid blocking on wedged lsof.
        let pipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }

        let deadline = Date().addingTimeInterval(0.45)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        if process.isRunning {
            process.terminate()
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)
    }

    /// Parses `lsof -nP -iTCP -sTCP:LISTEN -Fpcn` output into unique `(pid, processName, port)` records.
    static func parseLsofListenPorts(_ output: String, excludedPID: pid_t = getpid()) -> [RawSocket] {
        var currentPID: Int32?
        var currentName = ""
        var seen: Set<String> = []
        var results: [RawSocket] = []

        for rawLine in output.split(whereSeparator: \.isNewline) {
            guard let prefix = rawLine.first else { continue }
            let value = String(rawLine.dropFirst())

            switch prefix {
            case "p":
                currentPID = Int32(value)
                currentName = ""
            case "c":
                currentName = value
            case "n":
                guard let pid = currentPID, pid > 1, pid != excludedPID else { continue }
                guard let port = extractLocalListenPort(from: value) else { continue }
                let dedupeKey = "\(pid):\(port)"
                if seen.insert(dedupeKey).inserted {
                    results.append(
                        RawSocket(
                            pid: pid,
                            processName: currentName.isEmpty ? "server" : currentName,
                            port: port
                        )
                    )
                }
            default:
                break
            }
        }

        return results
    }

    static func extractLocalListenPort(from networkName: String) -> Int? {
        guard let colonIndex = networkName.lastIndex(of: ":") else {
            return nil
        }
        let hostPart = String(networkName[..<colonIndex]).lowercased()
        let portString = String(networkName[networkName.index(after: colonIndex)...])
        guard let port = Int(portString), (1...65535).contains(port) else {
            return nil
        }

        // Accept wildcard binds (*, 0.0.0.0, ::, [::]) and loopback binds (127.0.0.1, ::1, [::1]).
        let allowedHosts: Set<String> = [
            "*",
            "0.0.0.0",
            "::",
            "[::]",
            "127.0.0.1",
            "localhost",
            "::1",
            "[::1]",
        ]
        guard allowedHosts.contains(hostPart) else {
            return nil
        }
        return port
    }

    /// Parses `lsof -a -p <pids> -d cwd -Fpn` output into `[pid: cwdPath]`.
    static func parseLsofWorkingDirectories(_ output: String) -> [Int32: String] {
        var currentPID: Int32?
        var map: [Int32: String] = [:]

        for rawLine in output.split(whereSeparator: \.isNewline) {
            guard let prefix = rawLine.first else { continue }
            let value = String(rawLine.dropFirst())

            switch prefix {
            case "p":
                currentPID = Int32(value)
            case "n":
                guard let pid = currentPID, !value.isEmpty else { continue }
                map[pid] = URL(fileURLWithPath: value).standardizedFileURL.path
            default:
                break
            }
        }

        return map
    }

    static func discoverListeningPorts(
        homeDirectory: String = NSHomeDirectory(),
        excludedPID: pid_t = getpid(),
        commandRunner: CommandRunner = defaultCommandRunner
    ) -> [LocalListeningPort] {
        guard let listenOutput = commandRunner(
            "/usr/sbin/lsof",
            ["-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcn"]
        ) else {
            return []
        }

        let rawSockets = parseLsofListenPorts(listenOutput, excludedPID: excludedPID)
        guard !rawSockets.isEmpty else {
            return []
        }

        let uniquePIDs = Array(Set(rawSockets.map(\.pid))).sorted()
        let pidArgument = uniquePIDs.map(String.init).joined(separator: ",")
        let cwdOutput = commandRunner(
            "/usr/sbin/lsof",
            ["-a", "-p", pidArgument, "-d", "cwd", "-Fpn"]
        ) ?? ""
        let cwds = parseLsofWorkingDirectories(cwdOutput)
        let normalizedHome = URL(fileURLWithPath: homeDirectory).standardizedFileURL.path

        return rawSockets.compactMap { socket in
            let cwd = cwds[socket.pid]
            if let cwd, (cwd == "/" || cwd == normalizedHome) {
                return nil
            }
            return LocalListeningPort(
                pid: socket.pid,
                port: socket.port,
                processName: socket.processName,
                workingDirectory: cwd
            )
        }
    }

    /// Associates discovered local listening ports with live sessions sharing
    /// the same (or parent/child) workspace directory.
    static func matchPorts(
        _ ports: [LocalListeningPort],
        to sessions: [AgentSession],
        homeDirectory: String = NSHomeDirectory()
    ) -> [String: [LocalListeningPort]] {
        guard !ports.isEmpty else { return [:] }
        let normalizedHome = URL(fileURLWithPath: homeDirectory).standardizedFileURL.path
        var matched: [String: [LocalListeningPort]] = [:]

        for session in sessions where session.isProcessAlive {
            guard let rawWorkingDir = session.jumpTarget?.workingDirectory,
                  !rawWorkingDir.isEmpty else {
                continue
            }
            let sessionDir = URL(fileURLWithPath: rawWorkingDir).standardizedFileURL.path
            guard sessionDir != "/" && sessionDir != normalizedHome else {
                continue
            }

            var seenPorts: Set<String> = []
            var sessionPorts: [LocalListeningPort] = []

            for entry in ports {
                guard let portDir = entry.workingDirectory else { continue }
                let sameOrNested = portDir == sessionDir
                    || portDir.hasPrefix(sessionDir + "/")
                    || sessionDir.hasPrefix(portDir + "/")
                guard sameOrNested else { continue }

                if seenPorts.insert(entry.id).inserted {
                    sessionPorts.append(entry)
                }
            }

            if !sessionPorts.isEmpty {
                matched[session.id] = sessionPorts.sorted {
                    if $0.port == $1.port { return $0.pid < $1.pid }
                    return $0.port < $1.port
                }
            }
        }

        return matched
    }
}

@MainActor
@Observable
final class LocalPortMonitor {
    private static let minRefreshInterval: TimeInterval = 5.0

    var portsBySessionID: [String: [LocalListeningPort]] = [:]

    @ObservationIgnored private var lastRefreshAt: Date = .distantPast
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private let openURLAction: @MainActor @Sendable (URL) -> Void
    @ObservationIgnored private let killAction: @Sendable (Int32, Int32) -> Int32
    @ObservationIgnored private let portDiscoverer: @Sendable () -> [LocalListeningPort]

    init(
        openURLAction: @escaping @MainActor @Sendable (URL) -> Void = { url in
            NSWorkspace.shared.open(url)
        },
        killAction: @escaping @Sendable (Int32, Int32) -> Int32 = { pid, signal in
            Darwin.kill(pid, signal)
        },
        portDiscoverer: @escaping @Sendable () -> [LocalListeningPort] = {
            LocalPortDiscovery.discoverListeningPorts()
        }
    ) {
        self.openURLAction = openURLAction
        self.killAction = killAction
        self.portDiscoverer = portDiscoverer
    }

    func ports(for sessionID: String) -> [LocalListeningPort] {
        portsBySessionID[sessionID] ?? []
    }

    func refreshIfNeeded(for sessions: [AgentSession], force: Bool = false) {
        let liveWithDir = sessions.filter {
            $0.isProcessAlive && ($0.jumpTarget?.workingDirectory?.isEmpty == false)
        }
        guard !liveWithDir.isEmpty else {
            if !portsBySessionID.isEmpty {
                portsBySessionID = [:]
            }
            return
        }

        let now = Date.now
        guard force || now.timeIntervalSince(lastRefreshAt) >= Self.minRefreshInterval else {
            return
        }
        guard !isRefreshing else { return }

        isRefreshing = true
        lastRefreshAt = now
        let discoverer = self.portDiscoverer
        let snapshotSessions = liveWithDir

        Task { [weak self] in
            let discovered = await Task.detached(priority: .utility) {
                discoverer()
            }.value
            guard let self else { return }
            let next = LocalPortDiscovery.matchPorts(discovered, to: snapshotSessions)
            if self.portsBySessionID != next {
                self.portsBySessionID = next
            }
            self.isRefreshing = false
        }
    }

    func openInBrowser(_ port: LocalListeningPort) {
        guard let url = port.browserURL else { return }
        openURLAction(url)
    }

    @discardableResult
    func stopProcess(_ entry: LocalListeningPort, sessions: [AgentSession]) -> Bool {
        guard entry.pid > 1, entry.pid != getpid() else {
            return false
        }
        let result = killAction(entry.pid, SIGTERM)
        guard result == 0 else {
            return false
        }
        // Optimistically remove this PID immediately before the next lsof sweep.
        for (sessionID, list) in portsBySessionID {
            let filtered = list.filter { $0.pid != entry.pid }
            if filtered.isEmpty {
                portsBySessionID.removeValue(forKey: sessionID)
            } else if filtered.count != list.count {
                portsBySessionID[sessionID] = filtered
            }
        }
        refreshIfNeeded(for: sessions, force: true)
        return true
    }
}

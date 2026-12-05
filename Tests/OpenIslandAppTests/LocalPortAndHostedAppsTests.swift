import Darwin
import Foundation
import Testing
@testable import OpenIslandApp
import OpenIslandCore

private final class URLBox: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    func record(_ url: URL) {
        lock.withLock { urls.append(url) }
    }

    func snapshot() -> [URL] {
        lock.withLock { urls }
    }
}

private final class SignalBox: @unchecked Sendable {
    private let lock = NSLock()
    private var signals: [(pid: Int32, signal: Int32)] = []

    func record(pid: Int32, signal: Int32) {
        lock.withLock { signals.append((pid, signal)) }
    }

    func snapshot() -> [(pid: Int32, signal: Int32)] {
        lock.withLock { signals }
    }
}

@MainActor
@Suite(.serialized)
struct LocalPortAndHostedAppsTests {
    init() {
        UserDefaults.standard.removeObject(forKey: HostedAppPolicy.defaultsKey)
        UserDefaults.standard.removeObject(forKey: "app.suppressFrontmostNotifications")
    }

    @Test
    func lsofParserExtractsLoopbackWildcardPortsAndWorkingDirectories() {
        let listenOutput = """
        p4201
        cnode
        n127.0.0.1:5173
        n[::1]:5173
        n192.168.1.25:9000
        p4202
        cpython3
        n*:8080
        p9999
        cSelfApp
        n127.0.0.1:4444
        """

        let parsed = LocalPortDiscovery.parseLsofListenPorts(listenOutput, excludedPID: 9999)
        #expect(parsed.count == 2)
        #expect(parsed[0] == LocalPortDiscovery.RawSocket(pid: 4201, processName: "node", port: 5173))
        #expect(parsed[1] == LocalPortDiscovery.RawSocket(pid: 4202, processName: "python3", port: 8080))

        let cwdOutput = """
        p4201
        n/tmp/project-web/frontend
        p4202
        n/tmp/project-api
        """
        let cwds = LocalPortDiscovery.parseLsofWorkingDirectories(cwdOutput)
        #expect(cwds[4201] == "/tmp/project-web/frontend")
        #expect(cwds[4202] == "/tmp/project-api")
    }

    @Test
    func matchPortsAssociatesServersByWorkspaceDirectoryAndSkipsRootOrHome() {
        let home = "/Users/tester"
        var webSession = AgentSession(
            id: "web-1",
            title: "Claude · web",
            tool: .claudeCode,
            origin: .live,
            attachmentState: .attached,
            phase: .running,
            summary: "Running",
            updatedAt: .now,
            jumpTarget: JumpTarget(
                terminalApp: "Ghostty",
                workspaceName: "project-web",
                paneTitle: "web",
                workingDirectory: "/tmp/project-web"
            )
        )
        webSession.isProcessAlive = true

        var deadSession = AgentSession(
            id: "dead-1",
            title: "Codex · dead",
            tool: .codex,
            origin: .live,
            attachmentState: .attached,
            phase: .completed,
            summary: "Done",
            updatedAt: .now,
            jumpTarget: JumpTarget(
                terminalApp: "Terminal",
                workspaceName: "project-api",
                paneTitle: "api",
                workingDirectory: "/tmp/project-api"
            )
        )
        deadSession.isProcessAlive = false

        let discovered = [
            LocalListeningPort(pid: 101, port: 5173, processName: "vite", workingDirectory: "/tmp/project-web/apps/ui"),
            LocalListeningPort(pid: 102, port: 3000, processName: "next", workingDirectory: "/tmp/project-web"),
            LocalListeningPort(pid: 103, port: 8000, processName: "uvicorn", workingDirectory: "/tmp/project-api"),
            LocalListeningPort(pid: 104, port: 5000, processName: "ControlCenter", workingDirectory: "/"),
            LocalListeningPort(pid: 105, port: 7000, processName: "home-daemon", workingDirectory: home),
        ]

        let matched = LocalPortDiscovery.matchPorts(
            discovered,
            to: [webSession, deadSession],
            homeDirectory: home
        )

        #expect(matched["web-1"]?.map(\.port) == [3000, 5173])
        #expect(matched["dead-1"] == nil)
    }

    @Test
    func localPortMonitorOpensBrowserAndSendsSIGTERMOptimistically() async {
        let openedURLs = URLBox()
        let sentSignals = SignalBox()

        let samplePort = LocalListeningPort(
            pid: 5512,
            port: 3000,
            processName: "node",
            workingDirectory: "/tmp/workspace"
        )

        let monitor = LocalPortMonitor(
            openURLAction: { url in openedURLs.record(url) },
            killAction: { pid, sig in
                sentSignals.record(pid: pid, signal: sig)
                return 0
            },
            portDiscoverer: { [] }
        )
        monitor.portsBySessionID = ["s1": [samplePort]]

        monitor.openInBrowser(samplePort)
        #expect(openedURLs.snapshot() == [URL(string: "http://localhost:3000")!])

        let stopped = monitor.stopProcess(samplePort, sessions: [])
        #expect(stopped)
        #expect(sentSignals.snapshot().first?.pid == 5512)
        #expect(sentSignals.snapshot().first?.signal == SIGTERM)
        #expect(monitor.ports(for: "s1").isEmpty)
    }

    @Test
    func appModelHostedObserveOnlyRulesExcludeInteractiveApprovalsButAllowCompletions() async {
        let model = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false },
            notificationSoundPlayer: { _, _ in }
        )

        model.setHostedAppMode(.observeOnly, for: "cursor")
        model.addHostedAppRule(name: "PyCharm", mode: .observeOnly)

        var cursorSession = AgentSession(
            id: "cursor-hosted",
            title: "Claude · cursor",
            tool: .claudeCode,
            origin: .live,
            attachmentState: .attached,
            phase: .waitingForApproval,
            summary: "Allow Bash",
            updatedAt: .now,
            permissionRequest: PermissionRequest(
                title: "Allow Bash",
                summary: "Run tests",
                affectedPath: "swift test",
                toolName: "Bash"
            ),
            jumpTarget: JumpTarget(
                terminalApp: "Cursor",
                workspaceName: "repo",
                paneTitle: "cursor",
                workingDirectory: "/tmp/repo"
            )
        )
        cursorSession.isProcessAlive = true

        model.state = SessionState(sessions: [cursorSession])

        #expect(model.isObserveOnlyHostedSession(cursorSession))
        #expect(model.pendingApprovalSessions.isEmpty)

        // Completion notifications still surface for observe-only hosted sessions.
        model.applyTrackedEvent(
            .sessionCompleted(
                SessionCompleted(
                    sessionID: "cursor-hosted",
                    summary: "Finished tests",
                    timestamp: Date().addingTimeInterval(2)
                )
            )
        )
        await model.finishPendingNotificationWork()
        #expect(model.activeIslandCardSession?.id == "cursor-hosted")
        #expect(model.activeIslandCardSession?.phase == .completed)
    }
}

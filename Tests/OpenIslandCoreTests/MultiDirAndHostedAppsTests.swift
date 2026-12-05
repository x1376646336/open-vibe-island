import Dispatch
import Foundation
import Testing
@testable import OpenIslandCore

struct MultiDirAndHostedAppsTests {
    @Test
    func agentConfigDirectoriesPrimaryEnvAndExtraBranches() throws {
        let suiteName = "MultiDirTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-multidir-\(UUID().uuidString)", isDirectory: true)
        let customCodex = tempHome.appendingPathComponent("enterprise/codex", isDirectory: true)
        let branchA = tempHome.appendingPathComponent("profiles/codex-work", isDirectory: true)
        let branchB = tempHome.appendingPathComponent("profiles/codex-client", isDirectory: true)

        // Default resolution & env fallback
        let envDir = tempHome.appendingPathComponent("env-codex", isDirectory: true)
        #expect(
            AgentConfigDirectories.primaryDirectory(
                for: .codex,
                homeDirectory: tempHome,
                environment: [:],
                defaults: defaults
            ) == tempHome.appendingPathComponent(".codex", isDirectory: true).standardizedFileURL
        )
        #expect(
            AgentConfigDirectories.primaryDirectory(
                for: .codex,
                homeDirectory: tempHome,
                environment: ["CODEX_HOME": envDir.path],
                defaults: defaults
            ) == envDir.standardizedFileURL
        )

        // Custom primary overrides env
        AgentConfigDirectories.setCustomPrimaryDirectory(customCodex, for: .codex, defaults: defaults)
        #expect(
            AgentConfigDirectories.primaryDirectory(
                for: .codex,
                homeDirectory: tempHome,
                environment: ["CODEX_HOME": envDir.path],
                defaults: defaults
            ) == customCodex.standardizedFileURL
        )

        // Extra branch directories ignore duplicates of primary or themselves
        AgentConfigDirectories.addExtraDirectory(customCodex, for: .codex, homeDirectory: tempHome, defaults: defaults)
        AgentConfigDirectories.addExtraDirectory(branchA, for: .codex, homeDirectory: tempHome, defaults: defaults)
        AgentConfigDirectories.addExtraDirectory(branchA, for: .codex, homeDirectory: tempHome, defaults: defaults)
        AgentConfigDirectories.addExtraDirectory(branchB, for: .codex, homeDirectory: tempHome, defaults: defaults)

        let all = AgentConfigDirectories.allDirectories(for: .codex, homeDirectory: tempHome, defaults: defaults)
        #expect(all == [customCodex.standardizedFileURL, branchA.standardizedFileURL, branchB.standardizedFileURL])

        AgentConfigDirectories.removeExtraDirectory(branchA, for: .codex, defaults: defaults)
        #expect(AgentConfigDirectories.extraDirectories(for: .codex, homeDirectory: tempHome, defaults: defaults) == [branchB.standardizedFileURL])
    }

    @Test
    func hostedAppPolicyMergesBuiltInsAndMatchesAliases() {
        let merged = HostedAppPolicy.mergedWithBuiltIns([
            HostedAppRule(appName: "Cursor", mode: .observeOnly),
            HostedAppRule(appName: "PyCharm.app", mode: .observeOnly),
        ])

        let cursorRule = merged.first { $0.id == "cursor" }
        #expect(cursorRule?.isBuiltIn == true)
        #expect(cursorRule?.mode == .observeOnly)

        let customRule = merged.first { $0.id == "pycharm" }
        #expect(customRule?.isBuiltIn == false)
        #expect(customRule?.mode == .observeOnly)

        let observeOnlySet = HostedAppPolicy.observeOnlyAppNames(from: merged + [
            HostedAppRule(appName: "Visual Studio Code", mode: .observeOnly, isBuiltIn: true),
        ])
        #expect(HostedAppPolicy.matchedObserveOnlyHostApp(explicitHostApp: "Cursor.app", sessionHostApp: nil, observeOnlyNames: observeOnlySet) == "Cursor.app")
        #expect(HostedAppPolicy.matchedObserveOnlyHostApp(explicitHostApp: "Code", sessionHostApp: nil, observeOnlyNames: observeOnlySet) == "Visual Studio Code")
        #expect(HostedAppPolicy.matchedObserveOnlyHostApp(explicitHostApp: "Ghostty", sessionHostApp: nil, observeOnlyNames: observeOnlySet) == nil)
    }

    @Test
    func bridgeServerObserveOnlyHostedAppsPassThroughApprovalsWithoutBlocking() async throws {
        let socketURL = BridgeSocketLocation.uniqueTestURL()
        let server = BridgeServer(socketURL: socketURL)
        try server.start()
        defer { server.stop() }

        server.setObserveOnlyHostApps(["cursor", "antigravity"])

        let observer = LocalBridgeClient(socketURL: socketURL)
        let stream = try observer.connect()
        defer { observer.disconnect() }
        try await observer.send(.registerClient(role: .observer))
        var iterator = stream.makeAsyncIterator()

        // Wait a beat for setObserveOnlyHostApps to apply on bridgeServer queue.
        try await Task.sleep(for: .milliseconds(25))

        // 1. Claude hosted in Cursor passes through immediately (.acknowledged) without blocking.
        let cursorPermission = ClaudeHookPayload(
            cwd: "/tmp/worktree",
            hookEventName: .permissionRequest,
            sessionID: "claude-cursor-1",
            toolName: "Bash",
            toolInput: .object(["command": .string("swift test")]),
            terminalApp: "Cursor"
        )
        let cursorResponse = try await sendOnGCD(.processClaudeHook(cursorPermission), socketURL: socketURL)
        #expect(cursorResponse == .acknowledged)

        let observedCursorUpdate = try await nextEvent(from: &iterator, maxEvents: 8) { event in
            if case let .activityUpdated(update) = event {
                return update.sessionID == "claude-cursor-1" && update.summary.contains("Cursor")
            }
            return false
        }
        if case let .activityUpdated(update) = observedCursorUpdate {
            #expect(update.phase == .running)
        } else {
            Issue.record("Expected observe-only activity update for Cursor")
        }

        // 2. Codex hosted in Antigravity passes through immediately (.acknowledged) without blocking.
        let agCodexPermission = CodexHookPayload(
            cwd: "/tmp/worktree",
            hookEventName: .permissionRequest,
            model: "gpt-5",
            permissionMode: .default,
            sessionID: "codex-ag-1",
            terminalApp: "Antigravity",
            transcriptPath: nil,
            toolName: "shell"
        )
        let agResponse = try await sendOnGCD(.processCodexHook(agCodexPermission), socketURL: socketURL)
        #expect(agResponse == .acknowledged)

        // 3. Claude in Ghostty (not observe-only) still emits interactive permissionRequested.
        let ghosttyPermission = ClaudeHookPayload(
            cwd: "/tmp/worktree",
            hookEventName: .permissionRequest,
            sessionID: "claude-ghostty-1",
            toolName: "Bash",
            toolInput: .object(["command": .string("git status")]),
            terminalApp: "Ghostty"
        )
        async let blockingTask = sendOnGCD(.processClaudeHook(ghosttyPermission), socketURL: socketURL)

        let interactiveEvent = try await nextEvent(from: &iterator, maxEvents: 10) { event in
            if case let .permissionRequested(req) = event {
                return req.sessionID == "claude-ghostty-1"
            }
            return false
        }
        if case let .permissionRequested(req) = interactiveEvent {
            #expect(req.request.toolName == "Bash")
        } else {
            Issue.record("Expected interactive permissionRequested for Ghostty")
        }

        try await observer.send(.resolvePermission(sessionID: "claude-ghostty-1", resolution: .allowOnce()))
        let resolved = try await blockingTask
        guard case .some(.claudeHookDirective(.permissionRequest(.allow))) = resolved else {
            Issue.record("Expected allow directive for Ghostty permission")
            return
        }
    }
}

private enum MultiDirTestError: Error {
    case streamEnded
    case noMatchingEvent
}

private func nextEvent(
    from iterator: inout AsyncThrowingStream<AgentEvent, Error>.AsyncIterator,
    maxEvents: Int,
    predicate: (AgentEvent) -> Bool
) async throws -> AgentEvent {
    for _ in 0..<maxEvents {
        guard let event = try await iterator.next() else {
            throw MultiDirTestError.streamEnded
        }
        if predicate(event) {
            return event
        }
    }
    throw MultiDirTestError.noMatchingEvent
}

private func sendOnGCD(
    _ command: BridgeCommand,
    socketURL: URL
) async throws -> BridgeResponse? {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async {
            do {
                let response = try BridgeCommandClient(socketURL: socketURL).send(command)
                continuation.resume(returning: response)
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}

import Foundation
import Testing
@testable import OpenIslandApp
@testable import OpenIslandCore

@MainActor
struct HookWatcherTests {
    @Test
    func rateLimiterCapsRepeatedRepairsAndResetsCleanly() {
        var limiter = HookRepairRateLimiter(maxRepairsPerWindow: 3, windowDuration: 60)
        let start = Date(timeIntervalSince1970: 1_000)

        #expect(limiter.recordRepairAttempt(for: .codex, now: start) == .allow)
        #expect(limiter.recordRepairAttempt(for: .codex, now: start.addingTimeInterval(10)) == .allow)
        #expect(limiter.recordRepairAttempt(for: .codex, now: start.addingTimeInterval(20)) == .allow)
        #expect(limiter.recordRepairAttempt(for: .codex, now: start.addingTimeInterval(25)) == .rateLimited)
        #expect(limiter.rateLimitedAgents.contains(.codex))

        // Unrelated agent remains unaffected
        #expect(limiter.recordRepairAttempt(for: .claudeCode, now: start.addingTimeInterval(26)) == .allow)

        limiter.reset(for: .codex)
        #expect(!limiter.rateLimitedAgents.contains(.codex))
        #expect(limiter.recordRepairAttempt(for: .codex, now: start.addingTimeInterval(27)) == .allow)
    }

    @Test
    func watcherRestoresStrippedHooksWhenInstalledAndRespectsRateLimit() async throws {
        let suiteName = "HookWatcherTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-watcher-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let binary = root.appendingPathComponent("OpenIslandHooks")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: binary, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)

        let managedBinary = root.appendingPathComponent("ManagedHooks")
        let codexDir = root.appendingPathComponent(".codex", isDirectory: true)
        let codexManager = CodexHookInstallationManager(
            codexDirectory: codexDir,
            managedHooksBinaryURL: managedBinary
        )
        _ = try codexManager.install(hooksBinaryURL: binary)

        let intentStore = AgentIntentStore(defaults: defaults)
        intentStore.setIntent(.installed, for: .codex)

        let coordinator = HookInstallationCoordinator(
            intentStore: intentStore,
            codexHookInstallationManager: codexManager,
            claudeDirectoryOverride: root.appendingPathComponent(".claude", isDirectory: true),
            homeDirectoryURL: root
        )
        coordinator.hooksBinaryURL = binary

        // Simulate external tool stripping ~/.codex/hooks.json
        let hooksURL = codexDir.appendingPathComponent("hooks.json")
        for attempt in 1...3 {
            try Data("{\"hooks\":{}}\n".utf8).write(to: hooksURL, options: .atomic)
            await coordinator.handleWatchedHookConfigChanges(for: [.codex])

            let restored = await waitUntil(timeout: .seconds(3)) {
                guard let data = try? Data(contentsOf: hooksURL) else { return false }
                return CodexHookInstaller.managedHooksPresent(in: data, managedCommand: nil)
            }
            #expect(restored, "Expected restore on attempt \(attempt)")
            #expect(coordinator.hookWatcherRestoredMessage == "Codex")
        }

        // 4th consecutive external overwrite within the window pauses auto-repair
        try Data("{\"hooks\":{}}\n".utf8).write(to: hooksURL, options: .atomic)
        await coordinator.handleWatchedHookConfigChanges(for: [.codex])
        #expect(coordinator.rateLimitedHookAgents.contains(.codex))
        let pausedData = try Data(contentsOf: hooksURL)
        #expect(!CodexHookInstaller.managedHooksPresent(in: pausedData, managedCommand: nil))

        // User-triggered uninstall clears intent and must NOT trigger auto-restore
        intentStore.setIntent(.uninstalled, for: .codex)
        try Data("{\"hooks\":{}}\n".utf8).write(to: hooksURL, options: .atomic)
        await coordinator.handleWatchedHookConfigChanges(for: [.codex])
        let afterUninstallData = try Data(contentsOf: hooksURL)
        #expect(!CodexHookInstaller.managedHooksPresent(in: afterUninstallData, managedCommand: nil))
    }

    private func waitUntil(
        timeout: Duration,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}

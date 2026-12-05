import Foundation
import Testing
@testable import OpenIslandCore

struct HookHealthCheckTests {
    @Test
    func checkAllCoversAllAgentsAndSkipsAbsentOptionalTools() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let binary = try makeExecutableBinary(in: root)
        let reports = HookHealthCheck.checkAll(
            claudeDirectory: root.appendingPathComponent(".claude", isDirectory: true),
            homeDirectory: root,
            hooksBinaryURL: binary,
            managedHooksBinaryURL: binary,
            installedIntents: []
        )

        #expect(reports.count == HookHealthReport.Agent.allCases.count)
        let optionalAgents = reports.filter {
            $0.agent != .claude && $0.agent != .codex && $0.agent != .openCode
        }
        #expect(optionalAgents.allSatisfy(\.issues.isEmpty))
    }

    @Test
    func checkCodexDetectsFeatureDisabledAndUntrustedHooks() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let binary = try makeExecutableBinary(in: root)
        let codexDir = root.appendingPathComponent(".codex", isDirectory: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)

        let manager = CodexHookInstallationManager(
            codexDirectory: codexDir,
            managedHooksBinaryURL: binary
        )
        _ = try manager.install(hooksBinaryURL: binary)

        let configURL = codexDir.appendingPathComponent("config.toml")
        let hooksURL = codexDir.appendingPathComponent("hooks.json")

        // Disable feature flag and add an existing [hooks.state] block for another entry only
        let toml = """
        [features]
        hooks = false

        [hooks.state."\(hooksURL.path):session_start:9:0"]
        trusted_hash = "sha256:other"
        """
        try Data(toml.utf8).write(to: configURL, options: .atomic)

        let report = HookHealthCheck.checkCodex(
            codexDirectory: codexDir,
            hooksBinaryURL: binary,
            managedHooksBinaryURL: binary,
            expectInstalled: true
        )

        #expect(report.issues.contains(.codexHooksFeatureDisabled(configPath: configURL.path)))
        #expect(report.issues.contains { issue in
            if case let .codexHooksUntrusted(events, path) = issue {
                return path == configURL.path
                    && events.contains("SessionStart")
                    && events.contains("PermissionRequest")
            }
            return false
        })

        // Trust every Open Island hook index and re-enable hooks = true
        let trustedToml = """
        [features]
        hooks = true

        [hooks.state."\(hooksURL.path):session_start:0:0"]
        trusted_hash = "sha256:1"

        [hooks.state."\(hooksURL.path):user_prompt_submit:0:0"]
        trusted_hash = "sha256:2"

        [hooks.state."\(hooksURL.path):permission_request:0:0"]
        trusted_hash = "sha256:3"

        [hooks.state."\(hooksURL.path):stop:0:0"]
        trusted_hash = "sha256:4"
        """
        try Data(trustedToml.utf8).write(to: configURL, options: .atomic)

        let cleanReport = HookHealthCheck.checkCodex(
            codexDirectory: codexDir,
            hooksBinaryURL: binary,
            managedHooksBinaryURL: binary,
            expectInstalled: true
        )

        #expect(cleanReport.errors.isEmpty)
        #expect(!cleanReport.issues.contains {
            if case .codexHooksUntrusted = $0 { return true }
            return false
        })
    }

    @Test
    func checkCursorAndAntigravityDetectRemovedAndStaleHooks() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let binary = try makeExecutableBinary(in: root)
        let cursorDir = root.appendingPathComponent(".cursor", isDirectory: true)
        let agDir = root.appendingPathComponent(".gemini/config", isDirectory: true)
        try FileManager.default.createDirectory(at: cursorDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: agDir, withIntermediateDirectories: true)

        // Write a stale Open Island hook path into Cursor hooks.json
        let staleCursorHooks = """
        {
          "hooks": {
            "beforeShellExecution": [
              { "command": "'/nonexistent/OpenIslandHooks' --source cursor" }
            ]
          }
        }
        """
        let cursorHooksURL = cursorDir.appendingPathComponent("hooks.json")
        try Data(staleCursorHooks.utf8).write(to: cursorHooksURL, options: .atomic)

        let cursorReport = HookHealthCheck.checkCursor(
            cursorDirectory: cursorDir,
            hooksBinaryURL: binary,
            managedHooksBinaryURL: binary,
            expectInstalled: true
        )
        #expect(cursorReport.issues.contains(.staleCommandPath(recorded: "/nonexistent/OpenIslandHooks", configPath: cursorHooksURL.path)))
        #expect(cursorReport.issues.contains(.manifestMissing(expectedPath: cursorDir.appendingPathComponent(CursorHookInstallerManifest.fileName).path)))

        // Empty Antigravity config despite expected install reports managedHooksRemoved
        let agHooksURL = agDir.appendingPathComponent("hooks.json")
        try Data("{}".utf8).write(to: agHooksURL, options: .atomic)
        let agReport = HookHealthCheck.checkAntigravity(
            configDirectory: agDir,
            hooksBinaryURL: binary,
            managedHooksBinaryURL: binary,
            expectInstalled: true
        )
        #expect(agReport.issues.contains(.managedHooksRemoved(configPath: agHooksURL.path)))
    }

    @Test
    func checkKimiHermesZCodeGrokAndPiCoverNonClaudeLayouts() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let binary = try makeExecutableBinary(in: root)

        let kimiDir = root.appendingPathComponent(".kimi", isDirectory: true)
        let hermesDir = root.appendingPathComponent(".hermes", isDirectory: true)
        let zcodeDir = root.appendingPathComponent(".zcode/cli", isDirectory: true)
        let grokDir = root.appendingPathComponent(".grok", isDirectory: true)
        let piDir = root.appendingPathComponent(".pi/agent", isDirectory: true)

        try FileManager.default.createDirectory(at: kimiDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: hermesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: zcodeDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: grokDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: piDir, withIntermediateDirectories: true)

        _ = try KimiHookInstallationManager(kimiDirectory: kimiDir, managedHooksBinaryURL: binary)
            .install(hooksBinaryURL: binary)
        _ = try HermesHookInstallationManager(hermesDirectory: hermesDir, managedHooksBinaryURL: binary)
            .install(hooksBinaryURL: binary)
        _ = try ZCodeHookInstallationManager(zcodeDirectory: zcodeDir, managedHooksBinaryURL: binary)
            .install(hooksBinaryURL: binary)
        _ = try GrokHookInstallationManager(grokDirectory: grokDir, managedHooksBinaryURL: binary)
            .install(hooksBinaryURL: binary)

        let reports = HookHealthCheck.checkAll(
            claudeDirectory: root.appendingPathComponent(".claude", isDirectory: true),
            homeDirectory: root,
            hooksBinaryURL: binary,
            managedHooksBinaryURL: binary,
            installedIntents: [.kimi, .hermes, .zcode, .grok, .pi]
        )

        #expect(reports.first(where: { $0.agent == .kimi })?.isHealthy == true)
        #expect(reports.first(where: { $0.agent == .hermes })?.isHealthy == true)
        #expect(reports.first(where: { $0.agent == .zcode })?.isHealthy == true)
        #expect(reports.first(where: { $0.agent == .grok })?.isHealthy == true)

        let piReport = reports.first(where: { $0.agent == .pi })
        #expect(piReport?.issues.contains(.pluginMissing(expectedPath: piDir.appendingPathComponent("extensions/open-island.ts").path)) == true)
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-health-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeExecutableBinary(in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent("OpenIslandHooks")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }
}

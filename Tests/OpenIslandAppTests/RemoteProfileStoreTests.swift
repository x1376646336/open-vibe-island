import Foundation
import Testing
@testable import OpenIslandApp
import OpenIslandCore

@MainActor
private final class NoopRemoteHotKeyRegistrar: GlobalHotKeyRegistrar {
    func register(
        binding: GlobalShortcutBinding,
        handler: @escaping @MainActor @Sendable () -> Void
    ) -> Bool {
        true
    }

    func unregister() {}
}

@MainActor
@Suite(.serialized)
struct RemoteProfileStoreTests {
    private static let keys = [
        "remote.ssh.hostProfiles",
        "remote.ssh.selectedProfileID",
    ]

    init() {
        Self.keys.forEach(UserDefaults.standard.removeObject(forKey:))
    }

    @Test
    func appModelImportsSSHConfigAndPersistsHostProfiles() throws {
        defer { Self.keys.forEach(UserDefaults.standard.removeObject(forKey:)) }

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-sshcfg-\(UUID().uuidString)")
        let config = """
        Host devbox
            HostName 10.0.0.5
            User dev
            Port 2222
        """
        try config.write(to: tempFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let model = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false },
            notificationSoundPlayer: { _, _ in },
            bridgeCommandSender: { _ in },
            globalHotKeyRegistrar: NoopRemoteHotKeyRegistrar()
        )
        let importedFirst = model.importRemoteHostsFromSSHConfig(configURL: tempFile)
        let importedSecond = model.importRemoteHostsFromSSHConfig(configURL: tempFile)
        #expect(importedFirst == 1)
        #expect(importedSecond == 0)
        #expect(model.selectedRemoteHostProfile?.alias == "devbox")

        let custom = RemoteHostProfile(alias: "custom", user: "root", host: "9.9.9.9", agentScope: .codex)
        model.upsertRemoteHostProfile(custom)
        #expect(model.remoteHostProfiles.count == 2)
        #expect(model.selectedRemoteHostProfileID == custom.id)

        let reloaded = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false },
            notificationSoundPlayer: { _, _ in },
            bridgeCommandSender: { _ in },
            globalHotKeyRegistrar: NoopRemoteHotKeyRegistrar()
        )
        #expect(reloaded.remoteHostProfiles.count == 2)
        #expect(reloaded.selectedRemoteHostProfile?.alias == "custom")

        reloaded.deleteRemoteHostProfile(id: custom.id)
        #expect(reloaded.remoteHostProfiles.count == 1)
        #expect(reloaded.selectedRemoteHostProfile?.alias == "devbox")
    }
}

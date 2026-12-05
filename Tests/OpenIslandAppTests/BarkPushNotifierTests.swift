import CryptoKit
import Foundation
import Testing
@testable import OpenIslandApp
import OpenIslandCore

private final class BarkTransportProbe: BarkHTTPTransport, @unchecked Sendable {
    struct RequestRecord: Sendable {
        let url: URL
        let body: Data
    }

    private let lock = NSLock()
    private var records: [RequestRecord] = []
    var statusCodeToReturn: Int = 200

    func post(url: URL, jsonBody: Data) async throws -> Int {
        lock.withLock {
            records.append(RequestRecord(url: url, body: jsonBody))
        }
        return statusCodeToReturn
    }

    func snapshot() -> [RequestRecord] {
        lock.withLock { records }
    }

    func waitUntilCount(_ expected: Int) async {
        for _ in 0..<50 {
            if lock.withLock({ records.count >= expected }) { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

private final class LockedBool: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Bool

    init(_ initial: Bool) {
        self.storage = initial
    }

    var value: Bool {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}

private final class LockedIdleSeconds: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: TimeInterval

    init(_ initial: TimeInterval) {
        self.storage = initial
    }

    var value: TimeInterval {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}

@MainActor
@Suite(.serialized)
struct BarkPushNotifierTests {
    init() {
        UserDefaults.standard.removeObject(forKey: "mobile.bark.configuration")
        UserDefaults.standard.removeObject(forKey: "labs.notifyOnSubagentCompletion")
        UserDefaults.standard.removeObject(forKey: "app.suppressFrontmostNotifications")
    }

    @Test
    func endpointURLValidationAllowsHTTPSAndLoopbackHTTPOnly() {
        #expect(BarkPayloadBuilder.normalizedEndpointURL(from: "https://api.day.app/myKey123")?.absoluteString == "https://api.day.app/myKey123")
        #expect(BarkPayloadBuilder.normalizedEndpointURL(from: "http://127.0.0.1:8080/key")?.host == "127.0.0.1")
        #expect(BarkPayloadBuilder.normalizedEndpointURL(from: "http://localhost:8080/key")?.host == "localhost")

        // Reject missing path/key, remote plaintext http, and blank strings.
        #expect(BarkPayloadBuilder.normalizedEndpointURL(from: "") == nil)
        #expect(BarkPayloadBuilder.normalizedEndpointURL(from: "https://api.day.app/") == nil)
        #expect(BarkPayloadBuilder.normalizedEndpointURL(from: "http://bark.example.com/key") == nil)
    }

    @Test
    func aes256GCMEncryptedPayloadDecryptsBackToExactPlaintextJSON() throws {
        let key = "0123456789abcdef0123456789abcdef" // 32 ASCII bytes (AES-256)
        let iv = "nonce1234567"                      // 12 ASCII bytes

        let bodyData = try BarkPayloadBuilder.buildRequestBody(
            title: "Claude · auth",
            body: "Allow Bash: swift test",
            group: "Open Island",
            sound: "minuet",
            level: "timeSensitive",
            encryptionKey: key,
            ivGenerator: { iv }
        )

        let envelope = try JSONSerialization.jsonObject(with: bodyData) as? [String: String]
        #expect(envelope?["iv"] == iv)
        let ciphertextB64 = try #require(envelope?["ciphertext"])
        let combined = try #require(Data(base64Encoded: ciphertextB64))
        #expect(combined.count > 16)

        let splitIndex = combined.count - 16
        let sealedBox = try AES.GCM.SealedBox(
            nonce: AES.GCM.Nonce(data: Data(iv.utf8)),
            ciphertext: combined.prefix(splitIndex),
            tag: combined.suffix(16)
        )
        let decryptedData = try AES.GCM.open(
            sealedBox,
            using: SymmetricKey(data: Data(key.utf8))
        )
        let decrypted = try JSONSerialization.jsonObject(with: decryptedData) as? [String: Any]

        #expect(decrypted?["title"] as? String == "Claude · auth")
        #expect(decrypted?["body"] as? String == "Allow Bash: swift test")
        #expect(decrypted?["group"] as? String == "Open Island")
        #expect(decrypted?["sound"] as? String == "minuet")
        #expect(decrypted?["level"] as? String == "timeSensitive")
        #expect(decrypted?["isArchive"] as? Int == 1)

        #expect(throws: BarkPushError.invalidEncryptionKeyLength(5)) {
            _ = try BarkPayloadBuilder.buildRequestBody(
                title: "Bad Key",
                body: "Body",
                group: "Group",
                encryptionKey: "short"
            )
        }
    }

    @Test
    func awayFromMacGateRespectsLockSleepAndIdleThreshold() async throws {
        let transport = BarkTransportProbe()
        let locked = LockedBool(false)
        let idleSeconds = LockedIdleSeconds(15)

        let notifier = BarkPushNotifier(
            transport: transport,
            isScreenLockedOrAsleepProvider: { locked.value },
            secondsSinceLastInputProvider: { idleSeconds.value }
        )

        var config = BarkConfiguration(
            isEnabled: true,
            endpointURL: "https://api.day.app/testKey",
            onlyWhenAwayFromMac: true,
            awayIdleMinutes: 2
        )

        var session = AgentSession(
            id: "s-away",
            title: "Codex · test",
            tool: .codex,
            origin: .live,
            attachmentState: .attached,
            phase: .waitingForApproval,
            summary: "Approval",
            updatedAt: .now
        )
        session.isProcessAlive = true

        let approval1 = AgentEvent.permissionRequested(
            PermissionRequested(
                sessionID: "s-away",
                request: PermissionRequest(title: "Approve shell", summary: "Run ls", affectedPath: "/tmp"),
                timestamp: .now
            )
        )

        // User active at Mac (unlocked + 15s < 120s): skip push.
        notifier.notifyIfNeeded(for: approval1, session: session, configuration: config, notifySubagentCompletion: false)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(transport.snapshot().isEmpty)

        // Idle threshold reached (>= 120s): push succeeds.
        idleSeconds.value = 125
        notifier.notifyIfNeeded(for: approval1, session: session, configuration: config, notifySubagentCompletion: false)
        await transport.waitUntilCount(1)
        #expect(transport.snapshot().count == 1)

        // Back to active (idle 10s), but screen locked: push succeeds.
        idleSeconds.value = 10
        locked.value = true
        let approval2 = AgentEvent.permissionRequested(
            PermissionRequested(
                sessionID: "s-away",
                request: PermissionRequest(title: "Approve git", summary: "Run status", affectedPath: "/tmp"),
                timestamp: .now.addingTimeInterval(1)
            )
        )
        notifier.notifyIfNeeded(for: approval2, session: session, configuration: config, notifySubagentCompletion: false)
        await transport.waitUntilCount(2)
        #expect(transport.snapshot().count == 2)

        // Disabling `onlyWhenAwayFromMac` sends even while unlocked & active.
        locked.value = false
        config.onlyWhenAwayFromMac = false
        let approval3 = AgentEvent.permissionRequested(
            PermissionRequested(
                sessionID: "s-away",
                request: PermissionRequest(title: "Approve rm", summary: "Clean tmp", affectedPath: "/tmp"),
                timestamp: .now.addingTimeInterval(2)
            )
        )
        notifier.notifyIfNeeded(for: approval3, session: session, configuration: config, notifySubagentCompletion: false)
        await transport.waitUntilCount(3)
        #expect(transport.snapshot().count == 3)
    }

    @Test
    func appModelRoutesEventsToBarkRespectingFiltersAndStaleCompletionSuppression() async throws {
        let transport = BarkTransportProbe()
        let notifier = BarkPushNotifier(
            transport: transport,
            isScreenLockedOrAsleepProvider: { true },
            secondsSinceLastInputProvider: { 300 }
        )
        let model = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false },
            notificationSoundPlayer: { _, _ in },
            barkNotifier: notifier
        )

        model.barkConfiguration = BarkConfiguration(
            isEnabled: true,
            endpointURL: "https://api.day.app/demoKey",
            onlyWhenAwayFromMac: true,
            events: BarkEventPreferences(
                approvals: true,
                questions: true,
                completions: true,
                interruptions: true
            )
        )

        let t0 = Date(timeIntervalSince1970: 3_000)
        var alreadyDone = AgentSession(
            id: "done-stale",
            title: "Claude · old",
            tool: .claudeCode,
            origin: .live,
            attachmentState: .attached,
            phase: .completed,
            summary: "Done earlier",
            updatedAt: t0
        )
        alreadyDone.isProcessAlive = true

        var active = AgentSession(
            id: "live-1",
            title: "Claude · api",
            tool: .claudeCode,
            origin: .live,
            attachmentState: .attached,
            phase: .running,
            summary: "Running",
            updatedAt: t0
        )
        active.isProcessAlive = true

        model.state = SessionState(sessions: [alreadyDone, active])

        // 1. Stale/rediscovered completion must NOT trigger Bark.
        model.applyTrackedEvent(
            .sessionCompleted(SessionCompleted(sessionID: "done-stale", summary: "Done earlier", timestamp: t0))
        )
        try? await Task.sleep(for: .milliseconds(30))
        #expect(transport.snapshot().isEmpty)

        // 2. Fresh completion triggers Bark.
        model.applyTrackedEvent(
            .sessionCompleted(SessionCompleted(sessionID: "live-1", summary: "Tests passed", timestamp: t0.addingTimeInterval(10)))
        )
        await transport.waitUntilCount(1)
        #expect(transport.snapshot().count == 1)

        // 3. Interrupted approval triggers Bark when interruptions = true.
        model.applyTrackedEvent(
            .permissionRequested(
                PermissionRequested(
                    sessionID: "live-1",
                    request: PermissionRequest(title: "Allow Bash", summary: "Run migrate", affectedPath: "/tmp"),
                    timestamp: t0.addingTimeInterval(20)
                )
            )
        )
        await transport.waitUntilCount(2)

        model.applyTrackedEvent(
            .actionableStateResolved(
                ActionableStateResolved(
                    sessionID: "live-1",
                    summary: "Disconnected in terminal",
                    timestamp: t0.addingTimeInterval(25),
                    wasInterrupted: true
                )
            )
        )
        await transport.waitUntilCount(3)
        #expect(transport.snapshot().count == 3)

        // 4. Turning off completion filter stops completion push.
        model.barkConfiguration.events.completions = false
        model.applyTrackedEvent(
            .sessionCompleted(SessionCompleted(sessionID: "live-1", summary: "Second run", timestamp: t0.addingTimeInterval(40)))
        )
        try? await Task.sleep(for: .milliseconds(30))
        #expect(transport.snapshot().count == 3)
    }
}

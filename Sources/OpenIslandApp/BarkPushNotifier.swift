import CoreGraphics
import CryptoKit
import Foundation
import OpenIslandCore

// MARK: - Configuration models

struct BarkEventPreferences: Equatable, Codable, Sendable {
    var approvals: Bool = true
    var questions: Bool = true
    var completions: Bool = true
    var interruptions: Bool = true
}

struct BarkConfiguration: Equatable, Codable, Sendable {
    var isEnabled: Bool = false
    var endpointURL: String = ""
    var groupName: String = "Open Island"
    var soundName: String = ""
    var encryptionEnabled: Bool = false
    var encryptionKey: String = ""
    var onlyWhenAwayFromMac: Bool = true
    var awayIdleMinutes: Int = 2
    var events: BarkEventPreferences = BarkEventPreferences()

    static let allowedIdleMinutes: [Int] = [1, 2, 5, 10]
}

enum BarkPushError: Error, LocalizedError, Equatable, Sendable {
    case invalidEndpointURL
    case invalidEncryptionKeyLength(Int)
    case encodingFailed
    case serverError(Int)

    var errorDescription: String? {
        switch self {
        case .invalidEndpointURL:
            "Enter a valid Bark push URL (for example https://api.day.app/<your-key>)."
        case let .invalidEncryptionKeyLength(count):
            "AES-GCM encryption key must be 16, 24, or 32 UTF-8 bytes (currently \(count))."
        case .encodingFailed:
            "Failed to encode Bark notification payload."
        case let .serverError(statusCode):
            "Bark server returned HTTP \(statusCode)."
        }
    }
}

enum BarkDeliveryStatus: Equatable, Sendable {
    case idle
    case sending
    case succeeded(Date)
    case failed(String)
}

// MARK: - Payload builder & crypto

enum BarkPayloadBuilder {
    static func normalizedEndpointURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() else {
            return nil
        }
        guard scheme == "https" || (scheme == "http" && isLoopbackHost(url.host)) else {
            return nil
        }
        guard let host = url.host, !host.isEmpty else {
            return nil
        }
        // Require a device key path segment unless explicitly posting to a custom /push endpoint.
        let pathComponents = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard !pathComponents.isEmpty else {
            return nil
        }
        return url
    }

    private static func isLoopbackHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    static func generateAES256Key() -> String {
        randomASCII(length: 32)
    }

    static func generateGCMIV() -> String {
        randomASCII(length: 12)
    }

    private static func randomASCII(length: Int) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in alphabet.randomElement(using: &generator)! })
    }

    static func isValidEncryptionKey(_ key: String) -> Bool {
        let count = Data(key.utf8).count
        return count == 16 || count == 24 || count == 32
    }

    static func buildRequestBody(
        title: String,
        body: String,
        group: String,
        sound: String? = nil,
        level: String? = nil,
        encryptionKey: String? = nil,
        ivGenerator: () -> String = { generateGCMIV() }
    ) throws -> Data {
        var payload: [String: Any] = [
            "title": title,
            "body": body,
            "isArchive": 1,
        ]
        let trimmedGroup = group.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedGroup.isEmpty {
            payload["group"] = trimmedGroup
        }
        if let trimmedSound = sound?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmedSound.isEmpty {
            payload["sound"] = trimmedSound
        }
        if let level, !level.isEmpty {
            payload["level"] = level
        }

        let plaintextData: Data
        do {
            plaintextData = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        } catch {
            throw BarkPushError.encodingFailed
        }

        guard let encryptionKey, !encryptionKey.isEmpty else {
            return plaintextData
        }

        let keyData = Data(encryptionKey.utf8)
        guard keyData.count == 16 || keyData.count == 24 || keyData.count == 32 else {
            throw BarkPushError.invalidEncryptionKeyLength(keyData.count)
        }

        let ivString = ivGenerator()
        let ivData = Data(ivString.utf8)
        let symmetricKey = SymmetricKey(data: keyData)
        let nonce = try AES.GCM.Nonce(data: ivData)
        let sealed = try AES.GCM.seal(plaintextData, using: symmetricKey, nonce: nonce)

        var combinedCiphertext = Data(sealed.ciphertext)
        combinedCiphertext.append(sealed.tag)

        let encryptedEnvelope: [String: String] = [
            "ciphertext": combinedCiphertext.base64EncodedString(),
            "iv": ivString,
        ]
        return try JSONSerialization.data(withJSONObject: encryptedEnvelope, options: [.sortedKeys])
    }
}

// MARK: - Away-from-Mac evaluator

enum AwayFromMacEvaluator {
    static func isAway(
        isScreenLockedOrAsleep: Bool,
        secondsSinceLastInput: TimeInterval,
        idleThresholdSeconds: TimeInterval
    ) -> Bool {
        if isScreenLockedOrAsleep {
            return true
        }
        return secondsSinceLastInput >= max(1, idleThresholdSeconds)
    }

    static func systemSecondsSinceLastInput() -> TimeInterval {
        let trackedTypes: [CGEventType] = [
            .mouseMoved,
            .leftMouseDown,
            .rightMouseDown,
            .keyDown,
            .scrollWheel,
            .flagsChanged,
        ]
        let elapsed = trackedTypes.map {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        }.min()
        return elapsed ?? 0
    }
}

// MARK: - HTTP transport

protocol BarkHTTPTransport: Sendable {
    func post(url: URL, jsonBody: Data) async throws -> Int
}

struct URLSessionBarkHTTPTransport: BarkHTTPTransport {
    func post(url: URL, jsonBody: Data) async throws -> Int {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = jsonBody

        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            return 200
        }
        return http.statusCode
    }
}

// MARK: - Notifier

@MainActor
@Observable
final class BarkPushNotifier {
    private static let dedupeWindow: TimeInterval = 20

    var deliveryStatus: BarkDeliveryStatus = .idle

    @ObservationIgnored private let transport: BarkHTTPTransport
    @ObservationIgnored private let isScreenLockedOrAsleepProvider: @MainActor @Sendable () -> Bool
    @ObservationIgnored private let secondsSinceLastInputProvider: @MainActor @Sendable () -> TimeInterval
    @ObservationIgnored private let nowProvider: @MainActor @Sendable () -> Date
    @ObservationIgnored private var recentIdentities: [String: Date] = [:]

    init(
        transport: BarkHTTPTransport = URLSessionBarkHTTPTransport(),
        isScreenLockedOrAsleepProvider: @escaping @MainActor @Sendable () -> Bool = { false },
        secondsSinceLastInputProvider: @escaping @MainActor @Sendable () -> TimeInterval = {
            AwayFromMacEvaluator.systemSecondsSinceLastInput()
        },
        nowProvider: @escaping @MainActor @Sendable () -> Date = { Date.now }
    ) {
        self.transport = transport
        self.isScreenLockedOrAsleepProvider = isScreenLockedOrAsleepProvider
        self.secondsSinceLastInputProvider = secondsSinceLastInputProvider
        self.nowProvider = nowProvider
    }

    func notifyIfNeeded(
        for event: AgentEvent,
        session: AgentSession?,
        configuration: BarkConfiguration,
        notifySubagentCompletion: Bool
    ) {
        guard configuration.isEnabled else { return }

        guard let payload = pushContent(
            for: event,
            session: session,
            events: configuration.events,
            notifySubagentCompletion: notifySubagentCompletion
        ) else {
            return
        }

        if configuration.onlyWhenAwayFromMac {
            let away = AwayFromMacEvaluator.isAway(
                isScreenLockedOrAsleep: isScreenLockedOrAsleepProvider(),
                secondsSinceLastInput: secondsSinceLastInputProvider(),
                idleThresholdSeconds: TimeInterval(max(1, configuration.awayIdleMinutes) * 60)
            )
            guard away else { return }
        }

        let now = nowProvider()
        purgeExpiredDedupeEntries(before: now)
        if recentIdentities[payload.identity] != nil {
            return
        }
        recentIdentities[payload.identity] = now

        send(
            title: payload.title,
            body: payload.body,
            level: payload.level,
            configuration: configuration
        )
    }

    func sendTestPush(configuration: BarkConfiguration) {
        send(
            title: "Open Island",
            body: "Bark mobile push is connected and ready.",
            level: "active",
            configuration: configuration
        )
    }

    private func send(
        title: String,
        body: String,
        level: String?,
        configuration: BarkConfiguration
    ) {
        guard let url = BarkPayloadBuilder.normalizedEndpointURL(from: configuration.endpointURL) else {
            deliveryStatus = .failed(BarkPushError.invalidEndpointURL.localizedDescription)
            return
        }

        let key = configuration.encryptionEnabled ? configuration.encryptionKey : nil
        let bodyData: Data
        do {
            bodyData = try BarkPayloadBuilder.buildRequestBody(
                title: title,
                body: body,
                group: configuration.groupName,
                sound: configuration.soundName,
                level: level,
                encryptionKey: key
            )
        } catch {
            deliveryStatus = .failed(error.localizedDescription)
            return
        }

        deliveryStatus = .sending
        let transport = self.transport
        let nowProvider = self.nowProvider
        Task { [weak self] in
            do {
                let status = try await transport.post(url: url, jsonBody: bodyData)
                guard (200..<300).contains(status) else {
                    self?.deliveryStatus = .failed(BarkPushError.serverError(status).localizedDescription)
                    return
                }
                self?.deliveryStatus = .succeeded(nowProvider())
            } catch {
                self?.deliveryStatus = .failed(error.localizedDescription)
            }
        }
    }

    private func pushContent(
        for event: AgentEvent,
        session: AgentSession?,
        events: BarkEventPreferences,
        notifySubagentCompletion: Bool
    ) -> (identity: String, title: String, body: String, level: String?)? {
        let sessionLabel = session?.title ?? "Agent Session"

        switch event {
        case let .permissionRequested(req):
            guard events.approvals else { return nil }
            return (
                identity: "approval|\(req.sessionID)|\(req.request.id.uuidString)",
                title: "\(sessionLabel) · \(req.request.title)",
                body: req.request.summary,
                level: "timeSensitive"
            )

        case let .questionAsked(q):
            guard events.questions else { return nil }
            return (
                identity: "question|\(q.sessionID)|\(q.prompt.id.uuidString)",
                title: "\(sessionLabel) · Question",
                body: q.prompt.title,
                level: "timeSensitive"
            )

        case let .sessionCompleted(completed):
            guard events.completions else { return nil }
            if session?.isSubagentSession == true, !notifySubagentCompletion {
                return nil
            }
            return (
                identity: "completed|\(completed.sessionID)|\(Int(completed.timestamp.timeIntervalSince1970))|\(completed.summary.prefix(64))",
                title: "\(sessionLabel) · Done",
                body: completed.summary,
                level: "active"
            )

        case let .actionableStateResolved(resolved) where resolved.wasInterrupted:
            guard events.interruptions else { return nil }
            let trimmedSummary = resolved.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            return (
                identity: "interrupted|\(resolved.sessionID)|\(Int(resolved.timestamp.timeIntervalSince1970))",
                title: "\(sessionLabel) · Interrupted",
                body: trimmedSummary.isEmpty ? "Waiting for approval was interrupted." : trimmedSummary,
                level: "timeSensitive"
            )

        default:
            return nil
        }
    }

    private func purgeExpiredDedupeEntries(before now: Date) {
        recentIdentities = recentIdentities.filter {
            now.timeIntervalSince($0.value) < Self.dedupeWindow
        }
    }
}

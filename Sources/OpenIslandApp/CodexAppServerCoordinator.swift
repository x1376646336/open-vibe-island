import AppKit
import Foundation
import OpenIslandCore

/// Manages the lifecycle of the Codex app-server connection.
///
/// Automatically starts the app-server subprocess when Codex.app is
/// detected, and tears it down when the app quits.  Converts incoming
/// app-server notifications into `AgentEvent`s that flow through the
/// standard `SessionState` reducer.
@Observable
@MainActor
final class CodexAppServerCoordinator {
    @ObservationIgnored
    private var client: CodexAppServerClient?

    @ObservationIgnored
    private var connectTask: Task<Void, Never>?

    @ObservationIgnored
    private var lastConnectAttemptAt: Date = .distantPast

    private static let reconnectCooldown: TimeInterval = 3.0

    /// Callback to emit AgentEvents into AppModel.
    @ObservationIgnored
    var onEvent: ((AgentEvent) -> Void)?

    /// Callback to log status messages.
    @ObservationIgnored
    var onStatusMessage: ((String) -> Void)?

    /// Returns `true` if a session with the given id is already tracked.
    /// Used to avoid re-emitting `sessionStarted` (which rebuilds the
    /// session and wipes richer state from hooks/rediscovery).
    @ObservationIgnored
    var isSessionTracked: ((String) -> Bool)?

    /// Current island phase for a thread. Turn-end events must not emit
    /// another completion card when the thread is already settled.
    @ObservationIgnored
    var sessionPhase: ((String) -> SessionPhase?)?

    /// Returns `true` when an idle loaded thread should stay hidden due to idle cleanup.
    @ObservationIgnored
    var shouldSuppressIdleThread: ((_ threadID: String, _ updatedAt: Date) -> Bool)?

    private(set) var isConnected = false

    // MARK: - Public API

    /// Ensure a connection exists.  Called from the monitoring loop when
    /// Codex.app is detected as running.  Idempotent — does nothing if
    /// already connected or a connection attempt is in progress.
    func ensureConnected() {
        guard !isConnected, connectTask == nil else { return }
        let now = Date.now
        guard now.timeIntervalSince(lastConnectAttemptAt) >= Self.reconnectCooldown else {
            return
        }
        lastConnectAttemptAt = now

        // Resolve the Codex.app bundle location dynamically — users may
        // have installed Codex outside `/Applications` (e.g. ~/Applications).
        guard let bundleURL = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: "com.openai.codex"
        ) else {
            return
        }
        guard let executableURL = CodexAppServerClient.executableURL(in: bundleURL) else {
            return
        }
        let codexPath = executableURL.path

        connectTask = Task { [weak self] in
            guard let self else { return }
            do {
                let newClient = CodexAppServerClient(codexPath: codexPath)
                newClient.onNotification = { [weak self] notification in
                    Task { @MainActor [weak self] in
                        self?.handleNotification(notification)
                    }
                }
                newClient.onDisconnect = { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.handleClientDisconnected()
                    }
                }
                try await newClient.start()

                self.client = newClient
                self.isConnected = true
                self.connectTask = nil

                self.onStatusMessage?("Connected to Codex app-server.")

                // Fetch currently loaded threads and create sessions.
                await self.syncLoadedThreads()
            } catch {
                self.connectTask = nil
                self.onStatusMessage?("Failed to connect to Codex app-server: \(error.localizedDescription)")
            }
        }
    }

    /// Disconnect and clean up.  Called when Codex.app is no longer running.
    func disconnect() {
        connectTask?.cancel()
        connectTask = nil
        client?.stop()
        client = nil
        isConnected = false
        lastConnectAttemptAt = .distantPast
    }

    private func handleClientDisconnected() {
        guard client != nil || isConnected else { return }
        client?.stop()
        client = nil
        isConnected = false
        onStatusMessage?("Codex app-server disconnected; retrying automatically.")
    }

    // MARK: - Thread sync

    private func syncLoadedThreads() async {
        guard let client else { return }
        do {
            let threads = try await client.listLoadedThreads()
            var created = 0
            for thread in threads where !thread.ephemeral {
                // Skip threads already tracked — re-emitting sessionStarted
                // rebuilds the AgentSession and would wipe richer state
                // already accumulated from hooks or rediscovery.
                if isSessionTracked?(thread.id) == true { continue }
                let updatedAt = Self.resolvedTimestamp(for: thread)
                if thread.status.type != .active,
                   shouldSuppressIdleThread?(thread.id, updatedAt) == true {
                    continue
                }
                emitSessionStarted(from: thread)
                created += 1
            }
            if created > 0 {
                onStatusMessage?("Synced \(created) new Codex thread(s) from app-server.")
            }
        } catch {
            onStatusMessage?("Failed to list loaded Codex threads: \(error.localizedDescription)")
        }
    }

    // MARK: - Notification handling

    func handleNotification(_ notification: CodexAppServerNotification) {
        switch notification {
        case .threadStarted(let thread):
            guard !thread.ephemeral else { return }
            guard isSessionTracked?(thread.id) != true else { return }
            emitSessionStarted(from: thread)

        case .threadStatusChanged(let threadId, let status):
            switch status.type {
            case .active:
                if status.isWaitingOnApproval {
                    onEvent?(.permissionRequested(
                        PermissionRequested(
                            sessionID: threadId,
                            request: PermissionRequest(
                                title: "Approval Required",
                                summary: "Codex is waiting for approval.",
                                affectedPath: ""
                            ),
                            timestamp: .now
                        )
                    ))
                } else if status.isWaitingOnUserInput {
                    onEvent?(.questionAsked(
                        QuestionAsked(
                            sessionID: threadId,
                            prompt: QuestionPrompt(
                                title: "Codex is waiting for input.",
                                options: []
                            ),
                            timestamp: .now
                        )
                    ))
                } else {
                    onEvent?(.activityUpdated(
                        SessionActivityUpdated(
                            sessionID: threadId,
                            summary: "Codex is working…",
                            phase: .running,
                            timestamp: .now
                        )
                    ))
                }
            case .idle:
                // Idle means "between turns". Emit a turn completion card
                // without ending the thread. A plain activity update would
                // mark the row completed and then swallow the real banner.
                emitTurnCompletion(sessionID: threadId, summary: "Turn completed.")
            case .systemError:
                // Quota limits and other hard failures can leave the thread in
                // systemError without a turn/completed notification.
                emitTurnCompletion(sessionID: threadId, summary: "Turn failed.")
            case .notLoaded:
                break
            }

        case .threadClosed(let threadId):
            onEvent?(.sessionCompleted(
                SessionCompleted(
                    sessionID: threadId,
                    summary: "Codex thread closed.",
                    timestamp: .now,
                    isSessionEnd: true
                )
            ))

        case .threadNameUpdated:
            // Title updates don't have a dedicated AgentEvent and we can't
            // safely overwrite phase/summary here (would clobber running or
            // waiting-for-approval state).  Skip for now — the title is
            // populated at sessionStarted time which is usually enough.
            break

        case .turnStarted(let threadId, _):
            onEvent?(.activityUpdated(
                SessionActivityUpdated(
                    sessionID: threadId,
                    summary: "Codex is working…",
                    phase: .running,
                    timestamp: .now
                )
            ))

        case .turnCompleted(let threadId, let turn):
            // A turn completing doesn't end the thread. Emit sessionCompleted
            // without isSessionEnd so the row stays and the completion card
            // can open. thread/closed remains the session teardown.
            if turn.status == .inProgress {
                onEvent?(.activityUpdated(
                    SessionActivityUpdated(
                        sessionID: threadId,
                        summary: "Turn in progress.",
                        phase: .running,
                        timestamp: .now
                    )
                ))
                break
            }

            let summary: String
            switch turn.status {
            case .completed: summary = "Turn completed."
            case .interrupted: summary = "Turn interrupted."
            case .failed: summary = "Turn failed."
            case .inProgress: summary = "Turn in progress."
            }
            emitTurnCompletion(
                sessionID: threadId,
                summary: summary,
                isInterrupt: turn.status == .interrupted
            )

        case .unknown:
            break
        }
    }

    // MARK: - Helpers

    /// Turn-level completion. Skips a second card when the thread is already
    /// completed, and does not set `isSessionEnd`.
    private func emitTurnCompletion(sessionID: String, summary: String, isInterrupt: Bool = false) {
        guard sessionPhase?(sessionID) != .completed else { return }
        onEvent?(.sessionCompleted(
            SessionCompleted(
                sessionID: sessionID,
                summary: summary,
                timestamp: .now,
                isInterrupt: isInterrupt ? true : nil
            )
        ))
    }

    private static func resolvedTimestamp(for thread: CodexThread) -> Date {
        if thread.updatedAt > 1_000_000_000_000 {
            return Date(timeIntervalSince1970: TimeInterval(thread.updatedAt) / 1000.0)
        }
        if thread.updatedAt > 1_000_000_000 {
            return Date(timeIntervalSince1970: TimeInterval(thread.updatedAt))
        }
        return .now
    }

    private func emitSessionStarted(from thread: CodexThread) {
        let workspaceName = URL(fileURLWithPath: thread.cwd).lastPathComponent
        let title = thread.name ?? workspaceName
        let summary = thread.preview.isEmpty ? "Codex session." : String(thread.preview.prefix(120))

        let phase: SessionPhase
        switch thread.status.type {
        case .active: phase = .running
        case .idle: phase = .completed
        case .notLoaded, .systemError: phase = .completed
        }
        let timestamp = phase == .running ? Date.now : Self.resolvedTimestamp(for: thread)

        onEvent?(.sessionStarted(
            SessionStarted(
                sessionID: thread.id,
                title: title,
                tool: .codex,
                origin: .live,
                initialPhase: phase,
                summary: summary,
                timestamp: timestamp,
                jumpTarget: JumpTarget(
                    terminalApp: "Codex.app",
                    workspaceName: workspaceName,
                    paneTitle: title,
                    workingDirectory: thread.cwd,
                    codexThreadID: thread.id
                ),
                codexMetadata: CodexSessionMetadata(
                    transcriptPath: thread.path,
                    initialUserPrompt: thread.preview.isEmpty ? nil : thread.preview
                )
            )
        ))
    }
}

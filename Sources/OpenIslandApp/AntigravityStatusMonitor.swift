import Darwin
import Foundation
import OpenIslandCore

/// Polls Antigravity's conversation index without waiting for the process
/// monitor's `Task.sleep`. That sleep is coalesced while the closed island
/// ignores mouse events, so a cascade can already be running and the pill
/// stays idle until the pointer wakes the app.
final class AntigravityStatusMonitor: @unchecked Sendable {
    var onSessions: (@Sendable ([AgentSession]) -> Void)?

    private let discovery: AntigravityConversationDiscovery
    private let queue = DispatchQueue(label: "app.openisland.antigravity.status", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var watchers: [DispatchSourceFileSystemObject] = []
    private var transcriptWatchers: [String: DispatchSourceFileSystemObject] = [:]
    private var activity: NSObjectProtocol?
    private var isStarted = false
    private static let maxWatchedTranscripts = 6

    init(discovery: AntigravityConversationDiscovery) {
        self.discovery = discovery
    }

    deinit {
        // stop() already tears down on this queue. sync here only covers a
        // release that skipped stop(), and deinit is not invoked on `queue`.
        queue.sync {
            tearDown()
        }
    }

    func start() {
        queue.sync {
            guard !isStarted else { return }
            isStarted = true
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .latencyCritical],
                reason: "Watch Antigravity conversation status"
            )
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: 1.0, leeway: .milliseconds(80))
            timer.setEventHandler { [weak self] in
                self?.poll()
            }
            self.timer = timer
            timer.resume()
            installFileWatchers()
            poll()
        }
    }

    func stop() {
        queue.sync {
            tearDown()
        }
    }

    private func tearDown() {
        isStarted = false
        timer?.cancel()
        timer = nil
        for watcher in watchers {
            watcher.cancel()
        }
        watchers.removeAll()
        for watcher in transcriptWatchers.values {
            watcher.cancel()
        }
        transcriptWatchers.removeAll()
        if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    private func installFileWatchers() {
        let database = discovery.databaseURL
        watch(database)
        watch(URL(fileURLWithPath: database.path + "-wal"))
        watch(URL(fileURLWithPath: database.path + "-shm"))
        watch(discovery.conversationsDirectory)
    }

    private func watch(_ url: URL) {
        let fd = Darwin.open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .rename, .delete, .attrib],
            queue: queue
        )
        source.setEventHandler { [weak self] in
            self?.poll()
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        watchers.append(source)
    }

    private func syncTranscriptWatchers(for sessions: [AgentSession]) {
        // Prioritize running sessions, then the most recently updated sessions.
        let ordered = sessions.sorted { lhs, rhs in
            if (lhs.phase == .running) != (rhs.phase == .running) {
                return lhs.phase == .running
            }
            return lhs.updatedAt > rhs.updatedAt
        }
        let desiredPaths = Set(
            ordered
                .compactMap { $0.antigravityMetadata?.transcriptPath }
                .prefix(Self.maxWatchedTranscripts)
        )

        for path in Array(transcriptWatchers.keys) where !desiredPaths.contains(path) {
            transcriptWatchers.removeValue(forKey: path)?.cancel()
        }

        for path in desiredPaths where transcriptWatchers[path] == nil {
            let fd = Darwin.open(path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .extend, .rename, .delete],
                queue: queue
            )
            source.setEventHandler { [weak self, weak source] in
                guard let self else { return }
                let flags = source?.data ?? []
                if flags.contains(.delete) || flags.contains(.rename) {
                    self.transcriptWatchers.removeValue(forKey: path)?.cancel()
                }
                self.poll()
            }
            source.setCancelHandler {
                close(fd)
            }
            transcriptWatchers[path] = source
            source.resume()
        }
    }

    private func poll() {
        let sessions = discovery.discoverRecentSessions()
        syncTranscriptWatchers(for: sessions)
        onSessions?(sessions)
    }
}

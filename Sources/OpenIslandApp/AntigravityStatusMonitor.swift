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
    private var activity: NSObjectProtocol?
    private var isStarted = false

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

    private func poll() {
        let sessions = discovery.discoverRecentSessions()
        onSessions?(sessions)
    }
}

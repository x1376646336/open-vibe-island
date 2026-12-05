import Dispatch
import Foundation
import OpenIslandCore

/// Caps automatic hook repairs per agent inside a sliding time window so
/// Open Island never thrashes a config file against another active manager
/// (e.g. CC Switch or a dotfile sync daemon).
struct HookRepairRateLimiter: Equatable, Sendable {
    let maxRepairsPerWindow: Int
    let windowDuration: TimeInterval

    private var timestampsByAgent: [AgentIdentifier: [Date]] = [:]
    private(set) var rateLimitedAgents: Set<AgentIdentifier> = []

    init(maxRepairsPerWindow: Int = 3, windowDuration: TimeInterval = 60) {
        self.maxRepairsPerWindow = maxRepairsPerWindow
        self.windowDuration = windowDuration
    }

    enum Decision: Equatable, Sendable {
        case allow
        case rateLimited
    }

    mutating func recordRepairAttempt(for agent: AgentIdentifier, now: Date = .now) -> Decision {
        if rateLimitedAgents.contains(agent) {
            return .rateLimited
        }

        let cutoff = now.addingTimeInterval(-windowDuration)
        var history = (timestampsByAgent[agent] ?? []).filter { $0 > cutoff }

        guard history.count < maxRepairsPerWindow else {
            timestampsByAgent[agent] = history
            rateLimitedAgents.insert(agent)
            return .rateLimited
        }

        history.append(now)
        timestampsByAgent[agent] = history
        return .allow
    }

    mutating func reset(for agent: AgentIdentifier) {
        timestampsByAgent.removeValue(forKey: agent)
        rateLimitedAgents.remove(agent)
    }

    mutating func resetAll() {
        timestampsByAgent.removeAll()
        rateLimitedAgents.removeAll()
    }
}

/// Watches installed agent hook configuration files on disk and notifies the
/// coordinator when an external tool modifies or removes managed hooks.
final class HookConfigWatcher: @unchecked Sendable {
    struct Target: Equatable, Sendable {
        let agent: AgentIdentifier
        let urls: [URL]
    }

    private struct WatchEntry {
        let agent: AgentIdentifier
        let fileURL: URL
        var lastDataDigest: Int?
        var fileSource: DispatchSourceFileSystemObject?
    }

    private let queue = DispatchQueue(label: "com.openisland.hook-config-watcher", qos: .utility)
    private var entries: [URL: WatchEntry] = [:]
    private var directorySources: [URL: DispatchSourceFileSystemObject] = [:]
    private var suppressedUntilByAgent: [AgentIdentifier: Date] = [:]
    private var debounceWorkItem: DispatchWorkItem?
    private let debounceInterval: TimeInterval
    private let onAgentsChanged: @Sendable ([AgentIdentifier]) -> Void

    init(
        debounceInterval: TimeInterval = 0.30,
        onAgentsChanged: @escaping @Sendable ([AgentIdentifier]) -> Void
    ) {
        self.debounceInterval = debounceInterval
        self.onAgentsChanged = onAgentsChanged
    }

    deinit {
        debounceWorkItem?.cancel()
        for url in entries.keys {
            entries[url]?.fileSource?.cancel()
        }
        for (_, source) in directorySources {
            source.cancel()
        }
    }

    func updateTargets(_ targets: [Target]) {
        queue.async { [weak self] in
            self?.rebuildWatches(for: targets)
        }
    }

    /// Suppresses change events for `agent` briefly while Open Island itself
    /// writes to disk during an install, repair, or uninstall operation.
    func suppressEvents(for agent: AgentIdentifier, duration: TimeInterval = 1.5) {
        queue.async { [weak self] in
            self?.suppressedUntilByAgent[agent] = Date.now.addingTimeInterval(duration)
        }
    }

    /// Snapshots current file contents cleanly on the watcher queue after an
    /// intentional repair or install so it is not re-detected as an external change.
    func refreshBaselines() {
        queue.async { [weak self] in
            guard let self else { return }
            for url in self.entries.keys {
                self.entries[url]?.lastDataDigest = Self.fileDigest(at: url)
                self.rearmFileWatch(for: url)
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.teardownAll()
        }
    }

    // MARK: - Private (queue-isolated)

    private func teardownAll() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil

        for url in entries.keys {
            entries[url]?.fileSource?.cancel()
        }
        entries.removeAll()

        for (_, source) in directorySources {
            source.cancel()
        }
        directorySources.removeAll()
    }

    private func rebuildWatches(for targets: [Target]) {
        teardownAll()

        var watchedDirectories: Set<URL> = []
        for target in targets {
            for rawURL in target.urls {
                let url = rawURL.standardizedFileURL
                entries[url] = WatchEntry(
                    agent: target.agent,
                    fileURL: url,
                    lastDataDigest: Self.fileDigest(at: url),
                    fileSource: nil
                )
                rearmFileWatch(for: url)

                let dirURL = url.deletingLastPathComponent()
                if FileManager.default.fileExists(atPath: dirURL.path) {
                    watchedDirectories.insert(dirURL)
                }
            }
        }

        for dirURL in watchedDirectories {
            if let dirSource = makeDirectorySource(for: dirURL) {
                directorySources[dirURL] = dirSource
                dirSource.resume()
            }
        }
    }

    private func rearmFileWatch(for url: URL) {
        entries[url]?.fileSource?.cancel()
        entries[url]?.fileSource = nil

        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .attrib],
            queue: queue
        )
        source.setEventHandler { [weak self] in
            self?.scheduleEvaluation()
        }
        source.setCancelHandler {
            close(fd)
        }
        entries[url]?.fileSource = source
        source.resume()
    }

    private func makeDirectorySource(for dirURL: URL) -> DispatchSourceFileSystemObject? {
        let fd = open(dirURL.path, O_EVTONLY)
        guard fd >= 0 else { return nil }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete],
            queue: queue
        )
        source.setEventHandler { [weak self] in
            self?.scheduleEvaluation()
        }
        source.setCancelHandler {
            close(fd)
        }
        return source
    }

    private func scheduleEvaluation() {
        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.evaluateChangedTargets()
        }
        debounceWorkItem = work
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: work)
    }

    private func evaluateChangedTargets() {
        let now = Date.now
        var changedAgents: [AgentIdentifier] = []
        var seenAgents: Set<AgentIdentifier> = []

        for url in Array(entries.keys) {
            guard var entry = entries[url] else { continue }
            let currentDigest = Self.fileDigest(at: url)
            guard currentDigest != entry.lastDataDigest else { continue }

            entry.lastDataDigest = currentDigest
            entries[url] = entry
            rearmFileWatch(for: url)

            if let suppressedUntil = suppressedUntilByAgent[entry.agent], suppressedUntil > now {
                continue
            }

            if seenAgents.insert(entry.agent).inserted {
                changedAgents.append(entry.agent)
            }
        }

        if !changedAgents.isEmpty {
            onAgentsChanged(changedAgents)
        }
    }

    private static func fileDigest(at url: URL) -> Int? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber,
              size.int64Value <= 2 * 1024 * 1024,
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return data.hashValue
    }
}

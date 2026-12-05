import Foundation

// MARK: - Pricing & Cost Model

public struct ModelPricingRates: Equatable, Codable, Sendable {
    public var inputPerMillionUSD: Double
    public var cacheReadPerMillionUSD: Double
    public var cacheCreationPerMillionUSD: Double
    public var outputPerMillionUSD: Double

    public init(
        inputPerMillionUSD: Double,
        cacheReadPerMillionUSD: Double,
        cacheCreationPerMillionUSD: Double,
        outputPerMillionUSD: Double
    ) {
        self.inputPerMillionUSD = inputPerMillionUSD
        self.cacheReadPerMillionUSD = cacheReadPerMillionUSD
        self.cacheCreationPerMillionUSD = cacheCreationPerMillionUSD
        self.outputPerMillionUSD = outputPerMillionUSD
    }

    public func estimateCostUSD(
        inputTokens: Int,
        cacheReadTokens: Int,
        cacheCreationTokens: Int,
        outputTokens: Int
    ) -> Double {
        let million = 1_000_000.0
        return (Double(max(0, inputTokens)) * inputPerMillionUSD
            + Double(max(0, cacheReadTokens)) * cacheReadPerMillionUSD
            + Double(max(0, cacheCreationTokens)) * cacheCreationPerMillionUSD
            + Double(max(0, outputTokens)) * outputPerMillionUSD) / million
    }
}

public enum ModelPricingTable {
    public static let claudeOpus = ModelPricingRates(
        inputPerMillionUSD: 15.0,
        cacheReadPerMillionUSD: 1.50,
        cacheCreationPerMillionUSD: 18.75,
        outputPerMillionUSD: 75.0
    )

    public static let claudeSonnet = ModelPricingRates(
        inputPerMillionUSD: 3.0,
        cacheReadPerMillionUSD: 0.30,
        cacheCreationPerMillionUSD: 3.75,
        outputPerMillionUSD: 15.0
    )

    public static let claudeHaiku = ModelPricingRates(
        inputPerMillionUSD: 0.80,
        cacheReadPerMillionUSD: 0.08,
        cacheCreationPerMillionUSD: 1.0,
        outputPerMillionUSD: 4.0
    )

    public static let gpt5 = ModelPricingRates(
        inputPerMillionUSD: 1.25,
        cacheReadPerMillionUSD: 0.125,
        cacheCreationPerMillionUSD: 1.25,
        outputPerMillionUSD: 10.0
    )

    public static let gptMini = ModelPricingRates(
        inputPerMillionUSD: 0.25,
        cacheReadPerMillionUSD: 0.025,
        cacheCreationPerMillionUSD: 0.25,
        outputPerMillionUSD: 2.0
    )

    public static let oSeries = ModelPricingRates(
        inputPerMillionUSD: 2.0,
        cacheReadPerMillionUSD: 0.50,
        cacheCreationPerMillionUSD: 2.0,
        outputPerMillionUSD: 8.0
    )

    public static func rates(for modelName: String, providerHint: UsageSourceProvider? = nil) -> ModelPricingRates {
        let normalized = modelName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if normalized.contains("opus") {
            return claudeOpus
        }
        if normalized.contains("haiku") {
            return claudeHaiku
        }
        if normalized.contains("sonnet") || normalized.contains("claude") {
            return claudeSonnet
        }
        if normalized.contains("mini") && (normalized.contains("gpt") || normalized.hasPrefix("o")) {
            return gptMini
        }
        if normalized.hasPrefix("o3") || normalized.hasPrefix("o1") || normalized.hasPrefix("o4") || normalized.contains("gpt-4.1") {
            return oSeries
        }
        if normalized.contains("gpt-5") || normalized.contains("codex") || normalized.contains("gpt") {
            return gpt5
        }

        switch providerHint {
        case .claude: return claudeSonnet
        case .codex:  return gpt5
        case nil:     return claudeSonnet
        }
    }
}

public enum UsageSourceProvider: String, Codable, Sendable {
    case claude
    case codex
}

// MARK: - Analytics Snapshot

public struct TokenUsageTotals: Equatable, Codable, Sendable {
    public var inputTokens: Int
    public var cacheReadTokens: Int
    public var cacheCreationTokens: Int
    public var outputTokens: Int
    public var estimatedCostUSD: Double

    public init(
        inputTokens: Int = 0,
        cacheReadTokens: Int = 0,
        cacheCreationTokens: Int = 0,
        outputTokens: Int = 0,
        estimatedCostUSD: Double = 0
    ) {
        self.inputTokens = inputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheCreationTokens = cacheCreationTokens
        self.outputTokens = outputTokens
        self.estimatedCostUSD = estimatedCostUSD
    }

    public var totalTokens: Int {
        inputTokens + cacheReadTokens + cacheCreationTokens + outputTokens
    }

    public mutating func add(_ other: TokenUsageTotals) {
        inputTokens += other.inputTokens
        cacheReadTokens += other.cacheReadTokens
        cacheCreationTokens += other.cacheCreationTokens
        outputTokens += other.outputTokens
        estimatedCostUSD += other.estimatedCostUSD
    }
}

public struct ModelUsageSummary: Equatable, Identifiable, Codable, Sendable {
    public var model: String
    public var provider: UsageSourceProvider
    public var totals: TokenUsageTotals

    public var id: String { "\(provider.rawValue):\(model)" }

    public init(model: String, provider: UsageSourceProvider, totals: TokenUsageTotals) {
        self.model = model
        self.provider = provider
        self.totals = totals
    }
}

public struct DailyTokenActivity: Equatable, Identifiable, Codable, Sendable {
    public var dayKey: String
    public var date: Date
    public var claudeTokens: Int
    public var codexTokens: Int
    public var claudeCostUSD: Double
    public var codexCostUSD: Double

    public var id: String { dayKey }

    public init(
        dayKey: String,
        date: Date,
        claudeTokens: Int = 0,
        codexTokens: Int = 0,
        claudeCostUSD: Double = 0,
        codexCostUSD: Double = 0
    ) {
        self.dayKey = dayKey
        self.date = date
        self.claudeTokens = claudeTokens
        self.codexTokens = codexTokens
        self.claudeCostUSD = claudeCostUSD
        self.codexCostUSD = codexCostUSD
    }

    public var totalTokens: Int {
        claudeTokens + codexTokens
    }

    public var totalCostUSD: Double {
        claudeCostUSD + codexCostUSD
    }
}

public struct UsageAnalyticsSnapshot: Equatable, Codable, Sendable {
    public var generatedAt: Date
    public var windowDays: Int
    public var claude: TokenUsageTotals
    public var codex: TokenUsageTotals
    public var total: TokenUsageTotals
    public var modelBreakdown: [ModelUsageSummary]
    public var dailyActivity: [DailyTokenActivity]
    public var scannedFileCount: Int

    public init(
        generatedAt: Date = .now,
        windowDays: Int = 14,
        claude: TokenUsageTotals = TokenUsageTotals(),
        codex: TokenUsageTotals = TokenUsageTotals(),
        total: TokenUsageTotals = TokenUsageTotals(),
        modelBreakdown: [ModelUsageSummary] = [],
        dailyActivity: [DailyTokenActivity] = [],
        scannedFileCount: Int = 0
    ) {
        self.generatedAt = generatedAt
        self.windowDays = windowDays
        self.claude = claude
        self.codex = codex
        self.total = total
        self.modelBreakdown = modelBreakdown
        self.dailyActivity = dailyActivity
        self.scannedFileCount = scannedFileCount
    }

    public var peakDailyTokens: Int {
        dailyActivity.map(\.totalTokens).max() ?? 0
    }
}

// MARK: - Quota warning helper

public enum UsageQuotaWarningEvaluator {
    public static func highestPercentage(
        claude: ClaudeUsageSnapshot?,
        codex: CodexUsageSnapshot?,
        includeCodex: Bool
    ) -> Double? {
        var percentages: [Double] = []
        if let claude {
            if let five = claude.fiveHour { percentages.append(five.usedPercentage) }
            if let seven = claude.sevenDay { percentages.append(seven.usedPercentage) }
        }
        if includeCodex, let codex {
            percentages.append(contentsOf: codex.windows.map(\.usedPercentage))
        }
        return percentages.max()
    }

    public static func isWarningTriggered(
        highestPercentage: Double?,
        thresholdPercent: Int
    ) -> Bool {
        guard thresholdPercent > 0, let highestPercentage else {
            return false
        }
        return highestPercentage >= Double(thresholdPercent)
    }
}

// MARK: - Streamed Local JSONL Scanner

public enum LocalUsageAnalyticsScanner {
    private struct TokenEventRecord {
        let provider: UsageSourceProvider
        let model: String
        let timestamp: Date
        let inputTokens: Int
        let cacheReadTokens: Int
        let cacheCreationTokens: Int
        let outputTokens: Int
    }

    public static func scan(
        claudeProjectsRoots: [URL] = AgentConfigDirectories.allDirectories(for: .claude)
            .map { $0.appendingPathComponent("projects", isDirectory: true) },
        codexSessionsRoots: [URL] = AgentConfigDirectories.allDirectories(for: .codex)
            .map { $0.appendingPathComponent("sessions", isDirectory: true) },
        windowDays: Int = 14,
        now: Date = .now,
        calendar: Calendar = .current,
        fileManager: FileManager = .default
    ) -> UsageAnalyticsSnapshot {
        let resolvedWindowDays = max(1, windowDays)
        let todayStart = calendar.startOfDay(for: now)
        guard let windowStart = calendar.date(byAdding: .day, value: -(resolvedWindowDays - 1), to: todayStart) else {
            return UsageAnalyticsSnapshot(generatedAt: now, windowDays: resolvedWindowDays)
        }

        var scannedFiles = 0
        var records: [TokenEventRecord] = []

        for root in deduplicatedExistingDirectories(claudeProjectsRoots, fileManager: fileManager) {
            let files = recentJSONLFiles(under: root, modifiedAfter: windowStart, fileManager: fileManager)
            for fileURL in files {
                scannedFiles += 1
                records.append(contentsOf: parseClaudeTranscript(fileURL: fileURL, windowStart: windowStart))
            }
        }

        for root in deduplicatedExistingDirectories(codexSessionsRoots, fileManager: fileManager) {
            let files = recentJSONLFiles(under: root, modifiedAfter: windowStart, fileManager: fileManager)
            for fileURL in files {
                scannedFiles += 1
                records.append(contentsOf: parseCodexRollout(fileURL: fileURL, windowStart: windowStart))
            }
        }

        return aggregate(
            records: records,
            windowStart: windowStart,
            windowDays: resolvedWindowDays,
            scannedFiles: scannedFiles,
            now: now,
            calendar: calendar
        )
    }

    // MARK: - Per-format parsers

    private static func parseClaudeTranscript(fileURL: URL, windowStart: Date) -> [TokenEventRecord] {
        // Track unique message/request IDs so streamed chunks don't double-count the same response.
        var dedupedByID: [String: TokenEventRecord] = [:]
        var orderedFallback: [TokenEventRecord] = []
        let formatters = TimestampFormatters()

        streamJSONLines(at: fileURL) { object in
            guard object["type"] as? String == "assistant",
                  let message = object["message"] as? [String: Any],
                  let usage = message["usage"] as? [String: Any] else {
                return
            }

            let rawModel = (message["model"] as? String) ?? "claude-sonnet"
            guard rawModel != "<synthetic>" else { return }

            guard let timestamp = formatters.parse(object["timestamp"]),
                  timestamp >= windowStart else {
                return
            }

            let inputTokens = integer(from: usage["input_tokens"])
            let cacheReadTokens = integer(from: usage["cache_read_input_tokens"])
            let cacheCreationTokens = integer(from: usage["cache_creation_input_tokens"])
            let outputTokens = integer(from: usage["output_tokens"])
            guard inputTokens + cacheReadTokens + cacheCreationTokens + outputTokens > 0 else {
                return
            }

            let record = TokenEventRecord(
                provider: .claude,
                model: rawModel,
                timestamp: timestamp,
                inputTokens: inputTokens,
                cacheReadTokens: cacheReadTokens,
                cacheCreationTokens: cacheCreationTokens,
                outputTokens: outputTokens
            )

            if let dedupeKey = (message["id"] as? String) ?? (object["requestId"] as? String),
               !dedupeKey.isEmpty {
                dedupedByID[dedupeKey] = record
            } else {
                orderedFallback.append(record)
            }
        }

        return Array(dedupedByID.values) + orderedFallback
    }

    private static func parseCodexRollout(fileURL: URL, windowStart: Date) -> [TokenEventRecord] {
        var activeModel = "gpt-5-codex"
        var tokenCountEvents: [TokenEventRecord] = []
        var fallbackUsageRecords: [TokenEventRecord] = []
        let formatters = TimestampFormatters()

        streamJSONLines(at: fileURL) { object in
            let type = object["type"] as? String
            let payload = object["payload"] as? [String: Any] ?? [:]

            if type == "session_meta" || type == "turn_context" {
                if let model = payload["model"] as? String, !model.isEmpty {
                    activeModel = model
                } else if let info = payload["info"] as? [String: Any],
                          let model = info["model"] as? String, !model.isEmpty {
                    activeModel = model
                }
                return
            }

            guard let timestamp = formatters.parse(object["timestamp"]),
                  timestamp >= windowStart else {
                return
            }

            if type == "event_msg",
               payload["type"] as? String == "token_count",
               let info = payload["info"] as? [String: Any],
               let lastUsage = info["last_token_usage"] as? [String: Any] {
                if let record = buildCodexRecord(usage: lastUsage, model: activeModel, timestamp: timestamp) {
                    tokenCountEvents.append(record)
                }
                return
            }

            if type == "token_usage_record" {
                let usageDict = (payload["usage"] as? [String: Any])
                    ?? (payload["turn_token_usage"] as? [String: Any])
                if let usageDict,
                   let record = buildCodexRecord(
                    usage: usageDict,
                    model: (payload["model"] as? String) ?? activeModel,
                    timestamp: timestamp
                   ) {
                    fallbackUsageRecords.append(record)
                }
            }
        }

        // Prefer event_msg/token_count so companion token_usage_record lines don't double-count the same turn.
        return tokenCountEvents.isEmpty ? fallbackUsageRecords : tokenCountEvents
    }

    private static func buildCodexRecord(
        usage: [String: Any],
        model: String,
        timestamp: Date
    ) -> TokenEventRecord? {
        let rawInput = integer(from: usage["input_tokens"])
        let cachedRead = integer(from: usage["cached_input_tokens"])
        let cacheWrite = integer(from: usage["cache_write_input_tokens"])
        let output = integer(from: usage["output_tokens"])
        // In Codex token logs, cached_input_tokens is included inside input_tokens.
        let uncachedInput = max(0, rawInput - cachedRead)

        guard uncachedInput + cachedRead + cacheWrite + output > 0 else {
            return nil
        }

        return TokenEventRecord(
            provider: .codex,
            model: model,
            timestamp: timestamp,
            inputTokens: uncachedInput,
            cacheReadTokens: cachedRead,
            cacheCreationTokens: cacheWrite,
            outputTokens: output
        )
    }

    // MARK: - Aggregation

    private static func aggregate(
        records: [TokenEventRecord],
        windowStart: Date,
        windowDays: Int,
        scannedFiles: Int,
        now: Date,
        calendar: Calendar
    ) -> UsageAnalyticsSnapshot {
        let dayFormatter = DateFormatter()
        dayFormatter.calendar = calendar
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.dateFormat = "yyyy-MM-dd"

        var dailyMap: [String: DailyTokenActivity] = [:]
        var orderedDayKeys: [String] = []
        for offset in 0..<windowDays {
            if let dayDate = calendar.date(byAdding: .day, value: offset, to: windowStart) {
                let key = dayFormatter.string(from: dayDate)
                orderedDayKeys.append(key)
                dailyMap[key] = DailyTokenActivity(dayKey: key, date: dayDate)
            }
        }

        var claudeTotals = TokenUsageTotals()
        var codexTotals = TokenUsageTotals()
        var totalTotals = TokenUsageTotals()
        var byModel: [String: ModelUsageSummary] = [:]

        for record in records {
            let rates = ModelPricingTable.rates(for: record.model, providerHint: record.provider)
            let cost = rates.estimateCostUSD(
                inputTokens: record.inputTokens,
                cacheReadTokens: record.cacheReadTokens,
                cacheCreationTokens: record.cacheCreationTokens,
                outputTokens: record.outputTokens
            )
            let delta = TokenUsageTotals(
                inputTokens: record.inputTokens,
                cacheReadTokens: record.cacheReadTokens,
                cacheCreationTokens: record.cacheCreationTokens,
                outputTokens: record.outputTokens,
                estimatedCostUSD: cost
            )

            totalTotals.add(delta)
            switch record.provider {
            case .claude: claudeTotals.add(delta)
            case .codex:  codexTotals.add(delta)
            }

            let modelKey = "\(record.provider.rawValue):\(record.model)"
            var modelEntry = byModel[modelKey] ?? ModelUsageSummary(
                model: record.model,
                provider: record.provider,
                totals: TokenUsageTotals()
            )
            modelEntry.totals.add(delta)
            byModel[modelKey] = modelEntry

            let dayStart = calendar.startOfDay(for: record.timestamp)
            let key = dayFormatter.string(from: dayStart)
            if var day = dailyMap[key] {
                switch record.provider {
                case .claude:
                    day.claudeTokens += delta.totalTokens
                    day.claudeCostUSD += cost
                case .codex:
                    day.codexTokens += delta.totalTokens
                    day.codexCostUSD += cost
                }
                dailyMap[key] = day
            }
        }

        let sortedModels = byModel.values.sorted { lhs, rhs in
            if lhs.totals.estimatedCostUSD == rhs.totals.estimatedCostUSD {
                return lhs.totals.totalTokens > rhs.totals.totalTokens
            }
            return lhs.totals.estimatedCostUSD > rhs.totals.estimatedCostUSD
        }

        let denseDays = orderedDayKeys.compactMap { dailyMap[$0] }
        return UsageAnalyticsSnapshot(
            generatedAt: now,
            windowDays: windowDays,
            claude: claudeTotals,
            codex: codexTotals,
            total: totalTotals,
            modelBreakdown: sortedModels,
            dailyActivity: denseDays,
            scannedFileCount: scannedFiles
        )
    }

    // MARK: - Streaming I/O helpers

    private static func deduplicatedExistingDirectories(
        _ urls: [URL],
        fileManager: FileManager
    ) -> [URL] {
        var seen: Set<String> = []
        return urls.compactMap { url in
            let std = url.standardizedFileURL
            guard seen.insert(std.path).inserted,
                  fileManager.fileExists(atPath: std.path) else {
                return nil
            }
            return std
        }
    }

    private static func recentJSONLFiles(
        under root: URL,
        modifiedAfter cutoff: Date,
        fileManager: FileManager
    ) -> [URL] {
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var files: [URL] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "jsonl",
                  let values = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  values.isRegularFile == true,
                  let modifiedAt = values.contentModificationDate,
                  modifiedAt >= cutoff else {
                continue
            }
            files.append(fileURL)
        }
        return files
    }

    private static func streamJSONLines(at fileURL: URL, onObject: ([String: Any]) -> Void) {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return }
        defer { try? handle.close() }

        var buffer = Data()
        let chunkSize = 64 * 1_024
        let newline = UInt8(ascii: "\n")

        while let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty {
            buffer.append(chunk)
            while let newlineIndex = buffer.firstIndex(of: newline) {
                let lineData = buffer.subdata(in: 0..<newlineIndex)
                buffer.removeSubrange(0...newlineIndex)
                if let object = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any] {
                    onObject(object)
                }
            }
        }
        if !buffer.isEmpty,
           let object = (try? JSONSerialization.jsonObject(with: buffer)) as? [String: Any] {
            onObject(object)
        }
    }

    private static func integer(from value: Any?) -> Int {
        switch value {
        case let number as NSNumber:
            max(0, number.intValue)
        case let text as String:
            max(0, Int(text) ?? 0)
        default:
            0
        }
    }

    private struct TimestampFormatters {
        let fractional: ISO8601DateFormatter
        let standard: ISO8601DateFormatter

        init() {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            self.fractional = f

            let s = ISO8601DateFormatter()
            s.formatOptions = [.withInternetDateTime]
            self.standard = s
        }

        func parse(_ value: Any?) -> Date? {
            guard let text = value as? String, !text.isEmpty else {
                if let num = value as? NSNumber {
                    return Date(timeIntervalSince1970: num.doubleValue)
                }
                return nil
            }
            return fractional.date(from: text) ?? standard.date(from: text)
        }
    }
}

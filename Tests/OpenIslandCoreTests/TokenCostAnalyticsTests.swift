import Foundation
import Testing
@testable import OpenIslandCore

struct TokenCostAnalyticsTests {
    @Test
    func modelPricingTableMatchesFamiliesAndComputesCost() {
        #expect(ModelPricingTable.rates(for: "claude-opus-4-6") == ModelPricingTable.claudeOpus)
        #expect(ModelPricingTable.rates(for: "claude-sonnet-4-5") == ModelPricingTable.claudeSonnet)
        #expect(ModelPricingTable.rates(for: "claude-haiku-4-5") == ModelPricingTable.claudeHaiku)
        #expect(ModelPricingTable.rates(for: "gpt-5-codex") == ModelPricingTable.gpt5)
        #expect(ModelPricingTable.rates(for: "gpt-5-mini") == ModelPricingTable.gptMini)
        #expect(ModelPricingTable.rates(for: "o3-pro") == ModelPricingTable.oSeries)
        #expect(ModelPricingTable.rates(for: "unknown-model", providerHint: .codex) == ModelPricingTable.gpt5)

        let cost = ModelPricingTable.claudeSonnet.estimateCostUSD(
            inputTokens: 1_000_000,
            cacheReadTokens: 1_000_000,
            cacheCreationTokens: 1_000_000,
            outputTokens: 1_000_000
        )
        #expect(abs(cost - (3.0 + 0.30 + 3.75 + 15.0)) < 0.0001)
    }

    @Test
    func scannerParsesClaudeAndCodexJSONLDedupesStreamsAndRespectsWindow() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("open-island-analytics-\(UUID().uuidString)", isDirectory: true)
        let claudeRoot = tempRoot.appendingPathComponent("claude/projects/repo-a", isDirectory: true)
        let codexRoot = tempRoot.appendingPathComponent("codex/sessions/2026/12/05", isDirectory: true)
        try fm.createDirectory(at: claudeRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: codexRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let iso = ISO8601DateFormatter()
        iso.timeZone = calendar.timeZone

        let now = try #require(iso.date(from: "2026-12-05T12:00:00Z"))
        let yesterday = try #require(iso.date(from: "2026-12-04T10:00:00Z"))
        let tooOld = try #require(iso.date(from: "2026-11-10T10:00:00Z"))

        // Claude transcript:
        // - streamed duplicate message.id "msg_1" keeps final counts (input 100, read 200, create 50, output 80)
        // - "<synthetic>" model must be ignored
        // - record older than 14-day window must be excluded
        let claudeLines = [
            """
            {"type":"assistant","timestamp":"\(iso.string(from: now))","requestId":"req_1","message":{"id":"msg_1","model":"claude-sonnet-4-5","usage":{"input_tokens":100,"cache_read_input_tokens":200,"cache_creation_input_tokens":50,"output_tokens":20}}}
            """,
            """
            {"type":"assistant","timestamp":"\(iso.string(from: now))","requestId":"req_1","message":{"id":"msg_1","model":"claude-sonnet-4-5","usage":{"input_tokens":100,"cache_read_input_tokens":200,"cache_creation_input_tokens":50,"output_tokens":80}}}
            """,
            """
            {"type":"assistant","timestamp":"\(iso.string(from: now))","requestId":"req_2","message":{"id":"msg_2","model":"<synthetic>","usage":{"input_tokens":999,"output_tokens":999}}}
            """,
            """
            {"type":"assistant","timestamp":"\(iso.string(from: tooOld))","requestId":"req_old","message":{"id":"msg_old","model":"claude-opus-4-6","usage":{"input_tokens":500,"output_tokens":500}}}
            """,
        ].joined(separator: "\n") + "\n"
        try claudeLines.write(to: claudeRoot.appendingPathComponent("session.jsonl"), atomically: true, encoding: .utf8)

        // Codex rollout:
        // - session_meta sets model gpt-5-codex
        // - event_msg token_count has input_tokens=1000, cached_input_tokens=400, output_tokens=120 -> uncached=600
        // - companion token_usage_record in same file should NOT double-count when token_count exists
        let codexLines = [
            """
            {"type":"session_meta","timestamp":"\(iso.string(from: yesterday))","payload":{"model":"gpt-5-codex"}}
            """,
            """
            {"type":"event_msg","timestamp":"\(iso.string(from: yesterday))","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":1000,"cached_input_tokens":400,"cache_write_input_tokens":50,"output_tokens":120}}}}
            """,
            """
            {"type":"token_usage_record","timestamp":"\(iso.string(from: yesterday))","payload":{"model":"gpt-5-codex","usage":{"input_tokens":1000,"cached_input_tokens":400,"output_tokens":120}}}
            """,
        ].joined(separator: "\n") + "\n"
        try codexLines.write(to: codexRoot.appendingPathComponent("rollout.jsonl"), atomically: true, encoding: .utf8)

        let snapshot = LocalUsageAnalyticsScanner.scan(
            claudeProjectsRoots: [tempRoot.appendingPathComponent("claude/projects", isDirectory: true)],
            codexSessionsRoots: [tempRoot.appendingPathComponent("codex/sessions", isDirectory: true)],
            windowDays: 14,
            now: now,
            calendar: calendar
        )

        #expect(snapshot.scannedFileCount == 2)
        #expect(snapshot.windowDays == 14)
        #expect(snapshot.dailyActivity.count == 14)

        // Claude: 100 + 200 + 50 + 80 = 430
        #expect(snapshot.claude.inputTokens == 100)
        #expect(snapshot.claude.cacheReadTokens == 200)
        #expect(snapshot.claude.cacheCreationTokens == 50)
        #expect(snapshot.claude.outputTokens == 80)
        #expect(snapshot.claude.totalTokens == 430)

        // Codex: uncached(1000-400=600) + read(400) + create(50) + out(120) = 1170
        #expect(snapshot.codex.inputTokens == 600)
        #expect(snapshot.codex.cacheReadTokens == 400)
        #expect(snapshot.codex.cacheCreationTokens == 50)
        #expect(snapshot.codex.outputTokens == 120)
        #expect(snapshot.codex.totalTokens == 1170)

        #expect(snapshot.total.totalTokens == 1600)
        #expect(snapshot.modelBreakdown.count == 2)
        #expect(snapshot.modelBreakdown.first?.model == "gpt-5-codex")
        #expect(snapshot.peakDailyTokens == 1170)

        let todayBucket = snapshot.dailyActivity.last
        #expect(todayBucket?.dayKey == "2026-12-05")
        #expect(todayBucket?.claudeTokens == 430)
        #expect(todayBucket?.codexTokens == 0)

        let yesterdayBucket = snapshot.dailyActivity.dropLast().last
        #expect(yesterdayBucket?.dayKey == "2026-12-04")
        #expect(yesterdayBucket?.codexTokens == 1170)
    }

    @Test
    func quotaWarningEvaluatorHonorsThresholdAndIncludeCodexFlag() {
        let claude = ClaudeUsageSnapshot(
            fiveHour: ClaudeUsageWindow(usedPercentage: 45, resetsAt: nil),
            sevenDay: ClaudeUsageWindow(usedPercentage: 72, resetsAt: nil),
            cachedAt: .now
        )
        let codex = CodexUsageSnapshot(
            sourceFilePath: "/tmp/rollout.jsonl",
            capturedAt: .now,
            planType: "pro",
            windows: [
                CodexUsageWindow(
                    key: "primary",
                    label: "5h",
                    usedPercentage: 88,
                    leftPercentage: 12,
                    windowMinutes: 300,
                    resetsAt: nil
                )
            ]
        )

        #expect(UsageQuotaWarningEvaluator.highestPercentage(claude: claude, codex: codex, includeCodex: false) == 72)
        #expect(UsageQuotaWarningEvaluator.highestPercentage(claude: claude, codex: codex, includeCodex: true) == 88)

        #expect(UsageQuotaWarningEvaluator.isWarningTriggered(highestPercentage: 88, thresholdPercent: 80) == true)
        #expect(UsageQuotaWarningEvaluator.isWarningTriggered(highestPercentage: 72, thresholdPercent: 80) == false)
        #expect(UsageQuotaWarningEvaluator.isWarningTriggered(highestPercentage: 95, thresholdPercent: 0) == false)
    }
}

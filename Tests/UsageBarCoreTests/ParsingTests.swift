import XCTest
@testable import UsageBarCore

final class ParsingTests: XCTestCase {
    func claudeLine(
        id: String = "msg_1",
        model: String = "claude-opus-5-5",
        input: Int = 10,
        output: Int = 100,
        cacheRead: Int = 1000,
        cacheWrite: Int = 50,
        block: Int = 0,
        timestamp: String = "2026-12-04T15:00:00.000Z"
    ) -> String {
        """
        {"type":"assistant","timestamp":"\(timestamp)","apiBlockIndex":\(block),\
        "message":{"id":"\(id)","model":"\(model)","usage":{"input_tokens":\(input),\
        "output_tokens":\(output),"cache_read_input_tokens":\(cacheRead),\
        "cache_creation_input_tokens":\(cacheWrite)}}}
        """
    }

    func testClaudeRecordParsesUsage() {
        let record = ClaudeLog.record(fromLine: claudeLine())
        XCTAssertNotNil(record)
        XCTAssertEqual(record?.model, "claude-opus-5-5")
        XCTAssertEqual(record?.tokens.input, 10)
        XCTAssertEqual(record?.tokens.output, 100)
        XCTAssertEqual(record?.tokens.cacheRead, 1000)
        XCTAssertEqual(record?.tokens.cacheWrite, 50)
    }

    func testClaudeRecordIgnoresLinesWithoutUsageAndSyntheticModels() {
        XCTAssertNil(ClaudeLog.record(fromLine: #"{"type":"user","message":{"content":"hi"}}"#))
        let synthetic = claudeLine(model: "<synthetic>", input: 5, output: 5, cacheRead: 0, cacheWrite: 0)
        XCTAssertNil(ClaudeLog.record(fromLine: synthetic))
    }

    func testClaudeZeroTokenRecordIsIgnored() {
        let line = claudeLine(input: 0, output: 0, cacheRead: 0, cacheWrite: 0)
        XCTAssertNil(ClaudeLog.record(fromLine: line))
    }

    func testClaudeDedupeKeyDistinguishesBlocks() {
        let a = ClaudeLog.record(fromLine: claudeLine(block: 0))?.key
        let b = ClaudeLog.record(fromLine: claudeLine(block: 1))?.key
        let c = ClaudeLog.record(fromLine: claudeLine(block: 0))?.key
        XCTAssertNotNil(a)
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(a, c)
    }

    func testCodexEvents() {
        let context = #"{"timestamp":"2026-12-04T15:00:00.000Z","type":"turn_context","payload":{"model":"gpt-6.1-sol"}}"#
        guard case .context(let model)? = CodexLog.event(fromLine: context) else {
            return XCTFail("expected context event")
        }
        XCTAssertEqual(model, "gpt-6.1-sol")

        let tokens = #"{"timestamp":"2026-12-04T15:00:05.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":500},"last_token_usage":{"input_tokens":100,"cached_input_tokens":20,"cache_write_input_tokens":0,"output_tokens":5,"total_tokens":125}},"rate_limits":{"primary":{"used_percent":12.5,"window_minutes":10080,"resets_at":1795619089},"plan_type":"prolite"}}}"#
        guard case .tokens(_, let counts, _, let quota)? = CodexLog.event(fromLine: tokens) else {
            return XCTFail("expected token event")
        }
        XCTAssertEqual(counts.input, 100)
        XCTAssertEqual(counts.cacheRead, 20)
        XCTAssertEqual(counts.output, 5)
        XCTAssertEqual(quota?.usedPercent, 12.5)
        XCTAssertEqual(quota?.windowMinutes, 10080)
        XCTAssertEqual(quota?.planType, "prolite")
    }

    func testQuotaPayloads() {
        let claude = """
        {"five_hour":{"utilization":38.0,"resets_at":"2026-12-04T20:00:00.000000+00:00"},
         "seven_day":{"utilization":71.5,"resets_at":"2026-12-05T00:59:59.691753+00:00"},
         "seven_day_opus":null,"seven_day_sonnet":null}
        """.data(using: .utf8)!
        let parsed = QuotaParsing.claudeUsage(claude)
        XCTAssertEqual(parsed.windows.count, 2)
        XCTAssertEqual(parsed.windows[0].label, "5-hour")
        XCTAssertEqual(parsed.windows[0].leftPercent, 62, accuracy: 0.001)
        XCTAssertNotNil(parsed.windows[0].resetsAt)
        XCTAssertEqual(parsed.windows[1].label, "Weekly")
        XCTAssertEqual(parsed.windows[1].usedPercent, 71.5, accuracy: 0.001)

        let codex = """
        {"plan_type":"pro","rate_limit":{"primary_window":{"used_percent":38,"limit_window_seconds":604800,"reset_after_seconds":477557,"reset_at":1796887680},"secondary_window":null}}
        """.data(using: .utf8)!
        let codexParsed = QuotaParsing.codexUsage(codex)
        XCTAssertEqual(codexParsed.plan, "pro")
        XCTAssertEqual(codexParsed.windows.count, 1)
        XCTAssertEqual(codexParsed.windows[0].label, "Weekly")
        XCTAssertEqual(codexParsed.windows[0].leftPercent, 62, accuracy: 0.001)
        XCTAssertNotNil(codexParsed.windows[0].resetsAt)
    }

    func testQuotaSummaryMenuBarText() {
        let claude = PlanQuota(provider: .claude, planName: "MAX", windows: [
            QuotaWindow(id: "seven_day", label: "Weekly", usedPercent: 100)
        ], source: .live)
        let codex = PlanQuota(provider: .codex, planName: "pro", windows: [
            QuotaWindow(id: "primary", label: "Weekly", usedPercent: 39),
            QuotaWindow(id: "five", label: "5-hour", usedPercent: 10)
        ], source: .live)
        // The menu bar shows the tightest window, which is the one with least headroom.
        XCTAssertEqual(codex.tightest?.label, "Weekly")
        XCTAssertEqual(QuotaSummary.menuBarText(claude: claude, codex: codex), "C 7d 0.0% · X 7d 61%")
    }

    func testPricingMatchesExactWildcardAndDefaults() {
        let rates = [
            "claude-opus-5-5": Pricing.Rate(input: 15, output: 75, cacheRead: 1.5, cacheWrite: 18.75),
            "claude-opus*": Pricing.Rate(input: 1, output: 1, cacheRead: 1, cacheWrite: 1)
        ]
        let pricing = Pricing(currency: "USD", unit: "per_million_tokens", updated: "2026-12-04",
                              models: rates,
                              defaults: Pricing.Rate(input: 3, output: 15, cacheRead: 0.3, cacheWrite: 3.75))
        let exact = pricing.rate(for: "claude-opus-5-5")
        XCTAssertTrue(exact.exact)
        XCTAssertEqual(exact.rate.input, 15)

        let wildcard = pricing.rate(for: "claude-opus-9")
        XCTAssertTrue(wildcard.exact)
        XCTAssertEqual(wildcard.rate.input, 1)

        let fallback = pricing.rate(for: "mystery-model")
        XCTAssertFalse(fallback.exact)
        XCTAssertEqual(fallback.rate.input, 3)

        let cost = pricing.cost(of: TokenCounts(input: 1_000_000, output: 0, cacheRead: 0, cacheWrite: 0), model: "claude-opus-5-5")
        XCTAssertEqual(cost.cost, 15, accuracy: 0.0001)
    }

    func testPeriodCutoffs() {
        let calendar = Calendar(identifier: .gregorian)
        let now = ISOClock.date(from: "2026-12-04T18:00:00Z")!
        let today = Period.today.includes(day: DayStamp.string(for: now, calendar: calendar), now: now, calendar: calendar)
        XCTAssertTrue(today)
        XCTAssertFalse(Period.week.includes(day: "2026-11-20", now: now, calendar: calendar))
        XCTAssertTrue(Period.month.includes(day: "2026-11-20", now: now, calendar: calendar))
        XCTAssertTrue(Period.all.includes(day: "2020-01-01", now: now, calendar: calendar))
    }

    func testCountdownAndFormat() {
        let now = Date()
        XCTAssertEqual(Countdown.short(until: now.addingTimeInterval(2 * 3600 + 14 * 60), now: now), "2h 14m")
        XCTAssertEqual(Countdown.short(until: now.addingTimeInterval(-5), now: now), "due")
        XCTAssertEqual(Format.tokens(1_234_567), "1.23M")
        XCTAssertEqual(Format.money(0.004), "$0.0040")
    }
}

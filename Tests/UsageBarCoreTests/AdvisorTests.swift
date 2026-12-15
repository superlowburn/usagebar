import XCTest
@testable import UsageBarCore

final class AdvisorTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1800000000)

    func row(_ kind: ProviderKind, _ left: Double, age: Double = 0, pulse: ModelPulseReading.Status? = nil) -> Glance {
        let quota = PlanQuota(provider: kind, planName: nil, windows: [
            QuotaWindow(id: "session", label: "Session", usedPercent: 100 - left, resetsAt: now.addingTimeInterval(3600))
        ], fetchedAt: now.addingTimeInterval(-age), source: .live)
        return Glance(kind: kind, quota: quota, pulse: pulse, now: now, maxAge: 600)
    }

    func testPreferenceYieldsToLowQuotaAndBreakExpires() {
        var advisor = Advisor()
        advisor.favorite = .claude
        let rows = [row(.codex, 90), row(.claude, 50)]
        XCTAssertEqual(advisor.ranked(rows, now: now).map(\.id), [.claude, .codex])
        XCTAssertEqual(advisor.ranked([rows[0], row(.claude, 12)], now: now).first?.id, .codex)
        advisor.paused[.claude] = now.addingTimeInterval(60)
        XCTAssertEqual(advisor.ranked(rows, now: now).map(\.id), [.codex])
        XCTAssertEqual(advisor.ranked(rows, now: now.addingTimeInterval(60)).first?.id, .claude)
    }

    func testNoPickForStaleEmptyDegradedOrMissingData() {
        let rows = [row(.codex, 90, age: 601), row(.claude, 0), row(.gemini, 70, pulse: .red),
                    Glance(kind: .minimax, now: now, maxAge: 600)]
        XCTAssertTrue(Advisor().ranked(rows, now: now).isEmpty)
    }

    func testMixedReportsYieldToHealthyAlternativeAndPinsMarkRetries() {
        var advisor = Advisor()
        advisor.favorite = .gemini
        advisor.pins = [.gemini, .codex]
        let mixed = row(.gemini, 95, pulse: .yellow)
        XCTAssertEqual(advisor.ranked([mixed, row(.codex, 45, pulse: .green)], now: now).first?.id, .codex)
        var retry = row(.codex, 75, age: 700)
        retry.retrying = true
        XCTAssertEqual(advisor.pinText([retry, mixed], now: now), "G 95% · X …")
    }

    func testTaskUsesKnownModelRatherThanInventingAName() {
        var advisor = Advisor()
        advisor.task = .deep
        XCTAssertEqual(advisor.suggestion(.gemini, models: ["unknown"]), "Provider default")
        XCTAssertEqual(advisor.suggestion(.gemini, models: ["gemini-flash-preview", "gemini-pro"]), "gemini-pro")
        XCTAssertEqual(advisor.suggestion(.claude, models: ["claude-sonnet", "claude-opus"]), "claude-opus")
    }

    func testPrepaidIsLastAndNeverSuggestedWhenEmpty() {
        let balance = BalanceReading(total: 5, currency: "USD", granted: 0, toppedUp: 5, isAvailable: true, fetchedAt: now)
        let paid = Glance(kind: .deepseek, balance: balance, now: now, maxAge: 600)
        XCTAssertEqual(Advisor().ranked([paid, row(.codex, 5)], now: now).map(\.id), [.codex, .deepseek])
        var empty = balance
        empty.total = 0
        XCTAssertTrue(Advisor().ranked([Glance(kind: .deepseek, balance: empty, now: now, maxAge: 600)], now: now).isEmpty)
    }

    func testTaskModelsEffortAndPinsRoundTrip() throws {
        var advisor = Advisor()
        advisor.task = .quick
        XCTAssertEqual(advisor.suggestion(.claude, models: ["claude-opus", "claude-haiku"]), "claude-haiku")
        XCTAssertEqual(advisor.suggestion(.codex, models: ["gpt-mini"]), "gpt-mini · Low")
        advisor.models[.codex] = "Custom"
        advisor.efforts[.codex] = .high
        advisor.pins = [.codex, .claude]
        advisor.metrics[.claude] = .reset
        let saved = try JSONDecoder().decode(Advisor.self, from: JSONEncoder().encode(advisor))
        XCTAssertEqual(saved.suggestion(.codex, models: []), "Custom · High")
        XCTAssertEqual(saved.pinText([row(.claude, 40), row(.codex, 85)], now: now), "X 85% · C 1h")
        advisor.task = .deep
        XCTAssertNil(advisor.models[.codex])
        XCTAssertEqual(advisor.suggestion(.codex, models: ["gpt-mini", "gpt-pro"]), "gpt-pro · High")
    }
}

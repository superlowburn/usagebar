import XCTest
@testable import UsageBarCore

final class GlanceTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1800000000)

    func reading(_ used: Double, age: Double = 0, reset: Double = 3600) -> PlanQuota {
        PlanQuota(provider: .claude, planName: nil, windows: [
            QuotaWindow(id: "weekly", label: "Weekly", usedPercent: used, resetsAt: now.addingTimeInterval(reset))
        ], fetchedAt: now.addingTimeInterval(-age), source: .live)
    }

    func testPaceRequiresRecentMatchingReadingsAndExhaustionBeforeReset() {
        let quota = reading(94)
        XCTAssertEqual(quota.risk(since: reading(91, age: 1200))?.date, now.addingTimeInterval(2400))
        XCTAssertNil(quota.risk(since: reading(91, age: 10)))
        XCTAssertNil(quota.risk(since: reading(91, age: 7200)))
        XCTAssertNil(quota.risk(since: reading(91, age: 1200, reset: 4000)))
        XCTAssertNil(reading(80).risk(since: reading(79, age: 1200)))
        XCTAssertNil(quota.risk(since: nil))
    }

    func testStaleDataCannotTriggerLowQuotaAlert() {
        for quota in [reading(99, age: 1000), reading(99, reset: -1), reading(99).carrying(error: "HTTP 429")] {
            let row = Glance(kind: .claude, quota: quota, now: now, maxAge: 600)
            XCTAssertTrue(row.stale)
            XCTAssertNil(row.alert)
        }
    }

    func testBurstWith94PercentLeftDoesNotWarn() {
        var current = reading(6, reset: 486000)
        var prior = reading(5, age: 295, reset: 486000)
        current.provider = .codex
        prior.provider = .codex
        let row = Glance(kind: .codex, quota: current, previous: prior, now: now, maxAge: 600)
        XCTAssertEqual(row.value, "94% left")
        XCTAssertNil(row.alert)
        XCTAssertNil(row.deadline)
        XCTAssertNil(reading(65).risk(since: reading(30, age: 600)))
    }

    func testLowQuotaDoesNotExtrapolateFarBeyondObservedInterval() {
        let current = reading(91, reset: 86400)
        let prior = reading(90, age: 600, reset: 86400)
        let row = Glance(kind: .claude, quota: current, previous: prior, now: now, maxAge: 600)
        XCTAssertNil(row.deadline)
        XCTAssertEqual(row.alert, "Claude has 9% left")
        XCTAssertNil(current.risk(since: reading(80, age: 300, reset: 86400)))
    }

    func testGeminiRequiresFreshQuotaNotJustSavedCredentials() {
        func status(_ quota: PlanQuota?, saved: Bool = true) -> GeminiConnection {
            GeminiConnection(quota: quota, saved: saved, now: now, maxAge: 600)
        }
        var live = reading(2)
        live.provider = .gemini
        XCTAssertEqual(status(live), .connected)
        XCTAssertEqual(status(nil), .unverified)
        XCTAssertEqual(status(nil, saved: false), .disconnected)
        XCTAssertEqual(status(live.carrying(error: "HTTP 429")), .stale)
        XCTAssertEqual(status(live.carrying(error: GeminiWebClient.expiredSession + " — showing last reading")), .expired)
        live.fetchedAt = now.addingTimeInterval(-900)
        XCTAssertEqual(status(live), .stale)
    }

    func testFasterWindowWinsAndMixedProviderIsNotSuggested() {
        var quota = reading(95)
        var previous = reading(95, age: 600)
        quota.windows.append(QuotaWindow(id: "short", label: "5-hour", usedPercent: 80, resetsAt: now.addingTimeInterval(3600)))
        previous.windows.append(QuotaWindow(id: "short", label: "5-hour", usedPercent: 60, resetsAt: now.addingTimeInterval(3600)))
        let row = Glance(kind: .claude, quota: quota, previous: previous, now: now, maxAge: 600)
        XCTAssertEqual(row.alert, "Claude may run out in 10m")
        XCTAssertTrue(row.subtitle.contains("5-hour"))
        let mixed = Glance(kind: .gemini, quota: reading(10), pulse: .yellow, now: now, maxAge: 600)
        XCTAssertFalse(mixed.canSuggest)
    }

    func testPriorityAndSuggestionsUseOnlyCurrentReadings() {
        let stale = Glance(kind: .claude, quota: reading(100, age: 900), pulse: .green, now: now, maxAge: 600)
        let healthy = Glance(kind: .claude, quota: reading(10), pulse: .green, now: now, maxAge: 600)
        var mini = reading(99)
        mini.provider = .minimax
        let low = Glance(kind: .minimax, quota: mini, now: now, maxAge: 600)
        XCTAssertEqual([stale, low].priority?.id, .minimax)
        XCTAssertTrue([stale, healthy].priority?.stale == true)
        XCTAssertFalse(stale.canSuggest)
        XCTAssertTrue(healthy.canSuggest)
        XCTAssertNil([healthy].priority)
    }

    func testBalanceErrorIsNotADepletedAccount() {
        let balance = BalanceReading(total: 0, currency: "USD", granted: 0, toppedUp: 0,
                                     isAvailable: false, fetchedAt: now, error: "Network unavailable")
        let row = Glance(kind: .deepseek, balance: balance, now: now, maxAge: 600)
        XCTAssertTrue(row.stale)
        XCTAssertEqual(row.value, "—")
        XCTAssertNil(row.alert)
    }
}

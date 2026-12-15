import XCTest
@testable import UsageBarCore

final class RunwayAlertTests: XCTestCase {
    // 2026-12-15 14:20:00 UTC (Tuesday)
    let now = Date(timeIntervalSince1970: 1_797_344_400)
    let utc = TimeZone(secondsFromGMT: 0)!
    let enUS = Locale(identifier: "en_US")
    var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = utc
        return cal
    }

    private func quota(
        _ kind: ProviderKind,
        used: Double,
        age: TimeInterval = 0,
        resetIn: TimeInterval = 2 * 3600 + 40 * 60,
        windowID: String = "five_hour",
        label: String = "5-hour",
        scope: String? = nil,
        at reference: Date? = nil
    ) -> PlanQuota {
        let base = reference ?? now
        return PlanQuota(
            provider: kind,
            planName: nil,
            windows: [
                QuotaWindow(
                    id: windowID,
                    label: label,
                    usedPercent: used,
                    resetsAt: base.addingTimeInterval(resetIn),
                    scope: scope
                )
            ],
            fetchedAt: base.addingTimeInterval(-age),
            source: .live
        )
    }

    private func atRiskRow(
        _ kind: ProviderKind = .claude,
        previousUsed: Double = 91,
        currentUsed: Double = 94,
        elapsed: TimeInterval = 1200,
        resetIn: TimeInterval = 2 * 3600 + 40 * 60,
        windowID: String = "five_hour",
        label: String = "5-hour",
        scope: String? = nil,
        at reference: Date? = nil
    ) -> Glance {
        let base = reference ?? now
        let prev = quota(kind, used: previousUsed, age: elapsed, resetIn: resetIn, windowID: windowID, label: label, scope: scope, at: base)
        let curr = quota(kind, used: currentUsed, age: 0, resetIn: resetIn, windowID: windowID, label: label, scope: scope, at: base)
        return Glance(kind: kind, quota: curr, previous: prev, now: base, maxAge: 600)
    }

    private func healthyRow(_ kind: ProviderKind, left: Double, pulse: ModelPulseReading.Status? = .green) -> Glance {
        let curr = quota(kind, used: 100 - left, resetIn: 4 * 3600)
        return Glance(kind: kind, quota: curr, pulse: pulse, now: now, maxAge: 600)
    }

    func testFiresAlertWithRunwayAndBestAlternative() {
        var tracker = RunwayAlertTracker()
        let claude = atRiskRow(.claude) // 6% left, dropped 3% in 20m -> 40m left, 2h before 5:00 PM reset
        let codex = healthyRow(.codex, left: 62)

        let alerts = tracker.alerts(
            for: [claude, codex],
            advisor: Advisor(),
            now: now,
            calendar: calendar,
            locale: enUS,
            timeZone: utc
        )

        XCTAssertEqual(alerts.count, 1)
        let alert = alerts[0]
        XCTAssertEqual(alert.provider, .claude)
        XCTAssertEqual(alert.windowKey, "five_hour")
        XCTAssertEqual(alert.title, "Claude will run out about 2 h before its 5:00\u{202F}PM reset"
            .replacingOccurrences(of: "\u{202F}", with: alert.title.contains("\u{202F}") ? "\u{202F}" : " "))
        XCTAssertEqual(alert.body, "At this pace you have ~40 min left. Codex has 62% left.")
    }

    func testDeduplicatesWithinWindowAndAllowsJitterAndPersistsAcrossReload() throws {
        var tracker = RunwayAlertTracker()
        let claude = atRiskRow(.claude, resetIn: 2 * 3600 + 40 * 60)

        let first = tracker.alerts(for: [claude], advisor: Advisor(), now: now, calendar: calendar, locale: enUS, timeZone: utc)
        XCTAssertEqual(first.count, 1)

        // Small reset timestamp jitter (+30s) in the same window must not re-fire.
        let jittered = atRiskRow(.claude, resetIn: 2 * 3600 + 40 * 60 + 30)
        let second = tracker.alerts(for: [jittered], advisor: Advisor(), now: now.addingTimeInterval(60), calendar: calendar, locale: enUS, timeZone: utc)
        XCTAssertTrue(second.isEmpty)

        // Persisted tracker reloaded after relaunch also suppresses duplicate.
        let data = try JSONEncoder().encode(tracker)
        var reloaded = try JSONDecoder().decode(RunwayAlertTracker.self, from: data)
        let third = reloaded.alerts(for: [claude], advisor: Advisor(), now: now.addingTimeInterval(120), calendar: calendar, locale: enUS, timeZone: utc)
        XCTAssertTrue(third.isEmpty)

        // After a new window starts (3 hours later, next 5h window), it can fire again.
        let later = now.addingTimeInterval(3 * 3600)
        let nextWindow = atRiskRow(.claude, resetIn: 4 * 3600 + 40 * 60, at: later)
        let fourth = reloaded.alerts(for: [nextWindow], advisor: Advisor(), now: later, calendar: calendar, locale: enUS, timeZone: utc)
        XCTAssertEqual(fourth.count, 1)
    }

    func testTracksDistinctWindowsAndProvidersSeparately() {
        var tracker = RunwayAlertTracker()
        let claude5h = atRiskRow(.claude, resetIn: 2 * 3600 + 40 * 60, windowID: "five_hour", label: "5-hour")
        let claude7d = atRiskRow(.claude, resetIn: 3 * 86400, windowID: "seven_day", label: "Weekly")
        let codex = atRiskRow(.codex, resetIn: 2 * 86400, windowID: "primary", label: "Weekly")

        XCTAssertEqual(tracker.alerts(for: [claude5h], advisor: Advisor(), now: now, calendar: calendar, locale: enUS, timeZone: utc).count, 1)
        XCTAssertEqual(tracker.alerts(for: [claude7d], advisor: Advisor(), now: now, calendar: calendar, locale: enUS, timeZone: utc).count, 1)
        XCTAssertEqual(tracker.alerts(for: [codex], advisor: Advisor(), now: now, calendar: calendar, locale: enUS, timeZone: utc).count, 1)
        XCTAssertTrue(tracker.alerts(for: [claude5h, claude7d, codex], advisor: Advisor(), now: now, calendar: calendar, locale: enUS, timeZone: utc).isEmpty)
    }

    func testSkipsWhenResetIsLessThan15MinutesAway() {
        var tracker = RunwayAlertTracker()
        // 4% left, dropped 6% in 10m -> runway = 400s (~6.7m), reset in 14m (< 15m)
        let nearReset = atRiskRow(.claude, previousUsed: 90, currentUsed: 96, elapsed: 600, resetIn: 14 * 60)
        XCTAssertNotNil(nearReset.deadline)
        XCTAssertTrue(tracker.alerts(for: [nearReset], advisor: Advisor(), now: now, calendar: calendar, locale: enUS, timeZone: utc).isEmpty)

        // Reset at exactly 15m fires.
        let atThreshold = atRiskRow(.claude, previousUsed: 90, currentUsed: 96, elapsed: 600, resetIn: 15 * 60)
        XCTAssertEqual(tracker.alerts(for: [atThreshold], advisor: Advisor(), now: now, calendar: calendar, locale: enUS, timeZone: utc).count, 1)
    }

    func testSkipsStaleEmptyOnPaceAndPrepaidRows() {
        var tracker = RunwayAlertTracker()
        // Stale reading
        let staleQuota = quota(.claude, used: 94, age: 900)
        let stale = Glance(kind: .claude, quota: staleQuota, previous: quota(.claude, used: 91, age: 2100), now: now, maxAge: 600)
        // Already at 0% left
        let empty = Glance(kind: .codex, quota: quota(.codex, used: 100), now: now, maxAge: 600)
        // On pace (healthy)
        let healthy = healthyRow(.gemini, left: 75)
        // Prepaid DeepSeek with low balance
        let deepseek = Glance(
            kind: .deepseek,
            balance: BalanceReading(total: 0.50, currency: "USD", granted: 0, toppedUp: 0.50, isAvailable: true, fetchedAt: now),
            burn: BurnEstimate(perDay: 1.0, daysLeft: 0.5, windowDays: 3),
            now: now,
            maxAge: 600
        )

        let alerts = tracker.alerts(for: [stale, empty, healthy, deepseek], advisor: Advisor(), now: now, calendar: calendar, locale: enUS, timeZone: utc)
        XCTAssertTrue(alerts.isEmpty)
    }

    func testAlternativeRespectsAdvisorAndPrepaidFallback() {
        var tracker = RunwayAlertTracker()
        var advisor = Advisor()
        advisor.paused[.codex] = now.addingTimeInterval(3600)

        let claude = atRiskRow(.claude)
        let pausedCodex = healthyRow(.codex, left: 90)
        let degradedGemini = healthyRow(.gemini, left: 80, pulse: .red)
        let lowMiniMax = healthyRow(.minimax, left: 10) // has alert (<= 20%)
        let deepseek = Glance(
            kind: .deepseek,
            balance: BalanceReading(total: 42.10, currency: "USD", granted: 0, toppedUp: 42.10, isAvailable: true, fetchedAt: now),
            now: now,
            maxAge: 600
        )

        let withPrepaid = tracker.alerts(
            for: [claude, pausedCodex, degradedGemini, lowMiniMax, deepseek],
            advisor: advisor,
            now: now,
            calendar: calendar,
            locale: enUS,
            timeZone: utc
        )
        XCTAssertEqual(withPrepaid.count, 1)
        XCTAssertEqual(withPrepaid[0].body, "At this pace you have ~40 min left. DeepSeek has $42.10 prepaid.")

        // No healthy alternative at all -> clean body with no trailing filler.
        var freshTracker = RunwayAlertTracker()
        let alone = freshTracker.alerts(
            for: [claude, pausedCodex, degradedGemini, lowMiniMax],
            advisor: advisor,
            now: now,
            calendar: calendar,
            locale: enUS,
            timeZone: utc
        )
        XCTAssertEqual(alone.count, 1)
        XCTAssertEqual(alone[0].body, "At this pace you have ~40 min left.")
    }

    func testTomorrowAndMultiDayResetPhrasesAndPruning() {
        var tracker = RunwayAlertTracker()
        // Reset tomorrow at 09:00 UTC (18h 40m from 14:20 UTC)
        let tomorrowRow = atRiskRow(.claude, resetIn: 18 * 3600 + 40 * 60)
        let tomorrowAlerts = tracker.alerts(for: [tomorrowRow], advisor: Advisor(), now: now, calendar: calendar, locale: enUS, timeZone: utc)
        XCTAssertEqual(tomorrowAlerts.count, 1)
        XCTAssertTrue(tomorrowAlerts[0].title.contains("before tomorrow's "), tomorrowAlerts[0].title)
        XCTAssertTrue(tomorrowAlerts[0].title.contains("18 h"), tomorrowAlerts[0].title)

        // Reset in 3 days (Friday 14:20 UTC)
        let multiDayRow = atRiskRow(.codex, resetIn: 3 * 86400)
        let multiDayAlerts = tracker.alerts(for: [multiDayRow], advisor: Advisor(), now: now, calendar: calendar, locale: enUS, timeZone: utc)
        XCTAssertEqual(multiDayAlerts.count, 1)
        XCTAssertTrue(multiDayAlerts[0].title.contains("3 days before its Fri "), multiDayAlerts[0].title)
        XCTAssertEqual(tracker.trackedCount, 2)

        // Advancing past both reset times prunes stale entries.
        _ = tracker.alerts(for: [], advisor: Advisor(), now: now.addingTimeInterval(4 * 86400), calendar: calendar, locale: enUS, timeZone: utc)
        XCTAssertEqual(tracker.trackedCount, 0)
    }
}

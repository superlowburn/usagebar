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
        resetIn: TimeInterval = 2 * 3600 + 20 * 60,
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

    // Default: 6% left, dropped 6% in 20m -> 20m left (within 30m "close" threshold), reset 2h 20m away (2h early).
    private func atRiskRow(
        _ kind: ProviderKind = .claude,
        previousUsed: Double = 88,
        currentUsed: Double = 94,
        elapsed: TimeInterval = 1200,
        resetIn: TimeInterval = 2 * 3600 + 20 * 60,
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

    func testFiresAlertOnlyWhenCloseAndIncludesBestAlternative() {
        var tracker = RunwayAlertTracker()
        // 40 min left (> 30 min threshold) must NOT fire yet.
        let farOut = atRiskRow(.claude, previousUsed: 91, currentUsed: 94, elapsed: 1200, resetIn: 2 * 3600 + 40 * 60)
        XCTAssertNotNil(farOut.deadline)
        XCTAssertTrue(tracker.alerts(for: [farOut], advisor: Advisor(), now: now, calendar: calendar, locale: enUS, timeZone: utc).isEmpty)

        // 20 min left (<= 30 min threshold), 2h before 4:40 PM reset -> fires.
        let close = atRiskRow(.claude)
        let codex = healthyRow(.codex, left: 62)
        let alerts = tracker.alerts(
            for: [close, codex],
            advisor: Advisor(),
            now: now,
            calendar: calendar,
            locale: enUS,
            timeZone: utc
        )

        XCTAssertEqual(alerts.count, 1)
        let alert = alerts[0]
        XCTAssertEqual(alert.kind, .runway)
        XCTAssertEqual(alert.provider, .claude)
        XCTAssertEqual(alert.windowKey, "five_hour")
        XCTAssertEqual(alert.title, "Claude will run out about 2 h before its 4:40\u{202F}PM reset"
            .replacingOccurrences(of: "\u{202F}", with: alert.title.contains("\u{202F}") ? "\u{202F}" : " "))
        XCTAssertEqual(alert.body, "At this pace you have ~20 min left. Codex has 62% left.")
    }

    func testSkipsWhenEarlyMarginIsTooSmall() {
        var tracker = RunwayAlertTracker()
        // 13 min left, reset in 16 min (only 3 min early < 5 min minimum).
        let barelyEarly = atRiskRow(.claude, previousUsed: 84, currentUsed: 92, elapsed: 960, resetIn: 16 * 60)
        // seconds = 960 * 8 / 8 = 960s = 16m -> adjust to 13m: dropped 6 in 600s -> 8 left -> 800s (~13.3m)
        let row = atRiskRow(.claude, previousUsed: 86, currentUsed: 92, elapsed: 600, resetIn: 16 * 60)
        _ = barelyEarly
        XCTAssertNotNil(row.deadline)
        XCTAssertTrue(tracker.alerts(for: [row], advisor: Advisor(), now: now, calendar: calendar, locale: enUS, timeZone: utc).isEmpty)
    }

    func testDeduplicatesWithinWindowAndAllowsJitterAndPersistsAcrossReload() throws {
        var tracker = RunwayAlertTracker()
        let claude = atRiskRow(.claude, resetIn: 2 * 3600 + 20 * 60)

        let first = tracker.alerts(for: [claude], advisor: Advisor(), now: now, calendar: calendar, locale: enUS, timeZone: utc)
        XCTAssertEqual(first.count, 1)

        // Small reset timestamp jitter (+30s) in the same window must not re-fire.
        let jittered = atRiskRow(.claude, resetIn: 2 * 3600 + 20 * 60 + 30)
        let second = tracker.alerts(for: [jittered], advisor: Advisor(), now: now.addingTimeInterval(60), calendar: calendar, locale: enUS, timeZone: utc)
        XCTAssertTrue(second.isEmpty)

        // Persisted tracker reloaded after relaunch also suppresses duplicate.
        let data = try JSONEncoder().encode(tracker)
        var reloaded = try JSONDecoder().decode(RunwayAlertTracker.self, from: data)
        let third = reloaded.alerts(for: [claude], advisor: Advisor(), now: now.addingTimeInterval(120), calendar: calendar, locale: enUS, timeZone: utc)
        XCTAssertTrue(third.isEmpty)

        // After a new window starts (3 hours later, next 5h window), it can fire again.
        let later = now.addingTimeInterval(3 * 3600)
        let nextWindow = atRiskRow(.claude, resetIn: 4 * 3600 + 20 * 60, at: later)
        let fourth = reloaded.alerts(for: [nextWindow], advisor: Advisor(), now: later, calendar: calendar, locale: enUS, timeZone: utc)
        XCTAssertEqual(fourth.count, 1)
    }

    func testDecodesLegacyV163TrackerWithoutDegradedFields() throws {
        let legacyJSON = Data("{\"notified\":{\"claude:five_hour\":1797351600}}".utf8)
        let decoded = try JSONDecoder().decode(RunwayAlertTracker.self, from: legacyJSON)
        XCTAssertEqual(decoded.trackedCount, 1)
        XCTAssertEqual(decoded.degradedTrackedCount, 0)
    }

    func testTracksDistinctWindowsAndProvidersSeparately() {
        var tracker = RunwayAlertTracker()
        let claude5h = atRiskRow(.claude, resetIn: 2 * 3600 + 20 * 60, windowID: "five_hour", label: "5-hour")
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

        // Reset at 15m with ~6.7m runway (> 5m early) fires.
        let atThreshold = atRiskRow(.claude, previousUsed: 90, currentUsed: 96, elapsed: 600, resetIn: 15 * 60)
        XCTAssertEqual(tracker.alerts(for: [atThreshold], advisor: Advisor(), now: now, calendar: calendar, locale: enUS, timeZone: utc).count, 1)
    }

    func testSkipsStaleEmptyOnPaceAndPrepaidRows() {
        var tracker = RunwayAlertTracker()
        let staleQuota = quota(.claude, used: 94, age: 900)
        let stale = Glance(kind: .claude, quota: staleQuota, previous: quota(.claude, used: 88, age: 2100), now: now, maxAge: 600)
        let empty = Glance(kind: .codex, quota: quota(.codex, used: 100), now: now, maxAge: 600)
        let healthy = healthyRow(.gemini, left: 75)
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
        let lowMiniMax = healthyRow(.minimax, left: 10)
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
        XCTAssertEqual(withPrepaid[0].body, "At this pace you have ~20 min left. DeepSeek has $42.10 prepaid.")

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
        XCTAssertEqual(alone[0].body, "At this pace you have ~20 min left.")
    }

    func testTomorrowAndMultiDayResetPhrasesAndPruning() {
        var tracker = RunwayAlertTracker()
        let tomorrowRow = atRiskRow(.claude, resetIn: 18 * 3600 + 20 * 60)
        let tomorrowAlerts = tracker.alerts(for: [tomorrowRow], advisor: Advisor(), now: now, calendar: calendar, locale: enUS, timeZone: utc)
        XCTAssertEqual(tomorrowAlerts.count, 1)
        XCTAssertTrue(tomorrowAlerts[0].title.contains("before tomorrow's "), tomorrowAlerts[0].title)
        XCTAssertTrue(tomorrowAlerts[0].title.contains("18 h"), tomorrowAlerts[0].title)

        let multiDayRow = atRiskRow(.codex, resetIn: 3 * 86400)
        let multiDayAlerts = tracker.alerts(for: [multiDayRow], advisor: Advisor(), now: now, calendar: calendar, locale: enUS, timeZone: utc)
        XCTAssertEqual(multiDayAlerts.count, 1)
        XCTAssertTrue(multiDayAlerts[0].title.contains("3 days before its Fri "), multiDayAlerts[0].title)
        XCTAssertEqual(tracker.trackedCount, 2)

        _ = tracker.alerts(for: [], advisor: Advisor(), now: now.addingTimeInterval(4 * 86400), calendar: calendar, locale: enUS, timeZone: utc)
        XCTAssertEqual(tracker.trackedCount, 0)
    }

    // MARK: - Degraded (Red) alerts

    func testDegradedAlertFiresOnlyForActiveRedProviderAndSuggestsSolidAlternative() {
        var tracker = RunwayAlertTracker()
        let claude = healthyRow(.claude, left: 72, pulse: .red)
        let codex = healthyRow(.codex, left: 88, pulse: .green)
        let gemini = healthyRow(.gemini, left: 75, pulse: .yellow)
        let pulses: [ProviderKind: ModelPulseReading] = [
            .claude: ModelPulseReading(provider: .claude, status: .red, verdict: "Rough day", summary: "Major spike in timeout reports."),
            .codex: ModelPulseReading(provider: .codex, status: .green, verdict: "Looking solid", summary: "Normal."),
            .gemini: ModelPulseReading(provider: .gemini, status: .yellow, verdict: "Mixed reports", summary: "Slow.")
        ]

        // Idle provider does not notify.
        XCTAssertTrue(tracker.degradedAlerts(for: [claude, codex, gemini], pulses: pulses, active: [.gemini], advisor: Advisor(), now: now).isEmpty)

        // Active Red provider fires once with solid alternative.
        let alerts = tracker.degradedAlerts(for: [claude, codex, gemini], pulses: pulses, active: [.claude], advisor: Advisor(), now: now)
        XCTAssertEqual(alerts.count, 1)
        XCTAssertEqual(alerts[0].kind, .degraded)
        XCTAssertEqual(alerts[0].provider, .claude)
        XCTAssertEqual(alerts[0].title, "Claude is having a rough day")
        XCTAssertEqual(alerts[0].body, "Codex looks solid (88% left).")

        // Ongoing Red stays silent, even past 4h cooldown, and stale Red doesn't reset state.
        XCTAssertTrue(tracker.degradedAlerts(for: [claude, codex], pulses: pulses, active: [.claude], advisor: Advisor(), now: now.addingTimeInterval(5 * 3600)).isEmpty)
        let staleRed: [ProviderKind: ModelPulseReading] = [
            .claude: ModelPulseReading(provider: .claude, status: .red, verdict: "Rough day", summary: "Old.", stale: true)
        ]
        XCTAssertTrue(tracker.degradedAlerts(for: [claude, codex], pulses: staleRed, active: [.claude], advisor: Advisor(), now: now.addingTimeInterval(5 * 3600 + 60)).isEmpty)
        XCTAssertTrue(tracker.degradedAlerts(for: [claude, codex], pulses: pulses, active: [.claude], advisor: Advisor(), now: now.addingTimeInterval(5 * 3600 + 120)).isEmpty)
    }

    func testDegradedAlertRespectsRecoveryCooldownPauseAndFallbackSummary() {
        var tracker = RunwayAlertTracker()
        let codex = healthyRow(.codex, left: 60, pulse: .red)
        let redPulses: [ProviderKind: ModelPulseReading] = [
            .codex: ModelPulseReading(provider: .codex, status: .red, verdict: "Rough day", summary: "Widespread code errors.")
        ]
        let greenPulses: [ProviderKind: ModelPulseReading] = [
            .codex: ModelPulseReading(provider: .codex, status: .green, verdict: "Looking solid", summary: "Normal.")
        ]

        // Paused provider does not notify.
        var pausedAdvisor = Advisor()
        pausedAdvisor.paused[.codex] = now.addingTimeInterval(3600)
        XCTAssertTrue(tracker.degradedAlerts(for: [codex], pulses: redPulses, active: [.codex], advisor: pausedAdvisor, now: now).isEmpty)

        // Fires with summary fallback when no alternative exists; labels Codex clearly.
        let first = tracker.degradedAlerts(for: [codex], pulses: redPulses, active: [.codex], advisor: Advisor(), now: now)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first[0].title, "Codex (ChatGPT) is having a rough day")
        XCTAssertEqual(first[0].body, "Widespread code errors.")

        // Recovers to green at +30m, flips back to red at +45m -> suppressed by 4h cooldown.
        _ = tracker.degradedAlerts(for: [codex], pulses: greenPulses, active: [.codex], advisor: Advisor(), now: now.addingTimeInterval(1800))
        XCTAssertTrue(tracker.degradedAlerts(for: [codex], pulses: redPulses, active: [.codex], advisor: Advisor(), now: now.addingTimeInterval(2700)).isEmpty)

        // Recovers again at +4h 10m and flips red at +4h 20m -> new outage fires.
        _ = tracker.degradedAlerts(for: [codex], pulses: greenPulses, active: [.codex], advisor: Advisor(), now: now.addingTimeInterval(4 * 3600 + 600))
        let again = tracker.degradedAlerts(for: [codex], pulses: redPulses, active: [.codex], advisor: Advisor(), now: now.addingTimeInterval(4 * 3600 + 1200))
        XCTAssertEqual(again.count, 1)
    }

    func testGlanceNeedsReconnectFlagsOnlyAuthFailures() {
        let expiredGemini = Glance(
            kind: .gemini,
            quota: quota(.gemini, used: 20).carrying(error: GeminiWebClient.expiredSession + " — showing last reading"),
            now: now,
            maxAge: 600
        )
        XCTAssertTrue(expiredGemini.needsReconnect)

        let expiredClaude = Glance(
            kind: .claude,
            quota: PlanQuota(provider: .claude, planName: nil, windows: [], fetchedAt: now, source: .unavailable,
                             error: "Re-connect: open Claude Code (HTTP 401)"),
            now: now,
            maxAge: 600
        )
        XCTAssertTrue(expiredClaude.needsReconnect)

        let rejectedDeepSeek = Glance(
            kind: .deepseek,
            balance: BalanceReading(total: 0, currency: "USD", granted: 0, toppedUp: 0, isAvailable: false,
                                    fetchedAt: now, error: "Key rejected (HTTP 401)"),
            now: now,
            maxAge: 600
        )
        XCTAssertTrue(rejectedDeepSeek.needsReconnect)

        let rateLimited = Glance(
            kind: .claude,
            quota: quota(.claude, used: 20).carrying(error: "HTTP 429 — showing last reading"),
            now: now,
            maxAge: 600
        )
        XCTAssertFalse(rateLimited.needsReconnect)

        let networkDown = Glance(
            kind: .deepseek,
            balance: BalanceReading(total: 0, currency: "USD", granted: 0, toppedUp: 0, isAvailable: false,
                                    fetchedAt: now, error: "Network unavailable"),
            now: now,
            maxAge: 600
        )
        XCTAssertFalse(networkDown.needsReconnect)
    }
}

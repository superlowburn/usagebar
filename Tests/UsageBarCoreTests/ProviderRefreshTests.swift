import XCTest
@testable import UsageBarCore

final class ProviderRefreshTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1800000000)

    @MainActor
    func testRetryFiresWithoutAWindow() {
        var schedule = ProviderRefresh()
        schedule.record(.claude, error: "HTTP 503", now: Date().addingTimeInterval(-29.9))
        schedule.record(.gemini, error: "HTTP 429", now: Date())
        let pending = schedule
        let fired = expectation(description: "Only Claude retries")
        let timer = pending.schedule {
            XCTAssertEqual(pending.due(at: Date()), [.claude])
            fired.fulfill()
        }
        defer { timer?.invalidate() }
        wait(for: [fired], timeout: 2)
    }

    func testFailedBalanceRetryDoesNotShowZeroOrRefreshTheTimestamp() {
        let good = BalanceReading(total: 42, currency: "USD", granted: 0, toppedUp: 42, isAvailable: true, fetchedAt: now)
        let failure = BalanceReading(total: 0, currency: "USD", granted: 0, toppedUp: 0, isAvailable: false,
                                     fetchedAt: now.addingTimeInterval(30), error: "Network unavailable")
        let cached = failure.preservingLastReading(failure.preservingLastReading(good))
        XCTAssertEqual(cached.fetchedAt, now)
        let row = Glance(kind: .deepseek, balance: cached, now: now, maxAge: 360)
        XCTAssertEqual(row.value, "$42.00")
        XCTAssertTrue(row.stale)
        XCTAssertNil(row.alert)
    }

    func testTransientFailureRetriesOnlyAffectedProviderAndStopsOnSuccess() {
        var schedule = ProviderRefresh()
        schedule.record(.codex, error: "HTTP 0", now: now)
        XCTAssertTrue(schedule.due(at: now.addingTimeInterval(29)).isEmpty)
        let retry = now.addingTimeInterval(30)
        XCTAssertEqual(schedule.due(at: retry), [.codex])
        schedule.record(.codex, error: "HTTP 503", now: retry)
        XCTAssertEqual(schedule.next, retry.addingTimeInterval(120))
        schedule.record(.codex, error: nil, now: retry.addingTimeInterval(120))
        XCTAssertNil(schedule.next)
    }

    func testBoundedRetriesAndNoLoginLoops() {
        var schedule = ProviderRefresh()
        for seconds in [0.0, 30, 150] {
            schedule.record(.deepseek, error: "Network unavailable", now: now.addingTimeInterval(seconds))
        }
        XCTAssertNil(schedule.next)
        schedule.record(.gemini, error: "Gemini session expired", now: now)
        schedule.record(.claude, error: "HTTP 401", now: now)
        XCTAssertNil(schedule.next)
    }

    func testSavedGeminiSessionRenewsBeforeWeeklyResetAndRecovers() {
        var schedule = ProviderRefresh()
        let reset = now.addingTimeInterval(86400)
        schedule.record(.gemini, error: nil, reset: reset, now: now, maintainSession: true)
        XCTAssertEqual(schedule.next, now.addingTimeInterval(480))
        XCTAssertNil(schedule.retryDate(.gemini))
        for seconds in [0.0, 30] {
            schedule.record(.gemini, error: GeminiWebClient.expiredSession, now: now.addingTimeInterval(seconds), maintainSession: true)
            XCTAssertEqual(schedule.retryDate(.gemini), now.addingTimeInterval(seconds == 0 ? 30 : 150))
        }
        schedule.record(.gemini, error: nil, reset: now.addingTimeInterval(200), now: now.addingTimeInterval(150), maintainSession: true)
        XCTAssertNil(schedule.retryDate(.gemini))
        XCTAssertEqual(schedule.next, now.addingTimeInterval(205))
    }

    func testGeminiRecoveryStopsAndRespectsRateLimits() {
        var schedule = ProviderRefresh()
        for seconds in [0.0, 30, 150] {
            schedule.record(.gemini, error: GeminiWebClient.expiredSession, now: now.addingTimeInterval(seconds), maintainSession: true)
        }
        XCTAssertNil(schedule.next)
        schedule.record(.gemini, error: "HTTP 429", now: now, maintainSession: true)
        XCTAssertEqual(schedule.next, now.addingTimeInterval(900))
    }

    func testRateLimitAndResetWakeWithoutAnOpenMenu() {
        var schedule = ProviderRefresh()
        schedule.record(.minimax, error: "HTTP 429", now: now)
        schedule.record(.claude, error: nil, reset: now.addingTimeInterval(60), now: now)
        XCTAssertEqual(schedule.next, now.addingTimeInterval(65))
        XCTAssertTrue(schedule.rateLimited(.minimax, at: now.addingTimeInterval(899)))
        XCTAssertFalse(schedule.rateLimited(.minimax, at: now.addingTimeInterval(900)))
        XCTAssertEqual(schedule.due(at: now.addingTimeInterval(900)), [.minimax, .claude])
    }
}

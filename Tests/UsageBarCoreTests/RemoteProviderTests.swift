import XCTest
@testable import UsageBarCore

final class RemoteProviderTests: XCTestCase {
    private func json(_ string: String) -> Data { Data(string.utf8) }

    private func response(_ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: "https://example.com")!, statusCode: status, httpVersion: nil, headerFields: nil)!
    }

    // MARK: MiniMax

    func testMiniMaxParsesBothWindowsWithRemainingCounts() {
        let data = json("""
        {"base_resp":{"status_code":0,"status_msg":"success"},
         "plan":"M Plan",
         "current_interval_usage_count":1200,"current_interval_total_count":1500,
         "current_interval_end_time":1796887680000,
         "current_weekly_usage_count":5000,"current_weekly_total_count":20000,
         "current_weekly_end_time":1796887680000}
        """)
        let parsed = MiniMaxParsing.parse(data)
        XCTAssertNil(parsed.error)
        XCTAssertEqual(parsed.windows.count, 2)
        XCTAssertEqual(parsed.windows[0].label, "5-hour")
        XCTAssertEqual(parsed.windows[0].leftPercent, 80, accuracy: 0.001)
        XCTAssertEqual(parsed.windows[0].remaining, 1200)
        XCTAssertEqual(parsed.windows[0].limit, 1500)
        XCTAssertEqual(parsed.windows[1].label, "Weekly")
        XCTAssertEqual(parsed.windows[1].leftPercent, 25, accuracy: 0.001)
        XCTAssertNotNil(parsed.windows[1].resetsAt)
    }

    func testMiniMaxWeeklyOnlyPlanHasNoFiveHourWindow() {
        let data = json("""
        {"current_weekly_usage_count":250,"current_weekly_total_count":1000,
         "current_weekly_end_time":1796887680000}
        """)
        let parsed = MiniMaxParsing.parse(data)
        XCTAssertEqual(parsed.windows.count, 1)
        XCTAssertEqual(parsed.windows[0].label, "Weekly")
        XCTAssertEqual(parsed.windows[0].leftPercent, 25, accuracy: 0.001)
    }

    func testMiniMaxApiErrorIsReported() {
        let data = json("""
        {"base_resp":{"status_code":1004,"status_msg":"invalid api key"}}
        """)
        let parsed = MiniMaxParsing.parse(data)
        XCTAssertTrue(parsed.windows.isEmpty)
        XCTAssertEqual(parsed.error, "MiniMax API error 1004: invalid api key")
    }

    func testMiniMaxUnknownShapeAndGarbage() {
        XCTAssertNotNil(MiniMaxParsing.parse(json("<html>oops</html>")).error)
        let unknown = MiniMaxParsing.parse(json("{\"foo\":1,\"bar\":2}"))
        XCTAssertTrue(unknown.windows.isEmpty)
        XCTAssertTrue(unknown.error?.hasPrefix("Response shape not recognised") ?? false)
    }

    func testMiniMaxMissingKeyState() async {
        let quota = await MiniMaxClient.fetch(key: nil) { _ in (Data(), nil) }
        XCTAssertEqual(quota.error, "Add key in Settings")
        XCTAssertTrue(quota.windows.isEmpty)
    }

    func testMiniMaxRejectedKeyState() async {
        let quota = await MiniMaxClient.fetch(key: "dummy") { _ in (Data(), self.response(401)) }
        XCTAssertEqual(quota.error, "Key rejected (HTTP 401) — M Plan key required")
    }

    func testMiniMaxFallsBackToCodingPlanRoute() async {
        let quota = await MiniMaxClient.fetch(key: "dummy") { request in
            if request.url?.path.contains("token_plan") == true {
                return (Data(), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
            }
            return (self.json("{\"current_weekly_usage_count\":900,\"current_weekly_total_count\":1000}"),
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        XCTAssertEqual(quota.windows.count, 1)
        XCTAssertEqual(quota.windows[0].leftPercent, 90, accuracy: 0.001)
        XCTAssertEqual(quota.source, .live)
    }

    func testMiniMaxNetworkDownState() async {
        let quota = await MiniMaxClient.fetch(key: "dummy") { _ in (Data(), nil) }
        XCTAssertEqual(quota.error, "Network unavailable")
    }

    func testMiniMaxMalformedSuccessBody() async {
        let quota = await MiniMaxClient.fetch(key: "dummy") { _ in (self.json("not json"), self.response(200)) }
        XCTAssertEqual(quota.error, "Response was not JSON")
    }

    // MARK: DeepSeek

    func testDeepSeekBalanceParsing() {
        let reading = DeepSeekClient.parse(json("""
        {"is_available":true,"balance_infos":[{"currency":"USD","total_balance":"12.34",
         "granted_balance":"2.00","topped_up_balance":"10.34"}]}
        """))
        XCTAssertNil(reading.error)
        XCTAssertEqual(reading.total, 12.34, accuracy: 0.0001)
        XCTAssertEqual(reading.currency, "USD")
        XCTAssertEqual(reading.granted, 2.0, accuracy: 0.0001)
        XCTAssertEqual(reading.toppedUp, 10.34, accuracy: 0.0001)
        XCTAssertEqual(reading.symbol, "$")
    }

    func testDeepSeekUnavailableAndBadShapes() {
        let unavailable = DeepSeekClient.parse(json("{\"is_available\":false,\"balance_infos\":[]}"))
        XCTAssertNotNil(unavailable.error)
        XCTAssertFalse(unavailable.isAvailable)

        let missing = DeepSeekClient.parse(json("{\"is_available\":true}"))
        XCTAssertEqual(missing.error, "No balance_infos in response")
    }

    func testDeepSeekFailurePaths() async {
        let noKey = await DeepSeekClient.fetch(key: nil)
        XCTAssertNil(noKey)

        let rejected = await DeepSeekClient.fetch(key: "dummy") { _ in (Data(), self.response(401)) }
        XCTAssertEqual(rejected?.error, "Key rejected (HTTP 401)")

        let offline = await DeepSeekClient.fetch(key: "dummy") { _ in (Data(), nil) }
        XCTAssertEqual(offline?.error, "Network unavailable")
    }

    func testBalanceHistoryBurnRate() {
        var history = BalanceHistory(entries: [])
        let calendar = Calendar(identifier: .gregorian)
        let day1 = ISOClock.date(from: "2026-12-01T12:00:00Z")!
        let day4 = ISOClock.date(from: "2026-12-04T12:00:00Z")!
        history.record(BalanceReading(total: 10, currency: "USD", granted: 0, toppedUp: 10, isAvailable: true, fetchedAt: day1), now: day1)
        history.record(BalanceReading(total: 7, currency: "USD", granted: 0, toppedUp: 7, isAvailable: true, fetchedAt: day4), now: day4)
        let burn = history.burn(last7Days: day4, calendar: calendar)
        XCTAssertNotNil(burn)
        XCTAssertEqual(burn!.perDay, 1.0, accuracy: 0.0001)
        XCTAssertEqual(burn!.daysLeft ?? 0, 7.0, accuracy: 0.0001)
        XCTAssertEqual(burn!.windowDays, 3)
    }

    func testBalanceHistoryBurnIgnoresMidWeekTopUp() {
        var history = BalanceHistory(entries: [])
        let calendar = Calendar(identifier: .gregorian)
        let day1 = ISOClock.date(from: "2026-12-01T12:00:00Z")!
        let day2 = ISOClock.date(from: "2026-12-02T12:00:00Z")!
        let day3 = ISOClock.date(from: "2026-12-03T12:00:00Z")!
        let day4 = ISOClock.date(from: "2026-12-04T12:00:00Z")!

        // Spend 2, then a top-up (+12), then spend 5: the top-up must not hide the burn.
        history.record(BalanceReading(total: 10, currency: "USD", granted: 0, toppedUp: 10, isAvailable: true, fetchedAt: day1), now: day1)
        history.record(BalanceReading(total: 8, currency: "USD", granted: 0, toppedUp: 8, isAvailable: true, fetchedAt: day2), now: day2)
        history.record(BalanceReading(total: 20, currency: "USD", granted: 0, toppedUp: 20, isAvailable: true, fetchedAt: day3), now: day3)
        history.record(BalanceReading(total: 15, currency: "USD", granted: 0, toppedUp: 15, isAvailable: true, fetchedAt: day4), now: day4)

        let burn = history.burn(last7Days: day4, calendar: calendar)
        XCTAssertNotNil(burn)
        XCTAssertEqual(burn!.perDay, 7.0 / 3.0, accuracy: 0.0001)
        XCTAssertEqual(burn!.windowDays, 3)
    }

    func testBalanceHistoryDropsUnchangedAndErroredReadings() {
        var history = BalanceHistory(entries: [])
        let day = Date()
        history.record(BalanceReading(total: 5, currency: "USD", granted: 0, toppedUp: 5, isAvailable: false, fetchedAt: day, error: "Key rejected (HTTP 401)"), now: day)
        XCTAssertTrue(history.entries.isEmpty)
    }
}

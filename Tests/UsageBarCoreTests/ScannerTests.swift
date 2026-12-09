import XCTest
@testable import UsageBarCore

final class ScannerTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("usagebar-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("claude"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("codex"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func claudeLine(id: String, input: Int, output: Int, timestamp: String = "2026-12-04T15:00:00.000Z") -> String {
        """
        {"type":"assistant","timestamp":"\(timestamp)","apiBlockIndex":0,\
        "message":{"id":"\(id)","model":"claude-opus-5-5","usage":{"input_tokens":\(input),\
        "output_tokens":\(output),"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}\n
        """
    }

    private func append(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    private func paths() -> ScanPaths {
        ScanPaths(
            claudeRoot: root.appendingPathComponent("claude"),
            codexRoot: root.appendingPathComponent("codex")
        )
    }

    func testIncrementalScanCountsAppendedRecordsOnce() throws {
        let file = root.appendingPathComponent("claude/session-a.jsonl")
        try Data(claudeLine(id: "m1", input: 100, output: 10).utf8).write(to: file)

        let first = Scanner.scan(paths: paths(), previous: nil)
        XCTAssertTrue(first.didFullScan)
        XCTAssertEqual(first.providers[.claude]?.buckets.values.reduce(0) { $0 + $1.input }, 100)

        try append(claudeLine(id: "m2", input: 50, output: 5), to: file)
        let second = Scanner.scan(paths: paths(), previous: first.cache)
        XCTAssertFalse(second.didFullScan)
        let inputs = second.providers[.claude]?.buckets.values.reduce(0) { $0 + $1.input }
        XCTAssertEqual(inputs, 150)

        let third = Scanner.scan(paths: paths(), previous: second.cache)
        XCTAssertEqual(third.providers[.claude]?.buckets.values.reduce(0) { $0 + $1.input }, 150)
    }

    func testPartialTrailingLineIsReadAfterItCompletes() throws {
        let file = root.appendingPathComponent("claude/session-b.jsonl")
        let full = claudeLine(id: "m1", input: 40, output: 4)
        let cut = full.index(full.startIndex, offsetBy: full.count / 2)
        try Data(full[..<cut].utf8).write(to: file)

        let first = Scanner.scan(paths: paths(), previous: nil)
        XCTAssertEqual(first.providers[.claude]?.buckets.count ?? 0, 0)

        try append(String(full[cut...]), to: file)
        let second = Scanner.scan(paths: paths(), previous: first.cache)
        XCTAssertEqual(second.providers[.claude]?.buckets.values.reduce(0) { $0 + $1.input }, 40)
    }

    func testDuplicateMessageAcrossFilesCountsOnce() throws {
        let a = root.appendingPathComponent("claude/agent-a.jsonl")
        let b = root.appendingPathComponent("claude/agent-b.jsonl")
        try Data(claudeLine(id: "shared", input: 7, output: 3).utf8).write(to: a)
        try Data(claudeLine(id: "shared", input: 7, output: 3).utf8).write(to: b)

        let report = Scanner.scan(paths: paths(), previous: nil)
        XCTAssertEqual(report.providers[.claude]?.buckets.values.reduce(0) { $0 + $1.input }, 7)
    }

    func testCodexRolloutUsesPerTurnDeltaAndContextModel() throws {
        let file = root.appendingPathComponent("codex/rollout-2026-12-04T15-00-00.jsonl")
        let lines = """
        {"timestamp":"2026-12-04T15:00:00.000Z","type":"turn_context","payload":{"model":"gpt-6.1-sol"}}
        {"timestamp":"2026-12-04T15:00:05.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":150},"last_token_usage":{"input_tokens":100,"cached_input_tokens":20,"output_tokens":5,"cache_write_input_tokens":0,"total_tokens":125}},"rate_limits":{"primary":{"used_percent":39,"window_minutes":10080,"resets_at":1796887680},"plan_type":"pro"}}}
        {"timestamp":"2026-12-04T15:01:05.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":250},"last_token_usage":{"input_tokens":80,"cached_input_tokens":0,"output_tokens":5,"cache_write_input_tokens":10,"total_tokens":95}}}}

        """
        try Data(lines.utf8).write(to: file)

        let report = Scanner.scan(paths: paths(), previous: nil)
        let activity = try XCTUnwrap(report.providers[.codex])
        let buckets = activity.buckets
        XCTAssertEqual(buckets.count, 1)
        let key = try XCTUnwrap(buckets.keys.first)
        XCTAssertEqual(key.model, "gpt-6.1-sol")
        XCTAssertEqual(buckets[key]?.input, 180)
        XCTAssertEqual(buckets[key]?.cacheRead, 20)
        XCTAssertEqual(buckets[key]?.cacheWrite, 10)
        XCTAssertEqual(buckets[key]?.output, 10)
        XCTAssertEqual(report.cache.codexQuota?.usedPercent, 39)
    }

    func testRewrittenFileTriggersFullRescan() throws {
        let file = root.appendingPathComponent("claude/session-c.jsonl")
        try Data(claudeLine(id: "m1", input: 100, output: 10).utf8).write(to: file)
        let first = Scanner.scan(paths: paths(), previous: nil)

        try Data(claudeLine(id: "m9", input: 5, output: 1).utf8).write(to: file)
        let second = Scanner.scan(paths: paths(), previous: first.cache)
        XCTAssertTrue(second.didFullScan)
        XCTAssertEqual(second.providers[.claude]?.buckets.values.reduce(0) { $0 + $1.input }, 5)
    }

    func testNewSessionFileDoesNotTriggerFullScan() throws {
        let fileA = root.appendingPathComponent("claude/session-a.jsonl")
        try Data(claudeLine(id: "m1", input: 100, output: 10).utf8).write(to: fileA)

        let first = Scanner.scan(paths: paths(), previous: nil)
        XCTAssertTrue(first.didFullScan)
        XCTAssertEqual(first.providers[.claude]?.buckets.values.reduce(0) { $0 + $1.input }, 100)

        let fileB = root.appendingPathComponent("claude/session-b.jsonl")
        try Data(claudeLine(id: "m2", input: 50, output: 5).utf8).write(to: fileB)

        let second = Scanner.scan(paths: paths(), previous: first.cache)
        XCTAssertFalse(second.didFullScan)
        let inputs = second.providers[.claude]?.buckets.values.reduce(0) { $0 + $1.input }
        XCTAssertEqual(inputs, 150)
        XCTAssertEqual(second.cache.files.count, 2)
    }

    func testEmptySourceIsIdleNotZero() throws {
        let report = Scanner.scan(paths: paths(), previous: nil)
        let totals = Aggregator.totals(
            for: .claude,
            activity: report.providers[.claude],
            pricing: .empty,
            period: .today
        )
        XCTAssertEqual(totals.availability, .idle)
        XCTAssertFalse(totals.hasActivity)
    }
}

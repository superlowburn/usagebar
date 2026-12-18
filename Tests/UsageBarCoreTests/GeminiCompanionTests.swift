import XCTest
@testable import UsageBarCore

final class GeminiCompanionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1800000000)

    private func read(_ frame: Data) throws -> PlanQuota {
        let pipe = Pipe()
        try pipe.fileHandleForWriting.write(contentsOf: frame)
        try pipe.fileHandleForWriting.close()
        return try GeminiCompanion.readMessage(input: pipe.fileHandleForReading, now: now)
    }

    func testNativeMessageMapsOnlyQuotaAndExpiresWithoutChrome() throws {
        let message = Data(#"{"windows":[{"hours":168,"remaining":0.46,"reset":1800086400},{"hours":5,"remaining":0,"reset":1800001800}],"other":"ignored"}"#.utf8)
        let frame = withUnsafeBytes(of: UInt32(message.count).littleEndian) { Data($0) } + message
        let quota = try read(frame)
        XCTAssertEqual(quota.provider, .gemini)
        XCTAssertEqual(quota.windows.map(\.label), ["5-hour", "Weekly"])
        XCTAssertEqual(quota.windows.map(\.leftPercent), [0, 46])
        XCTAssertEqual(quota.windows.first?.resetsAt, now.addingTimeInterval(1800))
        XCTAssertTrue(quota.isCurrent(now: now, maxAge: 360))
        XCTAssertFalse(quota.isCurrent(now: now.addingTimeInterval(361), maxAge: 360))
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(quota), as: UTF8.self).contains("ignored"))
    }

    func testRejectsInvalidAndTruncatedMessages() {
        for frame in [Data(), Data([0, 0, 0, 0]), Data([1, 4, 0, 0]), Data([5, 0, 0, 0, 1])] {
            XCTAssertThrowsError(try read(frame))
        }
        for windows in [
            "[]",
            #"[{"hours":1,"remaining":0.2}]"#,
            #"[{"hours":5,"remaining":1.5}]"#,
            #"[{"hours":5,"remaining":-0.1}]"#,
            #"[{"hours":5,"remaining":0.3,"reset":1799999999}]"#,
            #"[{"hours":5,"remaining":0.3},{"hours":5,"remaining":0.7}]"#
        ] {
            let data = Data(#"{"windows":\#(windows)}"#.utf8)
            XCTAssertNil(GeminiCompanion.decode(data, now: now))
        }
    }
}

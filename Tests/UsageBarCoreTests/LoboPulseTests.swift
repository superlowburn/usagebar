import XCTest
@testable import UsageBarCore

final class LoboPulseTests: XCTestCase {
    func testDecodesAllFourModels() throws {
        let json = """
        {
          "models": [
            { "id": "claude", "status": "red", "verdict": "Rough day", "summary": "Spike in nerf complaints.", "crowdVotes1h": 12, "baselineRatio": 2.4 },
            { "id": "chatgpt", "status": "yellow", "verdict": "Hit or miss", "summary": "Mixed vibes.", "crowdVotes1h": 3 },
            { "id": "gemini", "status": "green", "verdict": "Looking solid", "summary": "Quiet day." },
            { "id": "deepseek", "status": "green", "verdict": "Cooking", "summary": "All good." }
          ]
        }
        """.data(using: .utf8)!

        let pulses = try LoboPulseClient.decode(json)
        XCTAssertEqual(pulses.count, 4)
        XCTAssertEqual(pulses[.claude]?.status, .red)
        XCTAssertEqual(pulses[.claude]?.crowdVotes1h, 12)
        XCTAssertEqual(pulses[.claude]?.baselineRatio, 2.4)
        XCTAssertEqual(pulses[.codex]?.status, .yellow)
        XCTAssertEqual(pulses[.gemini]?.status, .green)
        XCTAssertEqual(pulses[.deepseek]?.status, .green)
        XCTAssertTrue(pulses[.claude]?.tooltip.contains("2.4× normal") == true)
        XCTAssertTrue(pulses[.claude]?.tooltip.contains("12 felt this (1h)") == true)
    }

    func testModelPulseReadingCodableRoundTrip() throws {
        let reading = ModelPulseReading(
            provider: .claude,
            status: .red,
            verdict: "Rough day",
            summary: "Spike in nerf complaints.",
            crowdVotes1h: 12,
            baselineRatio: 2.4
        )
        let readings: [ProviderKind: ModelPulseReading] = [.claude: reading, .codex: reading]
        let data = try JSONEncoder().encode(readings)
        let decoded = try JSONDecoder().decode([ProviderKind: ModelPulseReading].self, from: data)
        XCTAssertEqual(decoded[.claude], reading)
        XCTAssertEqual(decoded[.codex], reading)
    }
}

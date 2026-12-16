import XCTest
@testable import UsageBarCore

final class CredentialsFallbackTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UsageBarCredentialsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    func testDefaultCredentialsFileURLPointsToClaudeDotCredentials() {
        let url = ClaudeAuth.defaultCredentialsFileURL
        XCTAssertEqual(url.lastPathComponent, ".credentials.json")
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, ".claude")
    }

    func testParseCredentialsExtractsFieldsAndMillisecondsExpiry() throws {
        let json = """
        {
          "claudeAiOauth": {
            "accessToken": "tok-a",
            "refreshToken": "tok-r",
            "expiresAt": 1800000000000,
            "subscriptionType": "max",
            "rateLimitTier": "default_claude_max_5x"
          },
          "organizationUuid": "org-preserve-me"
        }
        """
        let parsed = try XCTUnwrap(ClaudeAuth.parseCredentials(Data(json.utf8)))
        XCTAssertEqual(parsed.credentials.accessToken, "tok-a")
        XCTAssertEqual(parsed.credentials.refreshToken, "tok-r")
        XCTAssertEqual(parsed.credentials.expiresAt?.timeIntervalSince1970 ?? 0, 1_800_000_000, accuracy: 0.001)
        XCTAssertEqual(parsed.credentials.subscriptionType, "max")
        XCTAssertEqual(parsed.credentials.rateLimitTier, "default_claude_max_5x")
        XCTAssertEqual(parsed.raw["organizationUuid"] as? String, "org-preserve-me")
    }

    func testParseCredentialsHandlesDoubleExpiryAndRejectsInvalidPayloads() {
        let doubleExpiryJSON = """
        {"claudeAiOauth":{"accessToken":"tok-1","expiresAt":1800000000500.0}}
        """
        let parsed = ClaudeAuth.parseCredentials(Data(doubleExpiryJSON.utf8))
        XCTAssertEqual(parsed?.credentials.accessToken, "tok-1")
        XCTAssertNil(parsed?.credentials.refreshToken)
        XCTAssertEqual(parsed?.credentials.expiresAt?.timeIntervalSince1970 ?? 0, 1_800_000_000.5, accuracy: 0.001)

        XCTAssertNil(ClaudeAuth.parseCredentials(Data("not json".utf8)))
        XCTAssertNil(ClaudeAuth.parseCredentials(Data("{}".utf8)))
        XCTAssertNil(ClaudeAuth.parseCredentials(Data("{\"claudeAiOauth\":{\"accessToken\":\"\"}}".utf8)))
    }

    func testLoadFromFileReadsTempFileAndReturnsMissingAsNil() throws {
        let missingURL = tempDir.appendingPathComponent("missing.json")
        XCTAssertNil(ClaudeAuth.loadFromFile(missingURL))

        let fileURL = tempDir.appendingPathComponent(".credentials.json")
        let json = """
        {
          "claudeAiOauth": {
            "accessToken": "file-a1",
            "refreshToken": "file-r1",
            "expiresAt": 1800001234000,
            "subscriptionType": "pro"
          }
        }
        """
        try Data(json.utf8).write(to: fileURL)

        let loaded = try XCTUnwrap(ClaudeAuth.loadFromFile(fileURL))
        XCTAssertEqual(loaded.storage, .file(fileURL))
        XCTAssertEqual(loaded.credentials.accessToken, "file-a1")
        XCTAssertEqual(loaded.credentials.refreshToken, "file-r1")
        XCTAssertEqual(loaded.credentials.expiresAt?.timeIntervalSince1970 ?? 0, 1_800_001_234, accuracy: 0.001)
        XCTAssertEqual(loaded.credentials.subscriptionType, "pro")
    }

    func testSaveToFileAndTokenRefreshRoundTrip() throws {
        let fileURL = tempDir.appendingPathComponent("nested/.credentials.json")
        let initial: [String: Any] = [
            "claudeAiOauth": [
                "accessToken": "old-access",
                "refreshToken": "old-refresh",
                "expiresAt": 1_700_000_000_000,
                "subscriptionType": "max",
                "rateLimitTier": "default_claude_max_20x"
            ],
            "customMeta": "keep-intact"
        ]

        XCTAssertTrue(ClaudeAuth.save(initial, to: .file(fileURL)))
        let loaded = try XCTUnwrap(ClaudeAuth.loadFromFile(fileURL))
        XCTAssertEqual(loaded.storage, .file(fileURL))
        XCTAssertEqual(loaded.credentials.accessToken, "old-access")
        XCTAssertEqual(loaded.credentials.refreshToken, "old-refresh")
        XCTAssertEqual(loaded.credentials.expiresAt?.timeIntervalSince1970 ?? 0, 1_700_000_000, accuracy: 0.001)

        let beforeRefresh = Date()
        let refreshed = ClaudeAuth.withRefreshedTokens(
            raw: loaded.raw,
            accessToken: "new-access",
            refreshToken: "new-refresh",
            expiresIn: 3600
        )
        let afterRefresh = Date()

        XCTAssertTrue(ClaudeAuth.save(refreshed, to: loaded.storage))
        let reloaded = try XCTUnwrap(ClaudeAuth.loadFromFile(fileURL))
        XCTAssertEqual(reloaded.storage, .file(fileURL))
        XCTAssertEqual(reloaded.credentials.accessToken, "new-access")
        XCTAssertEqual(reloaded.credentials.refreshToken, "new-refresh")
        XCTAssertEqual(reloaded.credentials.subscriptionType, "max")
        XCTAssertEqual(reloaded.credentials.rateLimitTier, "default_claude_max_20x")
        XCTAssertEqual(reloaded.raw["customMeta"] as? String, "keep-intact")

        let newExpiry = try XCTUnwrap(reloaded.credentials.expiresAt)
        XCTAssertGreaterThanOrEqual(newExpiry.timeIntervalSince1970, beforeRefresh.addingTimeInterval(3595).timeIntervalSince1970)
        XCTAssertLessThanOrEqual(newExpiry.timeIntervalSince1970, afterRefresh.addingTimeInterval(3605).timeIntervalSince1970)
    }
}

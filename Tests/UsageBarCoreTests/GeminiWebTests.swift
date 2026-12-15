import CommonCrypto
import CryptoKit
import Foundation
import SQLite3
import XCTest
@testable import UsageBarCore

final class GeminiWebTests: XCTestCase {
    func testUsageWindowsAndResetTimes() throws {
        let body = #"""
        )]}'
        [{"data":{"viewer":{"rpcs":{"getUsageInfo":{"pools":[
            {"poolType":"GXU_WEEKLY","percentageUsed":0,
             "gxu":{"windowRefreshesAt":"2026-12-08T04:43:53.558Z"}},
            {"poolType":"GXU_FIVE_HOURLY","percentageUsed":0.24,
             "gxu":{"windowRefreshesAt":"2026-12-05T05:43:53.558Z"}}
        ]}}}},"errors":[{"message":"Upgrade banner unavailable"}]}]
        """#
        let quota = GeminiWebClient.parse(Data(body.utf8))
        XCTAssertEqual(quota.provider, .gemini)
        XCTAssertEqual(quota.source, .live)
        XCTAssertEqual(quota.windows.map(\.label), ["5-hour", "Weekly"])
        XCTAssertEqual(quota.windows.map(\.leftPercent), [76, 100])
        XCTAssertEqual(quota.windows.first?.resetsAt, ISOClock.date(from: "2026-12-05T05:43:53.558Z"))
        XCTAssertEqual(QuotaSummary.menuBarText(claude: nil, codex: nil, gemini: quota), "G 5h 76%")
    }

    func testMissingWindowAndSignedOutResponse() {
        let partial = #"[{"data":{"viewer":{"rpcs":{"getUsageInfo":{"pools":[{"poolType":"GXU_WEEKLY","percentageUsed":0.5}]}}}}}]"#
        XCTAssertEqual(GeminiWebClient.parse(Data(partial.utf8)).windows.map(\.label), ["Weekly"])
        let signedOut = #"[{"data":{"viewer":null}}]"#
        let quota = GeminiWebClient.parse(Data(signedOut.utf8))
        XCTAssertTrue(quota.windows.isEmpty)
        XCTAssertEqual(quota.error, GeminiWebClient.expiredSession)
        XCTAssertTrue(GeminiWebClient.parse(Data("[]".utf8)).windows.isEmpty)
    }

    func testHTTP200WithGeminiPermissionErrorPromptsReconnect() {
        let body = #"""
        )]}'
        [{"data":{"viewer":{"rpcs":{"getUsageInfo":null}}},"errors":[
            {"path":["viewer","rpcs","getUsageInfo"],"extensions":{"status":{"code":7}}}
        ]}]
        """#
        XCTAssertEqual(GeminiWebClient.parse(Data(body.utf8)).error, GeminiWebClient.expiredSession)
    }

    func testKeepsOnlyGeminiSessionCookies() {
        XCTAssertEqual(
            GeminiWebClient.sessionCookies(from: "Cookie: NID=unused; __Secure-1PSID=fake; __Secure-1PSIDTS=fake-ts"),
            "__Secure-1PSID=fake; __Secure-1PSIDTS=fake-ts"
        )
        XCTAssertNil(GeminiWebClient.sessionCookies(from: "NID=unused"))
        XCTAssertNil(GeminiWebClient.sessionCookies(from: "__Secure-1PSID=fake\ninvalid"))
    }

    func testExtractsCookiesFromCopiedGeminiRequest() {
        let request = #"""
        curl 'https://gemini.google.com/_/BardChatUi/data/batchexecute?rpcids=fake' \
          -H 'content-type: application/x-www-form-urlencoded' \
          -b 'NID=unused; __Secure-1PSID=fake; __Secure-1PSIDTS=fake-ts' \
          --data-raw 'ignored'
        """#
        XCTAssertEqual(
            GeminiWebClient.sessionCookies(from: request),
            "__Secure-1PSID=fake; __Secure-1PSIDTS=fake-ts"
        )
        XCTAssertNil(GeminiWebClient.sessionCookies(from: request.replacingOccurrences(of: "gemini.google.com", with: "other.example")))
    }

    func testDecryptsChromeV10CookieWithAndWithoutHostHash() throws {
        let password = "chrome-test-safe-storage-secret"
        let key = try XCTUnwrap(ChromeGeminiImporter.deriveAESKey(fromPassword: password))
        let hostKey = ".google.com"
        let cookieValue = "g.a000test-session-token"

        // DB schema >= 24: SHA256(host_key) + cookieValue
        var v24Plain = Data(SHA256.hash(data: Data(hostKey.utf8)))
        v24Plain.append(Data(cookieValue.utf8))
        let v24Encrypted = try encryptChromeV10(v24Plain, key: key)
        XCTAssertEqual(
            ChromeGeminiImporter.decryptCookieValue(v24Encrypted, hostKey: hostKey, key: key),
            cookieValue
        )

        // Legacy DB schema < 24: raw cookieValue
        let legacyEncrypted = try encryptChromeV10(Data(cookieValue.utf8), key: key)
        XCTAssertEqual(
            ChromeGeminiImporter.decryptCookieValue(legacyEncrypted, hostKey: hostKey, key: key),
            cookieValue
        )
    }

    func testImportsWorkingGeminiProfileFromChromeFixtures() async throws {
        let fm = FileManager.default
        let chromeRoot = fm.temporaryDirectory.appendingPathComponent("usagebar-chrome-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: chromeRoot) }

        let password = "chrome-test-safe-storage-secret"
        let key = try XCTUnwrap(ChromeGeminiImporter.deriveAESKey(fromPassword: password))

        // Default profile: older expired session
        let defaultDir = chromeRoot.appendingPathComponent("Default", isDirectory: true)
        try fm.createDirectory(at: defaultDir, withIntermediateDirectories: true)
        try writeCookieDB(
            at: defaultDir.appendingPathComponent("Cookies"),
            rows: [
                (".google.com", "__Secure-1PSID", try encryptChromeV10(prefixed(".google.com", "expired-psid"), key: key), 100),
                (".google.com", "__Secure-1PSIDTS", try encryptChromeV10(prefixed(".google.com", "expired-ts"), key: key), 100)
            ]
        )

        // Profile 1: active Gemini session inside Network/Cookies
        let profile1Network = chromeRoot.appendingPathComponent("Profile 1/Network", isDirectory: true)
        try fm.createDirectory(at: profile1Network, withIntermediateDirectories: true)
        try writeCookieDB(
            at: profile1Network.appendingPathComponent("Cookies"),
            rows: [
                (".google.com", "__Secure-1PSID", try encryptChromeV10(prefixed(".google.com", "live-psid"), key: key), 200),
                (".google.com", "__Secure-1PSIDTS", try encryptChromeV10(prefixed(".google.com", "live-ts"), key: key), 200)
            ]
        )

        let liveQuota = PlanQuota(
            provider: .gemini,
            planName: nil,
            windows: [QuotaWindow(id: "GXU_FIVE_HOURLY", label: "5-hour", usedPercent: 10, windowSeconds: 18000, resetsAt: nil)],
            source: .live
        )

        let result = await ChromeGeminiImporter.importFromChrome(
            chromeDirectory: chromeRoot,
            keyProvider: { .success(password) },
            verify: { header in
                if header == "__Secure-1PSID=live-psid; __Secure-1PSIDTS=live-ts" {
                    return liveQuota
                }
                return PlanQuota(provider: .gemini, planName: nil, windows: [], source: .unavailable, error: GeminiWebClient.expiredSession)
            }
        )

        switch result {
        case .success(let imported):
            XCTAssertEqual(imported.profileName, "Profile 1")
            XCTAssertEqual(imported.cookies, "__Secure-1PSID=live-psid; __Secure-1PSIDTS=live-ts")
            XCTAssertEqual(imported.quota.windows.count, 1)
        case .failure(let error):
            XCTFail("Expected Chrome import to succeed, got \(error)")
        }
    }

    func testAutoRotatesExpiredGeminiCookieAndPersistsUpdatedSession() async {
        let initial = "__Secure-1PSID=psid-1; __Secure-1PSIDTS=stale-ts"
        let rotated = "__Secure-1PSID=psid-1; __Secure-1PSIDTS=fresh-ts"
        let liveQuota = PlanQuota(
            provider: .gemini,
            planName: nil,
            windows: [QuotaWindow(id: "GXU_FIVE_HOURLY", label: "5-hour", usedPercent: 15, windowSeconds: 18000, resetsAt: nil)],
            source: .live
        )

        final class Box: @unchecked Sendable {
            var saved: [String] = []
            var attempts: [String] = []
        }
        let box = Box()

        let result = await GeminiWebClient.fetch(
            cookieHeader: initial,
            onCookiesUpdated: { box.saved.append($0) },
            execute: { cookies in
                box.attempts.append(cookies)
                if cookies == initial {
                    return GeminiWebClient.QueryAttempt(
                        quota: PlanQuota(provider: .gemini, planName: nil, windows: [], source: .unavailable, error: GeminiWebClient.expiredSession),
                        needsRotation: true,
                        updatedCookies: nil
                    )
                }
                return GeminiWebClient.QueryAttempt(quota: liveQuota, needsRotation: false, updatedCookies: nil)
            },
            rotate: { cookies in
                XCTAssertEqual(cookies, initial)
                return rotated
            }
        )

        XCTAssertEqual(result.source, .live)
        XCTAssertEqual(result.windows.map(\.leftPercent), [85])
        XCTAssertEqual(box.attempts, [initial, rotated])
        XCTAssertEqual(box.saved, [rotated])
    }

    func testServerRenewalWorksWhenSeparateRotationFails() async {
        let original = "__Secure-1PSID=test"
        let renewed = original + "; __Secure-1PSIDTS=new"
        let result = await GeminiWebClient.fetch(
            cookieHeader: original,
            onCookiesUpdated: { XCTAssertEqual($0, renewed) },
            execute: { session in
                let expired = session == original
                let windows = expired ? [] : [QuotaWindow(id: "weekly", label: "Weekly", usedPercent: 10, windowSeconds: nil, resetsAt: nil)]
                let quota = PlanQuota(provider: .gemini, planName: nil, windows: windows, source: expired ? .unavailable : .live)
                return GeminiWebClient.QueryAttempt(quota: quota, needsRotation: expired, updatedCookies: expired ? renewed : nil)
            },
            rotate: { _ in nil }
        )
        XCTAssertTrue(result.hasWindows)
    }

    func testRejectedRenewalDoesNotReplaceSavedSession() async {
        let result = await GeminiWebClient.fetch(
            cookieHeader: "__Secure-1PSID=test",
            onCookiesUpdated: { _ in XCTFail("Unverified renewal persisted") },
            execute: { _ in
                let quota = PlanQuota(provider: .gemini, planName: nil, windows: [], source: .unavailable, error: GeminiWebClient.expiredSession)
                return GeminiWebClient.QueryAttempt(quota: quota, needsRotation: true, updatedCookies: nil)
            },
            rotate: { $0 + "; __Secure-1PSIDTS=rejected" }
        )
        XCTAssertEqual(result.error, GeminiWebClient.expiredSession)
    }

    func testExtractsPSIDTSFromSetCookieResponseHeader() throws {
        let url = GeminiWebClient.rotateCookiesURL
        let response = try XCTUnwrap(HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Set-Cookie": "__Secure-1PSIDTS=sidts-rotated-123; expires=Thu, 06-Dec-2027 12:00:00 GMT; path=/; domain=.google.com; Secure; HttpOnly"
            ]
        ))
        XCTAssertEqual(GeminiWebClient.extractPSIDTS(from: response, url: url), "sidts-rotated-123")
        XCTAssertEqual(
            GeminiWebClient.mergingPSIDTS("sidts-rotated-123", into: "__Secure-1PSID=abc; __Secure-1PSIDTS=old"),
            "__Secure-1PSID=abc; __Secure-1PSIDTS=sidts-rotated-123"
        )
    }

    func testParsesGeminiCLIOAuthCredentialsAndQuota() throws {
        let fm = FileManager.default
        let tempFile = fm.temporaryDirectory.appendingPathComponent("usagebar-gemini-oauth-\(UUID().uuidString).json")
        defer { try? fm.removeItem(at: tempFile) }

        let credsJSON = #"{"access_token":"ya29.fake-token","refresh_token":"1//fake-refresh","expiry_date":1893456000000}"#
        try Data(credsJSON.utf8).write(to: tempFile)

        let loaded = try XCTUnwrap(GeminiOAuthAuth.load(from: tempFile))
        XCTAssertEqual(loaded.credentials.accessToken, "ya29.fake-token")
        XCTAssertEqual(loaded.credentials.refreshToken, "1//fake-refresh")
        XCTAssertEqual(loaded.credentials.expiresAt, Date(timeIntervalSince1970: 1_893_456_000))

        let assistJSON = #"{"cloudaicompanionProject":"projects/demo-123","currentTier":{"id":"g1-pro-tier","name":"Google AI Pro"}}"#
        let assist = GeminiOAuthClient.parseLoadCodeAssist(Data(assistJSON.utf8))
        XCTAssertEqual(assist.projectID, "projects/demo-123")
        XCTAssertEqual(assist.planName, "PRO")
        XCTAssertNil(assist.ineligibleReason)

        let retiredJSON = #"{"ineligibleTiers":[{"reasonCode":"UNSUPPORTED_CLIENT","reasonMessage":"This client is no longer supported"}]}"#
        let retired = GeminiOAuthClient.parseLoadCodeAssist(Data(retiredJSON.utf8))
        XCTAssertNil(retired.projectID)
        XCTAssertTrue(retired.ineligibleReason?.contains("retired by Google") == true)

        let quotaJSON = #"""
        {
          "buckets": [
            {"modelId": "gemini-2.5-pro", "tokenType": "REQUESTS", "remainingFraction": 0.62, "resetTime": "2026-12-07T00:00:00Z"},
            {"modelId": "gemini-3-pro-preview", "tokenType": "REQUESTS", "remainingFraction": 0.40, "resetTime": "2026-12-07T00:00:00Z"},
            {"modelId": "gemini-2.5-flash", "tokenType": "REQUESTS", "remainingFraction": 0.91, "resetTime": "2026-12-07T00:00:00Z"}
          ]
        }
        """#
        let quota = GeminiOAuthClient.parseQuota(Data(quotaJSON.utf8), planName: assist.planName)
        XCTAssertEqual(quota.provider, .gemini)
        XCTAssertEqual(quota.source, .live)
        XCTAssertEqual(quota.planName, "PRO")
        XCTAssertEqual(quota.windows.map(\.label), ["Pro", "Flash"])
        XCTAssertEqual(quota.windows.map { Int(round($0.leftPercent)) }, [40, 91])
        XCTAssertEqual(quota.windows.first?.resetsAt, ISOClock.date(from: "2026-12-07T00:00:00Z"))
    }

    func testCombinesWebAndCLIGeminiQuotasCleanly() {
        let web = PlanQuota(
            provider: .gemini,
            planName: nil,
            windows: [QuotaWindow(id: "GXU_FIVE_HOURLY", label: "5-hour", usedPercent: 20, windowSeconds: 18000, resetsAt: nil)],
            source: .live
        )
        let cli = PlanQuota(
            provider: .gemini,
            planName: "PRO",
            windows: [QuotaWindow(id: "cli_pro", label: "Pro", usedPercent: 35, windowSeconds: 86400, resetsAt: nil)],
            source: .live
        )
        let merged = GeminiQuotaClient.combine(web: web, oauth: cli)
        XCTAssertEqual(merged.planName, "PRO")
        XCTAssertEqual(merged.windows.map(\.label), ["5-hour", "CLI Pro"])

        let expiredWeb = PlanQuota(provider: .gemini, planName: nil, windows: [], source: .unavailable, error: GeminiWebClient.expiredSession)
        let fallbackToCLI = GeminiQuotaClient.combine(web: expiredWeb, oauth: cli)
        XCTAssertEqual(fallbackToCLI.source, .live)
        XCTAssertEqual(fallbackToCLI.windows.map(\.label), ["Pro"])
    }

    private func prefixed(_ hostKey: String, _ value: String) -> Data {
        var data = Data(SHA256.hash(data: Data(hostKey.utf8)))
        data.append(Data(value.utf8))
        return data
    }

    private func encryptChromeV10(_ plaintext: Data, key: Data) throws -> Data {
        let iv = Data(repeating: 0x20, count: 16)
        var out = Data(count: plaintext.count + kCCBlockSizeAES128)
        let outCap = out.count
        var encryptedLen = 0
        let status = out.withUnsafeMutableBytes { outPtr in
            plaintext.withUnsafeBytes { inPtr in
                key.withUnsafeBytes { keyPtr in
                    iv.withUnsafeBytes { ivPtr in
                        CCCrypt(
                            CCOperation(kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress,
                            key.count,
                            ivPtr.baseAddress,
                            inPtr.baseAddress,
                            plaintext.count,
                            outPtr.baseAddress,
                            outCap,
                            &encryptedLen
                        )
                    }
                }
            }
        }
        XCTAssertEqual(status, CCCryptorStatus(kCCSuccess))
        var blob = Data("v10".utf8)
        blob.append(out.prefix(encryptedLen))
        return blob
    }

    func testParsesAntigravityQuotaSummaryAndIgnoresDescriptionProse() throws {
        let descriptionProse = "Within each group, models share a weekly limit and a 5-hour limit. Quota is consumed proportionally to the cost of the tokens."
        let body = #"""
        [[[[],[[[
            ["gemini-weekly","Weekly Limit Remaining","WEEKLY",0.53,null,["1797118000"]],
            ["gemini-5h","Five Hour Limit Remaining","FIVE_HOUR",0.61,null,["1796772605"]]
        ],"Gemini Models"],[[
            ["claude-weekly","Weekly Limit Remaining","WEEKLY",1.0,null,["1797118000"]]
        ],"Claude and GPT models"]],"\#(descriptionProse)"]]]
        """#
        let quota = GeminiWebClient.parseAntigravityQuotaSummary(Data(body.utf8))
        XCTAssertEqual(quota.provider, .gemini)
        XCTAssertEqual(quota.source, .live)
        XCTAssertNil(quota.planName)
        XCTAssertEqual(quota.windows.map(\.label), ["5-hour", "Weekly"])
        XCTAssertEqual(quota.windows.map { Int($0.leftPercent.rounded()) }, [61, 53])
        XCTAssertEqual(quota.windows.first?.resetsAt, Date(timeIntervalSince1970: 1796772605))

        // Cached readings from v1.3.4 that stored description prose as planName also sanitize cleanly.
        let cachedJSON = #"""
        {"provider":"gemini","planName":"\#(descriptionProse)","windows":[{"id":"gemini-5h","label":"5-hour","usedPercent":39}],"fetchedAt":0,"source":"live"}
        """#
        var decoded = try JSONDecoder().decode(PlanQuota.self, from: Data(cachedJSON.utf8))
        decoded.planName = PlanQuota.sanitizedBadgeName(decoded.planName)
        XCTAssertNil(decoded.planName)
        XCTAssertEqual(PlanQuota.sanitizedBadgeName("PRO"), "PRO")
    }

    func testSecureFileWritesAtomicallyWith0600Permissions() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("usagebar-securefile-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }

        let target = dir.appendingPathComponent("oauth_creds.json")
        try SecureFile.writeAtomic0600(Data(#"{"access_token":"first"}"#.utf8), to: target)
        let firstPerms = try fm.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int
        XCTAssertEqual(firstPerms, 0o600)
        XCTAssertEqual(try Data(contentsOf: target), Data(#"{"access_token":"first"}"#.utf8))

        XCTAssertTrue(GeminiOAuthAuth.save(["access_token": "second"], to: target))
        let secondPerms = try fm.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int
        XCTAssertEqual(secondPerms, 0o600)
        XCTAssertEqual(GeminiOAuthAuth.load(from: target)?.credentials.accessToken, "second")

        let remaining = try fm.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(remaining, ["oauth_creds.json"])
    }

    func testClaudeAuthSaveRejectsMissingOrUnsafeAccountNames() {
        let sample: [String: Any] = ["claudeAiOauth": ["accessToken": "test"]]
        XCTAssertFalse(ClaudeAuth.save(sample, account: nil))
        XCTAssertFalse(ClaudeAuth.save(sample, account: ""))
        XCTAssertFalse(ClaudeAuth.save(sample, account: "user\"injected"))
        XCTAssertFalse(ClaudeAuth.save(sample, account: "user'injected"))
        XCTAssertFalse(ClaudeAuth.save(sample, account: "user\ninjected"))
        XCTAssertFalse(ClaudeAuth.save(sample, account: "user\\injected"))
    }

    func testChromeImporterSweepsOnlyStaleTempDirectories() throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("usagebar-sweep-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: sandbox) }

        let now = Date()
        let staleDate = now.addingTimeInterval(-600)

        let staleChrome = sandbox.appendingPathComponent("usagebar-chrome-stale", isDirectory: true)
        let freshChrome = sandbox.appendingPathComponent("usagebar-chrome-fresh", isDirectory: true)
        let unrelatedStale = sandbox.appendingPathComponent("other-stale", isDirectory: true)

        for url in [staleChrome, freshChrome, unrelatedStale] {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try fm.setAttributes([.modificationDate: staleDate], ofItemAtPath: staleChrome.path)
        try fm.setAttributes([.modificationDate: staleDate], ofItemAtPath: unrelatedStale.path)

        ChromeGeminiImporter.sweepStaleTempDirectories(in: sandbox, olderThan: 300, now: now)

        XCTAssertFalse(fm.fileExists(atPath: staleChrome.path))
        XCTAssertTrue(fm.fileExists(atPath: freshChrome.path))
        XCTAssertTrue(fm.fileExists(atPath: unrelatedStale.path))
    }

    func testGeminiHintReflectsAntigravityEndpoints() {
        let hint = ProviderKeyKind.gemini.hint
        XCTAssertTrue(hint.contains("GetUserQuotaSummary"))
        XCTAssertTrue(hint.contains("antigravity.google.com/remote"))
        XCTAssertFalse(hint.contains("batchexecute"))
    }

    func testChromeAccessDeniedMessageGuidesRemoveAndReadd() {
        let message = ChromeImportError.chromeAccessDenied.message
        XCTAssertTrue(message.contains("Full Disk Access"))
        XCTAssertTrue(message.contains("relaunch"))
        XCTAssertTrue(message.contains("remove"))
        XCTAssertTrue(message.contains("re-add"))
    }

    private func writeCookieDB(at url: URL, rows: [(hostKey: String, name: String, encrypted: Data, lastAccess: Int64)]) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let create = """
        CREATE TABLE cookies (
            host_key TEXT NOT NULL,
            name TEXT NOT NULL,
            value TEXT NOT NULL,
            encrypted_value BLOB NOT NULL,
            last_access_utc INTEGER NOT NULL
        );
        """
        XCTAssertEqual(sqlite3_exec(db, create, nil, nil, nil), SQLITE_OK)
        let insert = "INSERT INTO cookies (host_key, name, value, encrypted_value, last_access_utc) VALUES (?, ?, '', ?, ?);"
        for row in rows {
            var stmt: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, insert, -1, &stmt, nil), SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, row.hostKey, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            sqlite3_bind_text(stmt, 2, row.name, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            row.encrypted.withUnsafeBytes { ptr in
                _ = sqlite3_bind_blob(stmt, 3, ptr.baseAddress, Int32(row.encrypted.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            sqlite3_bind_int64(stmt, 4, row.lastAccess)
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }
    }
}

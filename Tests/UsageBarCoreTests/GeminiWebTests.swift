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

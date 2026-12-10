import CommonCrypto
import CryptoKit
import Foundation
import Security
import SQLite3

public enum ChromeImportError: Error, Equatable, Sendable {
    case chromeNotFound
    case chromeAccessDenied
    case chromeKeyNotFound
    case keychainDenied
    case noGeminiCookies
    case decryptionFailed
    case verificationFailed(String)

    public var message: String {
        switch self {
        case .chromeNotFound:
            return "Google Chrome profile data was not found."
        case .chromeAccessDenied:
            return "macOS blocked access to Chrome’s data. In Full Disk Access, allow UsageBar and relaunch it. After an update, remove UsageBar (−) and re-add (+) it instead of toggling."
        case .chromeKeyNotFound:
            return "Chrome Safe Storage key was not found in your login Keychain."
        case .keychainDenied:
            return "Keychain access to Chrome Safe Storage was denied."
        case .noGeminiCookies:
            return "No signed-in Gemini session was found in Chrome. Open gemini.google.com/usage in Chrome first."
        case .decryptionFailed:
            return "Could not decrypt Chrome’s Gemini session cookies."
        case .verificationFailed(let detail):
            return detail
        }
    }
}

public struct ChromeGeminiImportResult: Sendable {
    public let cookies: String
    public let profileName: String
    public let quota: PlanQuota

    public init(cookies: String, profileName: String, quota: PlanQuota) {
        self.cookies = cookies
        self.profileName = profileName
        self.quota = quota
    }
}

public enum ChromeGeminiImporter {
    private static let pbkdf2Salt = Data("saltysalt".utf8)
    private static let pbkdf2Rounds: UInt32 = 1003
    private static let aesKeySize = 16
    private static let aesIV = Data(repeating: 0x20, count: 16)

    struct RawCookieRow: Sendable {
        let hostKey: String
        let name: String
        let plainValue: String
        let encryptedValue: Data
        let lastAccessUTC: Int64
    }

    struct ProfileCandidate: Sendable {
        let profileName: String
        let cookies: String
        let lastAccessUTC: Int64
    }

    public static var defaultChromeDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Google/Chrome", isDirectory: true)
    }

    public static func importFromChrome(
        chromeDirectory: URL = defaultChromeDirectory,
        keyProvider: @Sendable () -> Result<String, ChromeImportError> = { loadChromeSafeStoragePassword() },
        verify: @Sendable (String) async -> PlanQuota = { await GeminiWebClient.fetch(cookieHeader: $0, onCookiesUpdated: nil) },
        log: (@Sendable (String) -> Void)? = nil
    ) async -> Result<ChromeGeminiImportResult, ChromeImportError> {
        let candidatesResult = extractCandidates(chromeDirectory: chromeDirectory, keyProvider: keyProvider, log: log)
        let candidates: [ProfileCandidate]
        switch candidatesResult {
        case .success(let list):
            candidates = list
        case .failure(let error):
            log?("chrome_import extract_failed=\(error)")
            return .failure(error)
        }

        log?("chrome_import candidates=\(candidates.count)")
        var lastError: String?
        for candidate in candidates {
            let quota = await verify(candidate.cookies)
            log?("chrome_import verify profile=\(candidate.profileName) windows=\(quota.windows.count) err=\(quota.error ?? "none")")
            if quota.hasWindows {
                return .success(ChromeGeminiImportResult(
                    cookies: candidate.cookies,
                    profileName: candidate.profileName,
                    quota: quota
                ))
            }
            if let error = quota.error, !error.isEmpty {
                if lastError == nil || error != GeminiWebClient.expiredSession {
                    lastError = error
                }
            }
        }
        return .failure(.verificationFailed(lastError ?? GeminiWebClient.expiredSession))
    }

    static func extractCandidates(
        chromeDirectory: URL,
        keyProvider: () -> Result<String, ChromeImportError>,
        log: ((String) -> Void)? = nil
    ) -> Result<[ProfileCandidate], ChromeImportError> {
        let dbFiles: [(profileName: String, url: URL)]
        switch discoverCookieDatabases(in: chromeDirectory) {
        case .success(let list):
            dbFiles = list
            log?("chrome_import discover_dbs=\(list.count)")
        case .failure(let error):
            log?("chrome_import discover_failed=\(error)")
            return .failure(error)
        }
        guard !dbFiles.isEmpty else { return .failure(.noGeminiCookies) }

        var rawByProfile: [(profileName: String, rows: [RawCookieRow])] = []
        var sawPermissionError = false
        for entry in dbFiles {
            switch readRawCookies(from: entry.url) {
            case .success(let rows):
                if !rows.isEmpty {
                    rawByProfile.append((entry.profileName, rows))
                }
            case .failure(.chromeAccessDenied):
                sawPermissionError = true
            case .failure:
                continue
            }
        }
        log?("chrome_import raw_profiles=\(rawByProfile.count) perm_err=\(sawPermissionError)")

        if rawByProfile.isEmpty {
            return .failure(sawPermissionError ? .chromeAccessDenied : .noGeminiCookies)
        }

        let needsKey = rawByProfile.contains { entry in
            entry.rows.contains { $0.plainValue.isEmpty && !$0.encryptedValue.isEmpty }
        }
        var derivedKey: Data?
        if needsKey {
            switch keyProvider() {
            case .success(let secret):
                guard let key = deriveAESKey(fromPassword: secret) else {
                    log?("chrome_import kdf_failed")
                    return .failure(.decryptionFailed)
                }
                derivedKey = key
                log?("chrome_import keychain=ok")
            case .failure(let error):
                log?("chrome_import keychain_failed=\(error)")
                return .failure(error)
            }
        }

        var candidates: [ProfileCandidate] = []
        var sawEncryptedFailure = false
        for entry in rawByProfile {
            var found: [String: (value: String, lastAccess: Int64)] = [:]
            for row in entry.rows {
                let decoded: String?
                if !row.plainValue.isEmpty {
                    decoded = row.plainValue
                } else if let key = derivedKey, !row.encryptedValue.isEmpty {
                    decoded = decryptCookieValue(row.encryptedValue, hostKey: row.hostKey, key: key)
                    if decoded == nil { sawEncryptedFailure = true }
                } else {
                    decoded = nil
                }
                guard let value = decoded, !value.isEmpty else { continue }
                if found[row.name] == nil {
                    found[row.name] = (value, row.lastAccessUTC)
                }
            }
            guard let psid = found["__Secure-1PSID"] else { continue }
            let orderedNames = [
                "__Secure-1PSID",
                "__Secure-1PSIDTS",
                "SAPISID",
                "__Secure-1PAPISID",
                "__Secure-3PAPISID",
                "__Secure-3PSID",
                "__Secure-3PSIDTS"
            ]
            let parts = orderedNames.compactMap { name -> String? in
                guard let item = found[name] else { return nil }
                return "\(name)=\(item.value)"
            }
            let header = parts.joined(separator: "; ")
            if let validated = GeminiWebClient.sessionCookies(from: header) {
                let latest = max(psid.lastAccess, found["__Secure-1PSIDTS"]?.lastAccess ?? 0)
                candidates.append(ProfileCandidate(
                    profileName: entry.profileName,
                    cookies: validated,
                    lastAccessUTC: latest
                ))
            }
        }

        if candidates.isEmpty {
            return .failure(sawEncryptedFailure ? .decryptionFailed : .noGeminiCookies)
        }
        candidates.sort { $0.lastAccessUTC > $1.lastAccessUTC }
        return .success(candidates)
    }

    static func discoverCookieDatabases(in chromeDirectory: URL) -> Result<[(profileName: String, url: URL)], ChromeImportError> {
        let fm = FileManager.default
        let children: [URL]
        do {
            children = try fm.contentsOfDirectory(
                at: chromeDirectory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            if isPermissionError(error) {
                return .failure(.chromeAccessDenied)
            }
            let ns = error as NSError
            if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoSuchFileError {
                return .failure(.chromeNotFound)
            }
            return .failure(.chromeNotFound)
        }

        var results: [(profileName: String, url: URL, modified: Date)] = []
        for dir in children {
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let name = dir.lastPathComponent
            let candidatePaths = [
                dir.appendingPathComponent("Cookies"),
                dir.appendingPathComponent("Network/Cookies")
            ]
            var newest: (url: URL, modified: Date)?
            for file in candidatePaths {
                guard fm.fileExists(atPath: file.path) else { continue }
                let mtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if newest == nil || mtime > newest!.modified {
                    newest = (file, mtime)
                }
            }
            if let newest {
                results.append((name, newest.url, newest.modified))
            }
        }
        results.sort { $0.modified > $1.modified }
        return .success(results.map { ($0.profileName, $0.url) })
    }

    static func sweepStaleTempDirectories(
        in root: URL = FileManager.default.temporaryDirectory,
        olderThan maxAge: TimeInterval = 300,
        now: Date = Date()
    ) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let cutoff = now.addingTimeInterval(-maxAge)
        for entry in entries {
            guard entry.lastPathComponent.hasPrefix("usagebar-chrome-") else { continue }
            guard let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey, .creationDateKey]),
                  values.isDirectory == true else { continue }
            let timestamp = values.contentModificationDate ?? values.creationDate ?? .distantPast
            if timestamp < cutoff {
                try? fm.removeItem(at: entry)
            }
        }
    }

    static func readRawCookies(from cookieDB: URL) -> Result<[RawCookieRow], ChromeImportError> {
        let fm = FileManager.default
        sweepStaleTempDirectories(in: fm.temporaryDirectory)
        let tempDir = fm.temporaryDirectory.appendingPathComponent("usagebar-chrome-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(
                at: tempDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            return .failure(.noGeminiCookies)
        }
        defer { try? fm.removeItem(at: tempDir) }

        let destDB = tempDir.appendingPathComponent("Cookies")
        do {
            try fm.copyItem(at: cookieDB, to: destDB)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destDB.path)
        } catch {
            if isPermissionError(error) { return .failure(.chromeAccessDenied) }
            return .failure(.noGeminiCookies)
        }
        for suffix in ["-wal", "-shm"] {
            let sidecar = URL(fileURLWithPath: cookieDB.path + suffix)
            if fm.fileExists(atPath: sidecar.path) {
                let destSidecar = URL(fileURLWithPath: destDB.path + suffix)
                if (try? fm.copyItem(at: sidecar, to: destSidecar)) != nil {
                    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destSidecar.path)
                }
            }
        }

        var db: OpaquePointer?
        // Open the private temp copy read-write so SQLite can cleanly replay WAL journals,
        // falling back to read-only if the copied file has restrictive permissions.
        if sqlite3_open_v2(destDB.path, &db, SQLITE_OPEN_READWRITE, nil) != SQLITE_OK {
            if let db { sqlite3_close(db) }
            db = nil
            guard sqlite3_open_v2(destDB.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
                if let db { sqlite3_close(db) }
                return .failure(.noGeminiCookies)
            }
        }
        guard let db else { return .failure(.noGeminiCookies) }
        defer { sqlite3_close(db) }

        let sql = """
        SELECT host_key, name, value, encrypted_value, last_access_utc
        FROM cookies
        WHERE name IN (
            '__Secure-1PSID', '__Secure-1PSIDTS',
            'SAPISID', '__Secure-1PAPISID', '__Secure-3PAPISID',
            '__Secure-3PSID', '__Secure-3PSIDTS'
        )
          AND host_key IN ('.google.com', 'google.com', '.gemini.google.com', 'gemini.google.com', '.antigravity.google.com', 'antigravity.google.com')
        ORDER BY CASE host_key
            WHEN '.google.com' THEN 0
            WHEN 'antigravity.google.com' THEN 1
            WHEN '.antigravity.google.com' THEN 2
            WHEN 'gemini.google.com' THEN 3
            WHEN '.gemini.google.com' THEN 4
            ELSE 5
          END,
          last_access_utc DESC
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return .failure(.noGeminiCookies)
        }
        defer { sqlite3_finalize(stmt) }

        var rows: [RawCookieRow] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let hostKey = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
            let name = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            let plainValue = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
            let blobBytes = Int(sqlite3_column_bytes(stmt, 3))
            let encryptedValue: Data
            if blobBytes > 0, let ptr = sqlite3_column_blob(stmt, 3) {
                encryptedValue = Data(bytes: ptr, count: blobBytes)
            } else {
                encryptedValue = Data()
            }
            let lastAccess = sqlite3_column_int64(stmt, 4)
            rows.append(RawCookieRow(
                hostKey: hostKey,
                name: name,
                plainValue: plainValue,
                encryptedValue: encryptedValue,
                lastAccessUTC: lastAccess
            ))
        }
        return .success(rows)
    }

    public static func loadChromeSafeStoragePassword() -> Result<String, ChromeImportError> {
        let queries: [[String: Any]] = [
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "Chrome Safe Storage",
                kSecAttrAccount as String: "Chrome",
                kSecReturnData as String: true
            ],
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "Chrome Safe Storage",
                kSecReturnData as String: true
            ]
        ]
        var lastStatus: OSStatus = errSecItemNotFound
        for query in queries {
            var item: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &item)
            if status == errSecSuccess,
               let data = item as? Data,
               let password = String(data: data, encoding: .utf8),
               !password.isEmpty {
                return .success(password)
            }
            lastStatus = status
            if status == errSecUserCanceled || status == errSecAuthFailed || status == errSecInteractionNotAllowed {
                return .failure(.keychainDenied)
            }
        }
        if lastStatus == errSecItemNotFound {
            return .failure(.chromeKeyNotFound)
        }
        return .failure(.keychainDenied)
    }

    static func deriveAESKey(fromPassword password: String) -> Data? {
        let passwordData = Data(password.utf8)
        var derived = Data(count: aesKeySize)
        let status = derived.withUnsafeMutableBytes { derivedPtr in
            passwordData.withUnsafeBytes { passPtr in
                pbkdf2Salt.withUnsafeBytes { saltPtr in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passPtr.bindMemory(to: Int8.self).baseAddress,
                        passwordData.count,
                        saltPtr.bindMemory(to: UInt8.self).baseAddress,
                        pbkdf2Salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
                        pbkdf2Rounds,
                        derivedPtr.bindMemory(to: UInt8.self).baseAddress,
                        aesKeySize
                    )
                }
            }
        }
        return status == kCCSuccess ? derived : nil
    }

    static func decryptCookieValue(_ encryptedValue: Data, hostKey: String, key: Data) -> String? {
        guard encryptedValue.count > 3, key.count == aesKeySize else { return nil }
        let prefix = encryptedValue.prefix(3)
        guard prefix == Data("v10".utf8) || prefix == Data("v11".utf8) else { return nil }
        let ciphertext = Data(encryptedValue.dropFirst(3))
        guard !ciphertext.isEmpty, ciphertext.count % kCCBlockSizeAES128 == 0 else { return nil }

        var output = Data(count: ciphertext.count + kCCBlockSizeAES128)
        let outputCapacity = output.count
        var decryptedLength = 0
        let status = output.withUnsafeMutableBytes { outPtr in
            ciphertext.withUnsafeBytes { inPtr in
                key.withUnsafeBytes { keyPtr in
                    aesIV.withUnsafeBytes { ivPtr in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress,
                            key.count,
                            ivPtr.baseAddress,
                            inPtr.baseAddress,
                            ciphertext.count,
                            outPtr.baseAddress,
                            outputCapacity,
                            &decryptedLength
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess, decryptedLength > 0 else { return nil }
        let plaintext = output.prefix(decryptedLength)

        // Chromium DB schema >= 24 prepends SHA256(host_key) (32 bytes) to the plaintext value.
        let hostDigest = Data(SHA256.hash(data: Data(hostKey.utf8)))
        let payload: Data
        if plaintext.count >= hostDigest.count && plaintext.prefix(hostDigest.count) == hostDigest {
            payload = Data(plaintext.dropFirst(hostDigest.count))
        } else {
            payload = Data(plaintext)
        }
        guard let decoded = String(data: payload, encoding: .utf8),
              !decoded.isEmpty,
              decoded.utf8.allSatisfy({ (33...126).contains($0) }) else {
            return nil
        }
        return decoded
    }

    private static func isPermissionError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError {
            return true
        }
        if ns.domain == NSPOSIXErrorDomain && (ns.code == Int(EPERM) || ns.code == Int(EACCES)) {
            return true
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isPermissionError(underlying)
        }
        return false
    }
}

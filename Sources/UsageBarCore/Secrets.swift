import Foundation

enum SecureFile {
    /// Writes data to a unique `0600` temporary file in the destination directory
    /// and atomically replaces `url` via `rename(2)`, avoiding any `0644` TOCTOU window.
    static func writeAtomic0600(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let tmpURL = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard fm.createFile(
            atPath: tmpURL.path,
            contents: data,
            attributes: [.posixPermissions: 0o600]
        ) else {
            let err = errno != 0 ? errno : EIO
            try? fm.removeItem(at: tmpURL)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }

        if rename(tmpURL.path, url.path) != 0 {
            let err = errno != 0 ? errno : EIO
            try? fm.removeItem(at: tmpURL)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }
    }
}

enum Shell {
    @discardableResult
    static func run(_ path: String, _ arguments: [String], stdin: Data? = nil) -> (status: Int32, out: Data) {
        let result = runCapturingStderr(path, arguments, stdin: stdin)
        return (result.status, result.out)
    }

    @discardableResult
    static func runCapturingStderr(_ path: String, _ arguments: [String], stdin: Data? = nil) -> (status: Int32, out: Data, err: Data) {
        final class DataBox: @unchecked Sendable {
            var data = Data()
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let inputPipe: Pipe? = stdin != nil ? Pipe() : nil
        if let inputPipe {
            process.standardInput = inputPipe
        }
        do { try process.run() } catch { return (-1, Data(), Data()) }

        let outBox = DataBox()
        let errBox = DataBox()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBox.data = out.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.data = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        if let stdin, let inputPipe {
            inputPipe.fileHandleForWriting.write(stdin)
            try? inputPipe.fileHandleForWriting.close()
        }

        group.wait()
        process.waitUntilExit()
        return (process.terminationStatus, outBox.data, errBox.data)
    }
}

public enum Redaction {
    /// Drops anything that looks like a credential from a snippet before it can
    /// reach a log, a report or the UI.
    public static func snippet(_ data: Data, limit: Int = 220) -> String {
        var text = String(decoding: data.prefix(4096), as: UTF8.self)
        let patterns = [
            "sk-[A-Za-z0-9_\\-]{8,}",
            "eyJ[A-Za-z0-9_\\-\\.]{16,}",
            "[A-Za-z0-9_\\-]{40,}"
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "[redacted]")
            }
        }
        text = text.replacingOccurrences(of: "\n", with: " ")
        if text.count > limit { text = String(text.prefix(limit)) + "…" }
        return text
    }
}

public struct ClaudeCredentials: Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?
    public var subscriptionType: String?
    public var rateLimitTier: String?
}

public enum ClaudeAuthStorage: Sendable, Equatable {
    case keychain(account: String?)
    case file(URL)
}

public enum ClaudeAuthLoadResult {
    case loaded(credentials: ClaudeCredentials, storage: ClaudeAuthStorage, raw: [String: Any])
    case keychainDenied(status: Int32)
    case missing
}

public enum ClaudeAuth {
    public static let service = "Claude Code-credentials"

    public static var defaultCredentialsFileURL: URL {
        Paths.home.appendingPathComponent(".claude/.credentials.json")
    }

    public static func parseCredentials(_ data: Data) -> (credentials: ClaudeCredentials, raw: [String: Any])? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = object["claudeAiOauth"] as? [String: Any],
              let access = oauth["accessToken"] as? String, !access.isEmpty else { return nil }

        var expires: Date?
        if let ms = oauth["expiresAt"] as? Double {
            expires = Date(timeIntervalSince1970: ms / 1000)
        } else if let ms = oauth["expiresAt"] as? Int {
            expires = Date(timeIntervalSince1970: Double(ms) / 1000)
        }
        let credentials = ClaudeCredentials(
            accessToken: access,
            refreshToken: oauth["refreshToken"] as? String,
            expiresAt: expires,
            subscriptionType: oauth["subscriptionType"] as? String,
            rateLimitTier: oauth["rateLimitTier"] as? String
        )
        return (credentials, object)
    }

    public static func loadFromFile(_ url: URL = defaultCredentialsFileURL) -> (credentials: ClaudeCredentials, storage: ClaudeAuthStorage, raw: [String: Any])? {
        guard let data = try? Data(contentsOf: url),
              let parsed = parseCredentials(data) else { return nil }
        return (parsed.credentials, .file(url), parsed.raw)
    }

    public static func loadResult(fileURL: URL = defaultCredentialsFileURL) -> ClaudeAuthLoadResult {
        let result = Shell.runCapturingStderr("/usr/bin/security", ["find-generic-password", "-s", service, "-w"])
        if result.status == 0, let parsed = parseCredentials(result.out) {
            return .loaded(
                credentials: parsed.credentials,
                storage: .keychain(account: accountName()),
                raw: parsed.raw
            )
        }
        if let file = loadFromFile(fileURL) {
            return .loaded(
                credentials: file.credentials,
                storage: file.storage,
                raw: file.raw
            )
        }
        if result.status != 0 {
            let deniedStatuses: Set<Int32> = [36, 51, 128]
            if deniedStatuses.contains(result.status)
                || Shell.run("/usr/bin/security", ["find-generic-password", "-s", service]).status == 0 {
                return .keychainDenied(status: result.status)
            }
        }
        return .missing
    }

    public static func load() -> (credentials: ClaudeCredentials, account: String?, raw: [String: Any])? {
        guard case .loaded(let credentials, let storage, let raw) = loadResult() else {
            return nil
        }
        switch storage {
        case .keychain(let account):
            return (credentials, account, raw)
        case .file:
            return (credentials, nil, raw)
        }
    }

    /// Reads the account name without the secret so updates can target the same item.
    public static func accountName() -> String? {
        let result = Shell.run("/usr/bin/security", ["find-generic-password", "-s", service])
        guard result.status == 0 else { return nil }
        let text = String(decoding: result.out, as: UTF8.self)
        guard let range = text.range(of: "acct\"<blob>=\"") else { return nil }
        let rest = text[range.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }

    /// Writes refreshed tokens back into the same Keychain item, preserving every
    /// other field. Passes the payload hex-encoded over stdin so it never appears
    /// in process arguments or logs.
    public static func save(_ object: [String: Any], account: String?) -> Bool {
        guard let account,
              !account.isEmpty,
              !account.unicodeScalars.contains(where: { $0.value < 0x20 || $0 == "\"" || $0 == "'" || $0 == "\\" }) else {
            return false
        }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: []) else {
            return false
        }
        let hex = data.map { String(format: "%02x", $0) }.joined()
        let command = "add-generic-password -U -s \"\(service)\" -a \"\(account)\" -X \(hex)\n"
        // `/usr/bin/security -i` splits stdin lines around 4096 bytes and would write
        // a truncated value; fail safe rather than corrupting Claude Code's Keychain item.
        guard command.utf8.count <= 4000 else { return false }
        let result = Shell.run("/usr/bin/security", ["-i"], stdin: Data(command.utf8))
        return result.status == 0
    }

    public static func save(_ object: [String: Any], to storage: ClaudeAuthStorage) -> Bool {
        switch storage {
        case .keychain(let account):
            return save(object, account: account)
        case .file(let url):
            guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted]) else {
                return false
            }
            do {
                try SecureFile.writeAtomic0600(data, to: url)
                return true
            } catch {
                return false
            }
        }
    }

    public static func withRefreshedTokens(
        raw: [String: Any],
        accessToken: String,
        refreshToken: String?,
        expiresIn: Double?
    ) -> [String: Any] {
        var object = raw
        guard var oauth = object["claudeAiOauth"] as? [String: Any] else { return object }
        oauth["accessToken"] = accessToken
        if let refreshToken { oauth["refreshToken"] = refreshToken }
        if let expiresIn {
            oauth["expiresAt"] = Int(Date().addingTimeInterval(expiresIn).timeIntervalSince1970 * 1000)
        }
        object["claudeAiOauth"] = oauth
        return object
    }
}

public struct CodexCredentials: Sendable {
    public var accessToken: String
    public var accountId: String?
    public var refreshToken: String?
}

public enum CodexAuth {
    public static var fileURL: URL { Paths.home.appendingPathComponent(".codex/auth.json") }

    public static func load() -> (credentials: CodexCredentials, raw: [String: Any])? {
        guard let data = try? Data(contentsOf: fileURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = object["tokens"] as? [String: Any],
              let access = tokens["access_token"] as? String, !access.isEmpty else { return nil }
        return (CodexCredentials(
            accessToken: access,
            accountId: tokens["account_id"] as? String,
            refreshToken: tokens["refresh_token"] as? String
        ), object)
    }

    public static func save(_ object: [String: Any]) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted]) else {
            return false
        }
        do {
            try SecureFile.writeAtomic0600(data, to: fileURL)
            return true
        } catch {
            return false
        }
    }
}

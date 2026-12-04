import Foundation

enum Shell {
    @discardableResult
    static func run(_ path: String, _ arguments: [String], stdin: Data? = nil) -> (status: Int32, out: Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        if let stdin {
            let input = Pipe()
            process.standardInput = input
            do { try process.run() } catch { return (-1, Data()) }
            input.fileHandleForWriting.write(stdin)
            try? input.fileHandleForWriting.close()
        } else {
            do { try process.run() } catch { return (-1, Data()) }
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, data)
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

public enum ClaudeAuth {
    public static let service = "Claude Code-credentials"

    public static func load() -> (credentials: ClaudeCredentials, account: String?, raw: [String: Any])? {
        let result = Shell.run("/usr/bin/security", ["find-generic-password", "-s", service, "-w"])
        guard result.status == 0 else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: result.out) as? [String: Any],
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
        return (credentials, accountName(), object)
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
    /// other field. Never logs the payload.
    public static func save(_ object: [String: Any], account: String?) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: []),
              let json = String(data: data, encoding: .utf8) else { return false }
        var arguments = ["add-generic-password", "-U", "-s", service]
        if let account, !account.isEmpty {
            arguments += ["-a", account]
        }
        arguments += ["-w", json]
        let result = Shell.run("/usr/bin/security", arguments)
        return result.status == 0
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
        let url = fileURL
        let backup = url.appendingPathExtension("usagebar-backup")
        if let existing = try? Data(contentsOf: url) {
            try? existing.write(to: backup, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
        }
        do {
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            return false
        }
    }
}

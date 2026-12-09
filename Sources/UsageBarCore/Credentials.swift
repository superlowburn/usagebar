import Foundation

/// Keys live only in the user's login Keychain, stored under services named
/// UsageBar-<provider>. Nothing here ever logs or persists a key elsewhere.
/// Uses Apple-signed `/usr/bin/security` (passing secrets over stdin via `-i`
/// and `-X` hex encoding so they never appear in process arguments) so ad-hoc
/// local rebuilds of UsageBar never trigger repeated Keychain ACL prompts.
public enum ProviderKeyKind: String, CaseIterable, Identifiable, Sendable {
    case gemini
    case minimax
    case deepseek

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .gemini: return "Gemini browser session"
        case .minimax: return "MiniMax M Plan API key"
        case .deepseek: return "DeepSeek API key"
        }
    }

    public var service: String { "UsageBar-\(rawValue)" }

    public var hint: String {
        switch self {
        case .gemini: return "Click Connect from Chrome to import automatically, or copy a GetUserQuotaSummary / ListAvailableModels cURL from antigravity.google.com/remote (or Cookie header). Stored in your login Keychain."
        case .minimax: return "Only M Plan keys return quota; a pay-as-you-go key shows “M Plan key required”."
        case .deepseek: return "DeepSeek shows prepaid balance, not a quota window."
        }
    }
}

public enum ProviderKeys {
    public static func load(_ kind: ProviderKeyKind) -> String? {
        let result = Shell.run("/usr/bin/security", ["find-generic-password", "-s", kind.service, "-w"])
        guard result.status == 0 else { return nil }
        let secret = String(decoding: result.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return secret.isEmpty ? nil : secret
    }

    public static func hasKey(_ kind: ProviderKeyKind) -> Bool {
        // Existence check without -w, so viewing Settings never prompts for access.
        return Shell.run("/usr/bin/security", ["find-generic-password", "-s", kind.service]).status == 0
    }

    @discardableResult
    public static func save(_ key: String, for kind: ProviderKeyKind) -> Bool {
        let secret: String
        if kind == .gemini {
            guard let cookies = GeminiWebClient.sessionCookies(from: key) else { return false }
            secret = cookies
        } else {
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return false }
            secret = trimmed
        }

        let hex = Data(secret.utf8).map { String(format: "%02x", $0) }.joined()
        let command = "add-generic-password -U -s \(kind.service) -a usagebar -X \(hex)\n"
        // `/usr/bin/security -i` splits stdin lines around 4096 bytes; refuse before deleting
        // any existing item so we never overwrite a valid credential with a truncated value.
        guard command.utf8.count <= 4000 else { return false }

        // Replace any legacy item (e.g. one created with a stale ad-hoc ACL) so
        // the Keychain entry is cleanly owned by /usr/bin/security.
        _ = Shell.run("/usr/bin/security", ["delete-generic-password", "-s", kind.service])

        let result = Shell.run("/usr/bin/security", ["-i"], stdin: Data(command.utf8))
        return result.status == 0
    }

    @discardableResult
    public static func delete(_ kind: ProviderKeyKind) -> Bool {
        let result = Shell.run("/usr/bin/security", ["delete-generic-password", "-s", kind.service])
        return result.status == 0 || result.status == 44
    }
}

import Foundation
import Security

/// Keys live only in the user's login Keychain, stored under services named
/// UsageBar-<provider>. Nothing here ever logs or persists a key elsewhere.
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
        case .gemini: return "Click Connect from Chrome to import your signed-in session automatically, or paste a copied Chrome batchexecute cURL / Cookie header. UsageBar keeps only the session cookies in your login Keychain."
        case .minimax: return "Only M Plan keys return quota; a pay-as-you-go key shows “M Plan key required”."
        case .deepseek: return "DeepSeek shows prepaid balance, not a quota window."
        }
    }
}

public enum ProviderKeys {
    private static var geminiQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: ProviderKeyKind.gemini.service,
            kSecAttrAccount as String: "usagebar"
        ]
    }

    public static func load(_ kind: ProviderKeyKind) -> String? {
        if kind == .gemini {
            var value: CFTypeRef?
            var query = geminiQuery
            query[kSecReturnData as String] = true
            guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess,
                  let data = value as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        }
        let result = Shell.run("/usr/bin/security", ["find-generic-password", "-s", kind.service, "-w"])
        guard result.status == 0 else { return nil }
        let secret = String(decoding: result.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return secret.isEmpty ? nil : secret
    }

    public static func hasKey(_ kind: ProviderKeyKind) -> Bool {
        if kind == .gemini { return SecItemCopyMatching(geminiQuery as CFDictionary, nil) == errSecSuccess }
        // Existence check without -w, so viewing Settings never prompts for access.
        return Shell.run("/usr/bin/security", ["find-generic-password", "-s", kind.service]).status == 0
    }

    @discardableResult
    public static func save(_ key: String, for kind: ProviderKeyKind) -> Bool {
        if kind == .gemini {
            guard let cookies = GeminiWebClient.sessionCookies(from: key) else { return false }
            let query = geminiQuery
            let value = [kSecValueData as String: Data(cookies.utf8)]
            let status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
            if status != errSecItemNotFound { return status == errSecSuccess }
            return SecItemAdd(query.merging(value) { _, new in new } as CFDictionary, nil) == errSecSuccess
        }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let result = Shell.run(
            "/usr/bin/security",
            ["add-generic-password", "-U", "-s", kind.service, "-a", "usagebar", "-w", trimmed]
        )
        return result.status == 0
    }

    @discardableResult
    public static func delete(_ kind: ProviderKeyKind) -> Bool {
        if kind == .gemini {
            let status = SecItemDelete(geminiQuery as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let result = Shell.run("/usr/bin/security", ["delete-generic-password", "-s", kind.service])
        return result.status == 0 || result.status == 44
    }
}

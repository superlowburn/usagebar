import Foundation

/// Keys live only in the user's login Keychain, stored under services named
/// UsageBar-<provider>. Nothing here ever logs or persists a key elsewhere.
public enum ProviderKeyKind: String, CaseIterable, Identifiable, Sendable {
    case minimax
    case deepseek

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .minimax: return "MiniMax M Plan API key"
        case .deepseek: return "DeepSeek API key"
        }
    }

    public var service: String { "UsageBar-\(rawValue)" }

    public var hint: String {
        switch self {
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
        Shell.run("/usr/bin/security", ["find-generic-password", "-s", kind.service]).status == 0
    }

    @discardableResult
    public static func save(_ key: String, for kind: ProviderKeyKind) -> Bool {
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
        let result = Shell.run("/usr/bin/security", ["delete-generic-password", "-s", kind.service])
        return result.status == 0 || result.status == 44
    }
}

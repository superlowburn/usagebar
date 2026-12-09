import Foundation

public struct QuotaWindow: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var usedPercent: Double
    public var windowSeconds: Int?
    public var resetsAt: Date?
    public var scope: String?
    /// Raw counts when an endpoint reports quota as amounts rather than a percentage.
    public var remaining: Int?
    public var limit: Int?

    public init(id: String, label: String, usedPercent: Double, windowSeconds: Int? = nil,
                resetsAt: Date? = nil, scope: String? = nil, remaining: Int? = nil, limit: Int? = nil) {
        self.id = id
        self.label = label
        self.usedPercent = usedPercent
        self.windowSeconds = windowSeconds
        self.resetsAt = resetsAt
        self.scope = scope
        self.remaining = remaining
        self.limit = limit
    }

    public var leftPercent: Double { max(0, min(100, 100 - usedPercent)) }

    public var displayLabel: String {
        if let scope, !scope.isEmpty { return "\(label) · \(scope)" }
        return label
    }
}

public struct PlanQuota: Codable, Sendable {
    public var provider: ProviderKind
    public var planName: String?
    public var windows: [QuotaWindow]
    public var fetchedAt: Date
    public var source: QuotaSource
    public var error: String?

    public init(provider: ProviderKind, planName: String?, windows: [QuotaWindow], fetchedAt: Date = Date(), source: QuotaSource, error: String? = nil) {
        self.provider = provider
        self.planName = Self.sanitizedBadgeName(planName)
        self.windows = windows
        self.fetchedAt = fetchedAt
        self.source = source
        self.error = error
    }

    /// Keeps short tier badges (e.g. "MAX", "PRO") while dropping explanatory prose
    /// from endpoints or older cached readings.
    public static func sanitizedBadgeName(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.count <= 24,
              !trimmed.contains(where: \.isNewline) else {
            return nil
        }
        return trimmed
    }

    /// The window with the least headroom left, which is what the question
    /// "how much quota do I have right now" really asks.
    public var tightest: QuotaWindow? {
        windows.min { $0.leftPercent < $1.leftPercent }
    }

    public var isLive: Bool {
        source == .live
    }

    public var hasWindows: Bool { !windows.isEmpty }

    /// A failed refresh keeps the last good reading instead of blanking the UI;
    /// the error explains that the numbers are stale.
    public func carrying(error: String?) -> PlanQuota {
        var copy = self
        copy.error = error
        return copy
    }
}

public enum QuotaCache {
    private static func key(_ kind: ProviderKind) -> String { "quotaCache.\(kind.rawValue)" }

    public static func load(_ kind: ProviderKind) -> PlanQuota? {
        guard let data = UserDefaults.standard.data(forKey: key(kind)),
              var decoded = try? JSONDecoder().decode(PlanQuota.self, from: data) else {
            return nil
        }
        decoded.planName = PlanQuota.sanitizedBadgeName(decoded.planName)
        return decoded
    }

    public static func save(_ quota: PlanQuota) {
        guard quota.hasWindows, let data = try? JSONEncoder().encode(quota) else { return }
        UserDefaults.standard.set(data, forKey: key(quota.provider))
    }

    public static func remove(_ kind: ProviderKind) {
        UserDefaults.standard.removeObject(forKey: key(kind))
    }
}

public enum QuotaSource: String, Codable, Equatable, Sendable {
    case live
    case localLog
    case unavailable

    public var label: String {
        switch self {
        case .live: return "live"
        case .localLog: return "local log"
        case .unavailable: return "unavailable"
        }
    }
}

public enum WindowLabel {
    public static func label(forSeconds seconds: Int?) -> String {
        guard let seconds, seconds > 0 else { return "Window" }
        if seconds <= 6 * 3600 { return "5-hour" }
        if seconds <= 8 * 86400 { return "Weekly" }
        return "\(seconds / 86400)-day"
    }
}

/// Parsers for the two first-party usage payloads. They take raw bytes and
/// return numbers only, so nothing token-like survives into the UI or logs.
public enum QuotaParsing {
    public static func claudeUsage(_ data: Data) -> (windows: [QuotaWindow], planHint: String?) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ([], nil)
        }
        let known: [(key: String, label: String, scope: String?)] = [
            ("five_hour", "5-hour", nil),
            ("seven_day", "Weekly", nil),
            ("seven_day_opus", "Weekly", "Opus"),
            ("seven_day_sonnet", "Weekly", "Sonnet"),
            ("seven_day_cowork", "Weekly", "Cowork")
        ]
        var windows: [QuotaWindow] = []
        for entry in known {
            guard let window = root[entry.key] as? [String: Any] else { continue }
            guard let utilization = number(window["utilization"]) else { continue }
            let resets = (window["resets_at"] as? String).flatMap { ISOClock.date(from: $0) }
            windows.append(QuotaWindow(
                id: entry.key,
                label: entry.label,
                usedPercent: utilization,
                windowSeconds: entry.key == "five_hour" ? 5 * 3600 : 7 * 86400,
                resetsAt: resets,
                scope: entry.scope
            ))
        }
        return (windows, nil)
    }

    public static func codexUsage(_ data: Data) -> (windows: [QuotaWindow], plan: String?, error: String?) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ([], nil, "response was not JSON")
        }
        let plan = root["plan_type"] as? String
        guard let limit = root["rate_limit"] as? [String: Any] else {
            return ([], plan, "no rate_limit in response")
        }
        var windows: [QuotaWindow] = []
        let pairs: [(key: String, id: String)] = [
            ("primary_window", "primary"),
            ("secondary_window", "secondary")
        ]
        for pair in pairs {
            guard let window = limit[pair.key] as? [String: Any],
                  let used = number(window["used_percent"]) else { continue }
            let seconds = Int(number(window["limit_window_seconds"]) ?? 0)
            var resets: Date?
            if let resetAt = number(window["reset_at"]), resetAt > 0 {
                resets = Date(timeIntervalSince1970: resetAt)
            } else if let after = number(window["reset_after_seconds"]), after > 0 {
                resets = Date(timeIntervalSinceNow: after)
            }
            windows.append(QuotaWindow(
                id: pair.id,
                label: WindowLabel.label(forSeconds: seconds),
                usedPercent: used,
                windowSeconds: seconds > 0 ? seconds : nil,
                resetsAt: resets
            ))
        }
        return (windows, plan, windows.isEmpty ? "no utilisation windows in response" : nil)
    }

    private static func number(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber { return n.doubleValue }
        return nil
    }

    /// Codex rollouts carry the same shape the live endpoint returns; used as a
    /// fallback when the live call fails.
    public static func codexFallback(from reading: QuotaReading) -> PlanQuota {
        PlanQuota(
            provider: .codex,
            planName: reading.planType,
            windows: [QuotaWindow(
                id: "primary",
                label: WindowLabel.label(forSeconds: reading.windowMinutes * 60),
                usedPercent: reading.usedPercent,
                windowSeconds: reading.windowMinutes * 60,
                resetsAt: reading.resetsAt
            )],
            fetchedAt: reading.capturedAt ?? Date(),
            source: .localLog
        )
    }
}

public enum Countdown {
    /// "2h 14m", "3d 4h", "45s", "due"
    public static func short(until date: Date, now: Date = Date()) -> String {
        let seconds = Int(date.timeIntervalSince(now))
        if seconds <= 0 { return "due" }
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m" }
        if seconds < 86400 { return "\(seconds / 3600)h \((seconds % 3600) / 60)m" }
        return "\(seconds / 86400)d \((seconds % 86400) / 3600)h"
    }
}

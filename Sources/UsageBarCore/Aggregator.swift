import Foundation

public struct UsageSnapshot: Sendable {
    public var activities: [ProviderKind: ProviderActivity] = [:]
    public var quotas: [ProviderKind: PlanQuota] = [:]
    public var localQuotaSnapshot: QuotaReading?
    public var scannedAt: Date?
    public var duration: TimeInterval = 0
    public var didFullScan: Bool = false
    public var fileCount: Int = 0
    public var error: String?

    public init() {}
}

public enum Aggregator {
    public static func totals(
        for kind: ProviderKind,
        activity: ProviderActivity?,
        pricing: Pricing,
        period: Period,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ProviderTotals {
        let activity = activity ?? ProviderActivity()
        var tokens = TokenCounts()
        var cost = 0.0
        var byModel: [String: TokenCounts] = [:]

        for (key, counts) in activity.buckets {
            guard period.includes(day: key.day, now: now, calendar: calendar) else { continue }
            tokens.add(counts)
            var modelCounts = byModel[key.model] ?? TokenCounts()
            modelCounts.add(counts)
            byModel[key.model] = modelCounts
        }

        var models: [ModelUsage] = []
        for (model, modelTokens) in byModel {
            let result = pricing.cost(of: modelTokens, model: model)
            cost += result.cost
            models.append(ModelUsage(model: model, tokens: modelTokens, cost: result.cost, priced: result.exact))
        }
        models.sort { $0.cost == $1.cost ? $0.tokens.total > $1.tokens.total : $0.cost > $1.cost }

        let availability: Availability = activity.sourceFiles == 0 ? .idle : .available

        var note: String?
        if activity.sourceFiles > 0 && tokens.isEmpty {
            note = "No activity in this range"
        }

        return ProviderTotals(
            kind: kind,
            availability: availability,
            tokens: tokens,
            cost: cost,
            models: models,
            note: note
        )
    }

    public static func unpricedModels(_ totals: [ProviderTotals]) -> [String] {
        var names = Set<String>()
        for provider in totals {
            for model in provider.models where !model.priced {
                names.insert(model.model)
            }
        }
        return names.sorted()
    }

    public static func combined(_ totals: [ProviderTotals]) -> (cost: Double, tokens: TokenCounts, available: Int, total: Int) {
        var cost = 0.0
        var tokens = TokenCounts()
        var available = 0
        for provider in totals where provider.availability.isAvailable {
            available += 1
            cost += provider.cost
            tokens.add(provider.tokens)
        }
        return (cost, tokens, available, totals.count)
    }
}

public enum QuotaSummary {
    /// Compact window tag for the menu bar: "7d", "5h", "7d·Opus".
    public static func tag(_ window: QuotaWindow) -> String {
        var base: String
        switch window.label {
        case "5-hour": base = "5h"
        case "Weekly": base = "7d"
        default:
            if let seconds = window.windowSeconds {
                base = seconds % 86400 == 0 ? "\(seconds / 86400)d" : "\(seconds / 3600)h"
            } else {
                base = "?"
            }
        }
        if let scope = window.scope, !scope.isEmpty {
            base += "·" + scope
        }
        return base
    }

    public static func percentText(_ left: Double) -> String {
        left < 10 ? String(format: "%.1f%%", left) : String(format: "%.0f%%", left)
    }

    public static func menuBarText(claude: PlanQuota?, codex: PlanQuota?, gemini: PlanQuota? = nil) -> String {
        var parts: [String] = []
        for (letter, quota) in [("C", claude), ("X", codex), ("G", gemini)] {
            guard let quota, let window = quota.tightest else { continue }
            parts.append("\(letter) \(tag(window)) \(percentText(window.leftPercent))")
        }
        if parts.isEmpty { return "—" }
        return parts.joined(separator: " · ")
    }

    public static func tooltip(claude: PlanQuota?, codex: PlanQuota?, gemini: PlanQuota? = nil) -> String {
        var lines: [String] = ["UsageBar — quota left"]
        for quota in [claude, codex, gemini].compactMap({ $0 }) {
            if quota.provider == .gemini && quota.error == GeminiWebClient.missingSession { continue }
            let plan = quota.planName.map { " (\($0))" } ?? ""
            lines.append("\(quota.provider.displayName)\(plan):")
            for window in quota.windows {
                let reset = window.resetsAt.map { "resets in \(Countdown.short(until: $0))" } ?? "reset unknown"
                lines.append("  \(window.displayLabel): \(percentText(window.leftPercent)) left, \(reset)")
            }
            if let error = quota.error { lines.append("  \(error)") }
        }
        return lines.joined(separator: "\n")
    }
}

public enum Format {
    public static func money(_ value: Double, symbol: String = "$") -> String {
        if value == 0 { return symbol + "0.00" }
        if value < 0.01 { return String(format: "%@%.4f", symbol, value) }
        if value < 100 { return String(format: "%@%.2f", symbol, value) }
        return String(format: "%@%.0f", symbol, value)
    }

    public static func tokens(_ value: Int) -> String {
        let n = Double(value)
        switch value {
        case ..<1_000: return "\(value)"
        case ..<1_000_000: return String(format: "%.1fK", n / 1_000)
        case ..<1_000_000_000: return String(format: "%.2fM", n / 1_000_000)
        default: return String(format: "%.2fB", n / 1_000_000_000)
        }
    }

    public static func exactTokens(_ value: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    public static func relative(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "never" }
        let seconds = Int(now.timeIntervalSince(date))
        if seconds < 10 { return "just now" }
        if seconds < 60 { return "\(seconds)s ago" }
        if seconds < 3600 { return "\(seconds / 60)m ago" }
        if seconds < 86400 { return "\(seconds / 3600)h ago" }
        return "\(seconds / 86400)d ago"
    }
}

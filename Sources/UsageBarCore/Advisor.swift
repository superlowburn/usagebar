import Foundation

public struct Advisor: Codable {
    public enum Work: String, Codable, CaseIterable {
        case quick = "Quick task", everyday = "Everyday", deep = "Deep reasoning"
    }
    public enum Effort: String, Codable, CaseIterable {
        case low = "Low", medium = "Medium", high = "High", none = "Hide"
    }
    public enum Metric: String, Codable, CaseIterable {
        case left = "Remaining", reset = "Reset in", both = "Both", signal = "Status"
    }
    public var task: Work = .everyday
    public var pins: [ProviderKind] = []
    public var metrics: [ProviderKind: Metric] = [:]
    public var paused: [ProviderKind: Date] = [:]
    private var favorites: [Work: ProviderKind] = [:]
    private var modelChoices: [Work: [ProviderKind: String]] = [:]
    private var effortChoices: [Work: [ProviderKind: Effort]] = [:]

    public init() {}

    public var favorite: ProviderKind? {
        get { favorites[task] }
        set { favorites[task] = newValue }
    }
    public var models: [ProviderKind: String] {
        get { modelChoices[task] ?? [:] }
        set { modelChoices[task] = newValue }
    }
    public var efforts: [ProviderKind: Effort] {
        get { effortChoices[task] ?? [:] }
        set { effortChoices[task] = newValue }
    }

    public func onBreak(_ kind: ProviderKind, now: Date) -> Bool {
        (paused[kind] ?? .distantPast) > now
    }

    public func ranked(_ rows: [Glance], now: Date) -> [Glance] {
        func rank(_ row: Glance) -> (Int, Int, Int, Int, Double) {
            (row.id.isSubscription ? 0 : 1, row.alert == nil ? 0 : 1,
             row.performance == nil ? 0 : 1, row.id == favorite ? 0 : 1, -(row.left ?? 0))
        }
        return rows.filter { row in
            !row.stale && !row.degraded && !onBreak(row.id, now: now) &&
                ((row.left ?? 0) > 0 || row.prepaidAvailable)
        }.sorted { rank($0) < rank($1) }
    }

    public func suggestion(_ kind: ProviderKind, models recent: [String]) -> String {
        let families: [Work: [String]] = [.quick: ["haiku", "mini", "flash", "lite", "nano"],
                                         .everyday: ["sonnet"], .deep: ["opus", "pro", "reasoner"]]
        let names = recent.filter { !$0.isEmpty && $0.lowercased() != "unknown" }
        let match = names.first { name in families[task, default: []].contains { name.lowercased().contains($0) } }
        let custom = models[kind]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let model = custom.isEmpty ? match ?? names.first ?? "Provider default" : custom
        let automatic: Effort = kind == .codex ? (task == .quick ? .low : task == .deep ? .high : .medium) : .none
        let effort = efforts[kind] ?? automatic
        return effort == .none ? model : "\(model) · \(effort.rawValue)"
    }

    public func pinText(_ rows: [Glance], now: Date) -> String {
        pins.compactMap { kind -> String? in
            guard let row = rows.first(where: { $0.id == kind }) else { return nil }
            let tag = kind == .codex ? "X" : String(kind.displayName.prefix(1))
            if row.stale || row.value == "—" { return tag + (row.retrying ? " …" : " ?") }
            let value = row.value.replacingOccurrences(of: " left", with: "")
            let reset = row.reset.map { Countdown.short(until: $0, now: now).replacingOccurrences(of: "h 0m", with: "h") }
            switch metrics[kind] ?? .left {
            case .left: return "\(tag) \(value)"
            case .reset: return "\(tag) \(reset ?? "—")"
            case .both: return "\(tag) \(value)" + (reset.map { " / " + $0 } ?? "")
            case .signal: return tag + (row.alert != nil || row.performance != nil ? " !" : " ✓")
            }
        }.joined(separator: " · ")
    }
}

import Foundation

public struct TokenCounts: Codable, Hashable, Sendable {
    public var input: Int
    public var output: Int
    public var cacheRead: Int
    public var cacheWrite: Int

    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
    }

    public var total: Int { input + output + cacheRead + cacheWrite }
    public var isEmpty: Bool { total == 0 }

    public mutating func add(_ other: TokenCounts) {
        input += other.input
        output += other.output
        cacheRead += other.cacheRead
        cacheWrite += other.cacheWrite
    }

    public static func + (lhs: TokenCounts, rhs: TokenCounts) -> TokenCounts {
        var out = lhs
        out.add(rhs)
        return out
    }

    // Compact keys keep the on-disk rollup cache small.
    enum CodingKeys: String, CodingKey {
        case input = "i"
        case output = "o"
        case cacheRead = "cr"
        case cacheWrite = "cw"
    }
}

public struct BucketKey: Hashable, Codable, Sendable {
    public var model: String
    public var day: String

    public init(model: String, day: String) {
        self.model = model
        self.day = day
    }

    public init?(serialized: String) {
        guard let sep = serialized.lastIndex(of: "|") else { return nil }
        self.model = String(serialized[serialized.startIndex..<sep])
        self.day = String(serialized[serialized.index(after: sep)...])
    }

    public var serialized: String { "\(model)|\(day)" }
}

public enum ProviderKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case claude
    case codex
    case minimax
    case deepseek

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .minimax: return "MiniMax"
        case .deepseek: return "DeepSeek"
        }
    }

    /// Claude and Codex expose 5-hour/weekly subscription windows; MiniMax has M
    /// Plan windows; DeepSeek is a prepaid balance.
    public var isSubscription: Bool { self == .claude || self == .codex || self == .minimax }
}

public enum Period: String, CaseIterable, Identifiable, Sendable {
    case today
    case week
    case month
    case all

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .today: return "Today"
        case .week: return "7 days"
        case .month: return "30 days"
        case .all: return "All time"
        }
    }

    /// Earliest local day (as "yyyy-MM-dd") that counts, or nil for all time.
    public func cutoffDay(now: Date = Date(), calendar: Calendar = .current) -> String? {
        switch self {
        case .all: return nil
        case .today: return DayStamp.string(for: now, calendar: calendar)
        case .week: return DayStamp.string(for: calendar.date(byAdding: .day, value: -6, to: now) ?? now, calendar: calendar)
        case .month: return DayStamp.string(for: calendar.date(byAdding: .day, value: -29, to: now) ?? now, calendar: calendar)
        }
    }

    public func includes(day: String, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let cutoff = cutoffDay(now: now, calendar: calendar) else { return true }
        return day >= cutoff
    }
}

public enum DayStamp {
    public static func string(for date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public static func date(from day: String, calendar: Calendar = .current) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var c = DateComponents()
        c.year = parts[0]
        c.month = parts[1]
        c.day = parts[2]
        return calendar.date(from: c)
    }
}

public enum Availability: Equatable, Sendable {
    /// A readable local source exists and holds usage records.
    case available
    /// A source exists but nothing is recorded for this period.
    case idle
    /// No readable source on this machine. Never render as zero.
    case unavailable(String)

    public var isAvailable: Bool {
        switch self {
        case .available, .idle: return true
        case .unavailable: return false
        }
    }
}

public struct ModelUsage: Identifiable, Hashable, Sendable {
    public var model: String
    public var tokens: TokenCounts
    public var cost: Double
    public var priced: Bool

    public var id: String { model }
}

public struct ProviderTotals: Identifiable, Sendable {
    public var kind: ProviderKind
    public var availability: Availability
    public var tokens: TokenCounts
    public var cost: Double
    public var models: [ModelUsage]
    public var note: String?

    public var id: ProviderKind { kind }

    public var hasActivity: Bool { !tokens.isEmpty }
}

public struct QuotaReading: Codable, Equatable, Sendable {
    public var usedPercent: Double
    public var windowMinutes: Int
    public var resetsAt: Date?
    public var planType: String?
    public var capturedAt: Date?
}

/// One provider's raw activity, flattened from the rollup cache.
public struct ProviderActivity: Sendable {
    public var buckets: [BucketKey: TokenCounts]
    public var sourceFiles: Int
    public var lastRecordAt: Date?

    public init(buckets: [BucketKey: TokenCounts] = [:], sourceFiles: Int = 0, lastRecordAt: Date? = nil) {
        self.buckets = buckets
        self.sourceFiles = sourceFiles
        self.lastRecordAt = lastRecordAt
    }
}

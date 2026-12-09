import Foundation

public struct FileRecord: Codable, Sendable {
    public var size: Int64
    public var mtime: Double
    public var offset: Int64
    public var buckets: [String: TokenCounts]
    public var currentModel: String?
    public var lastRecordAt: Double?

    public init(size: Int64, mtime: Double, offset: Int64, buckets: [String: TokenCounts] = [:], currentModel: String? = nil, lastRecordAt: Double? = nil) {
        self.size = size
        self.mtime = mtime
        self.offset = offset
        self.buckets = buckets
        self.currentModel = currentModel
        self.lastRecordAt = lastRecordAt
    }

    enum CodingKeys: String, CodingKey {
        case size, mtime, offset, buckets, currentModel = "model", lastRecordAt = "last"
    }
}

public struct RollupCache: Codable, Sendable {
    /// Bumped whenever parsing rules change, which forces a full rescan.
    public static let currentVersion = 4

    public var version: Int
    public var files: [String: FileRecord]
    public var seen: [String]
    public var codexQuota: QuotaReading?
    public var scannedAt: Date?

    public init(version: Int = RollupCache.currentVersion,
                files: [String: FileRecord] = [:],
                seen: [String] = [],
                codexQuota: QuotaReading? = nil,
                scannedAt: Date? = nil) {
        self.version = version
        self.files = files
        self.seen = seen
        self.codexQuota = codexQuota
        self.scannedAt = scannedAt
    }

    enum CodingKeys: String, CodingKey {
        case version, files, seen, codexQuota = "quota", scannedAt = "at"
    }

    public static func load(from url: URL = Paths.cacheFile) -> RollupCache? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(RollupCache.self, from: data)
    }

    public func save(to url: URL = Paths.cacheFile) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(self)
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            NSLog("UsageBar: could not save rollup cache: \(error)")
        }
    }
}

public enum StableHash {
    public static func fnv1a(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return hash
    }
}

public enum ISOClock {
    private static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    public static func date(from string: String) -> Date? {
        if let d = withFraction.date(from: string) { return d }
        return plain.date(from: string)
    }
}

/// Resolves ISO timestamps to local calendar days, memoised on the minute so a
/// full scan does not format tens of thousands of dates.
public struct DayBucketer {
    private var memo: [String: String] = [:]
    private let calendar: Calendar

    public init(calendar: Calendar = .current) {
        self.calendar = calendar
    }

    public mutating func day(for timestamp: String) -> String? {
        guard timestamp.count >= 16 else { return nil }
        let key = String(timestamp.prefix(16))
        if let hit = memo[key] { return hit }
        guard let date = ISOClock.date(from: timestamp) else { return nil }
        let day = DayStamp.string(for: date, calendar: calendar)
        memo[key] = day
        return day
    }
}

public struct ClaudeRecord: Sendable {
    public var key: UInt64
    public var model: String
    public var timestamp: String
    public var tokens: TokenCounts
}

public enum ClaudeLog {
    public static let marker = "\"usage\""

    /// Parses one assistant record. Returns nil for lines with no usage.
    public static func record(fromLine line: String) -> ClaudeRecord? {
        guard line.contains(marker) else { return nil }
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        guard let message = object["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let timestamp = object["timestamp"] as? String else { return nil }
        let model = (message["model"] as? String) ?? (object["requestedModel"] as? String) ?? "unknown"
        guard model != "<synthetic>" else { return nil }

        let tokens = TokenCounts(
            input: intValue(usage["input_tokens"]),
            output: intValue(usage["output_tokens"]),
            cacheRead: intValue(usage["cache_read_input_tokens"]),
            cacheWrite: intValue(usage["cache_creation_input_tokens"])
        )
        guard !tokens.isEmpty else { return nil }

        let messageID = (message["id"] as? String) ?? (object["requestId"] as? String) ?? timestamp
        let block = intValue(object["apiBlockIndex"])
        let key = StableHash.fnv1a("\(messageID)#\(block)")
        return ClaudeRecord(key: key, model: model, timestamp: timestamp, tokens: tokens)
    }

    private static func intValue(_ value: Any?) -> Int {
        if let n = value as? Int { return n }
        if let n = value as? Double { return Int(n) }
        if let n = value as? NSNumber { return n.intValue }
        return 0
    }
}

public enum CodexEvent: Sendable {
    case context(model: String)
    case tokens(model: String, tokens: TokenCounts, timestamp: String, quota: QuotaReading?)
}

public enum CodexLog {
    public static let tokenMarker = "\"token_count\""
    public static let contextMarker = "\"turn_context\""

    public static func event(fromLine line: String) -> CodexEvent? {
        let hasTokens = line.contains(tokenMarker)
        let hasContext = line.contains(contextMarker)
        guard hasTokens || hasContext else { return nil }
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String,
              let payload = object["payload"] as? [String: Any] else { return nil }

        if type == "turn_context", let model = payload["model"] as? String {
            return .context(model: model)
        }
        guard type == "event_msg", (payload["type"] as? String) == "token_count",
              let info = payload["info"] as? [String: Any],
              let last = info["last_token_usage"] as? [String: Any],
              let timestamp = object["timestamp"] as? String else { return nil }

        let tokens = TokenCounts(
            input: intValue(last["input_tokens"]),
            output: intValue(last["output_tokens"]),
            cacheRead: intValue(last["cached_input_tokens"]),
            cacheWrite: intValue(last["cache_write_input_tokens"])
        )
        let model = (payload["model"] as? String) ?? "unknown"
        return .tokens(model: model, tokens: tokens, timestamp: timestamp, quota: quota(from: payload["rate_limits"]))
    }

    public static func quota(from raw: Any?) -> QuotaReading? {
        guard let limits = raw as? [String: Any],
              let primary = limits["primary"] as? [String: Any],
              let used = primary["used_percent"] as? Double else { return nil }
        let resets = (primary["resets_at"] as? Double).map { Date(timeIntervalSince1970: $0) }
            ?? (primary["resets_at"] as? Int).map { Date(timeIntervalSince1970: TimeInterval($0)) }
        return QuotaReading(
            usedPercent: used,
            windowMinutes: intValue(primary["window_minutes"]),
            resetsAt: resets,
            planType: limits["plan_type"] as? String,
            capturedAt: nil
        )
    }

    private static func intValue(_ value: Any?) -> Int {
        if let n = value as? Int { return n }
        if let n = value as? Double { return Int(n) }
        if let n = value as? NSNumber { return n.intValue }
        return 0
    }
}

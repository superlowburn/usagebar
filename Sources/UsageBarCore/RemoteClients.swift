import Foundation

public typealias HTTPTransport = @Sendable (URLRequest) async -> (Data, URLResponse?)

public enum HTTPLive {
    public static let transport: HTTPTransport = { request in
        do {
            let (data, response) = try await HTTP.session.data(for: request)
            return (data, response)
        } catch {
            return (Data(), nil)
        }
    }
}

// MARK: - MiniMax

/// MiniMax M Plan quota. The documented route is /v1/token_plan/remains with the
/// older /v1/coding_plan/remains as fallback. Field names are read defensively
/// because their meaning differs from what they sound like: the
/// `*_usage_count` fields carry the REMAINING quota, while `*_total_count` is the
/// window limit, so percent-left is computed from what the numbers actually are.
public enum MiniMaxClient {
    public static let tokenPlanURL = URL(string: "https://www.minimax.io/v1/token_plan/remains")!
    public static let codingPlanURL = URL(string: "https://www.minimax.io/v1/coding_plan/remains")!

    public static func fetch(key: String?, transport: HTTPTransport = HTTPLive.transport) async -> PlanQuota {
        guard let key, !key.isEmpty else {
            return PlanQuota(provider: .minimax, planName: nil, windows: [], source: .unavailable,
                             error: "Add key in Settings")
        }
        var lastReason = "Network unavailable"
        for url in [tokenPlanURL, codingPlanURL] {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.timeoutInterval = 15
            let (data, response) = await transport(request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 404 {
                lastReason = "M Plan quota route not found (HTTP 404)"
                continue
            }
            if status == 401 || status == 403 {
                return PlanQuota(provider: .minimax, planName: nil, windows: [], source: .unavailable,
                                 error: "Key rejected (HTTP \(status)) — M Plan key required")
            }
            if status == 400 {
                return PlanQuota(provider: .minimax, planName: nil, windows: [], source: .unavailable,
                                 error: "Key rejected (HTTP 400) — M Plan key required")
            }
            if status == 0 {
                return PlanQuota(provider: .minimax, planName: nil, windows: [], source: .unavailable,
                                 error: "Network unavailable")
            }
            guard status == 200 else {
                return PlanQuota(provider: .minimax, planName: nil, windows: [], source: .unavailable,
                                 error: "MiniMax endpoint error — HTTP \(status)")
            }
            let parsed = MiniMaxParsing.parse(data)
            if let message = parsed.error, parsed.windows.isEmpty {
                return PlanQuota(provider: .minimax, planName: parsed.plan, windows: [], source: .unavailable,
                                 error: message)
            }
            return PlanQuota(provider: .minimax, planName: parsed.plan, windows: parsed.windows,
                             source: .live, error: parsed.error)
        }
        return PlanQuota(provider: .minimax, planName: nil, windows: [], source: .unavailable, error: lastReason)
    }
}

public enum MiniMaxParsing {
    public struct Result {
        public var windows: [QuotaWindow]
        public var plan: String?
        public var error: String?
    }

    public static func parse(_ data: Data) -> Result {
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            return Result(windows: [], plan: nil, error: "Response was not JSON")
        }
        var leaves: [(path: String, value: Double)] = []
        var strings: [(path: String, value: String)] = []
        flatten(root, path: "", numbers: &leaves, strings: &strings)

        if let code = leaves.first(where: { $0.path.lowercased().hasSuffix("status_code") }), code.value != 0 {
            let message = strings.first { $0.path.lowercased().contains("status_msg") }?.value
            return Result(windows: [], plan: nil,
                          error: "MiniMax API error \(Int(code.value))\(message.map { ": \($0)" } ?? "")")
        }

        let notCounts = ["time", "end", "reset", "expire", "at", "seconds"]

        func number(_ containing: [String], excluding: [String] = []) -> (path: String, value: Double)? {
            leaves.first { leaf in
                let path = leaf.path.lowercased()
                return containing.allSatisfy { path.contains($0) }
                    && (excluding + notCounts).allSatisfy { !path.contains($0) }
            }
        }

        func window(scope: String, remainingKeys: [String], totalKeys: [String]) -> QuotaWindow? {
            let candidates = [remainingKeys, remainingKeys.dropLast() + ["remain"], remainingKeys.dropLast() + ["remain_count"]]
            var remaining: (path: String, value: Double)?
            for candidate in candidates {
                if let found = number(Array(candidate)), found.value >= 0 {
                    remaining = found
                    break
                }
            }
            guard let remaining else { return nil }
            let total = number(totalKeys)?.value
            var usedPercent: Double
            var limit: Int?
            if let total, total > 0 {
                var leftRatio = remaining.value / total
                if leftRatio > 1.001 {
                    // The field is larger than its own total: it reports consumption.
                    leftRatio = 1 - (remaining.value / total)
                }
                leftRatio = min(max(leftRatio, 0), 1)
                usedPercent = (1 - leftRatio) * 100
                limit = Int(total)
            } else {
                usedPercent = 0
            }
            let resets = resetTime(containing: Array(remainingKeys.prefix(1)), numbers: leaves)
            return QuotaWindow(
                id: remainingKeys.joined(separator: "_"),
                label: scope,
                usedPercent: usedPercent,
                windowSeconds: scope == "5-hour" ? 5 * 3600 : 7 * 86400,
                resetsAt: resets,
                scope: nil,
                remaining: Int(remaining.value),
                limit: limit
            )
        }

        var windows: [QuotaWindow] = []
        if let interval = window(
            scope: "5-hour",
            remainingKeys: ["interval", "usage"],
            totalKeys: ["interval", "total"]
        ) {
            windows.append(interval)
        } else if let interval = window(
            scope: "5-hour",
            remainingKeys: ["five", "hour"],
            totalKeys: ["five", "hour", "total"]
        ) {
            windows.append(interval)
        }
        if let weekly = window(
            scope: "Weekly",
            remainingKeys: ["weekly", "usage"],
            totalKeys: ["weekly", "total"]
        ) ?? window(
            scope: "Weekly",
            remainingKeys: ["weekly"],
            totalKeys: ["weekly", "total"]
        ) {
            windows.append(weekly)
        }

        let plan = strings.first { leaf in
            let path = leaf.path.lowercased()
            return (path.contains("plan") || path.contains("tier") || path.contains("package"))
                && !path.contains("status")
        }?.value

        if windows.isEmpty {
            let names = leaves.map(\.path).prefix(8).joined(separator: ", ")
            return Result(windows: [], plan: plan,
                          error: "Response shape not recognised (fields: \(names.isEmpty ? "none" : names))")
        }
        return Result(windows: windows, plan: plan?.uppercased(), error: nil)
    }

    private static func resetTime(containing: [String], numbers: [(path: String, value: Double)]) -> Date? {
        let candidates = numbers.filter { leaf in
            let path = leaf.path.lowercased()
            return containing.allSatisfy { path.contains($0) }
                && (path.contains("end") || path.contains("reset") || path.contains("expire"))
        }
        guard let value = candidates.first?.value, value > 0 else { return nil }
        // MiniMax reports epoch milliseconds in most responses; accept seconds too.
        return value > 1_000_000_000_000
            ? Date(timeIntervalSince1970: value / 1000)
            : Date(timeIntervalSince1970: value)
    }

    private static func flatten(
        _ node: Any,
        path: String,
        numbers: inout [(path: String, value: Double)],
        strings: inout [(path: String, value: String)]
    ) {
        if let dict = node as? [String: Any] {
            for (key, value) in dict {
                flatten(value, path: path.isEmpty ? key : "\(path).\(key)", numbers: &numbers, strings: &strings)
            }
        } else if let array = node as? [Any] {
            for value in array { flatten(value, path: path, numbers: &numbers, strings: &strings) }
        } else if let number = node as? NSNumber, !(number is Bool) {
            numbers.append((path, number.doubleValue))
        } else if let string = node as? String {
            strings.append((path, string))
        }
    }
}

// MARK: - DeepSeek

public struct BalanceReading: Codable, Sendable {
    public var total: Double
    public var currency: String
    public var granted: Double
    public var toppedUp: Double
    public var isAvailable: Bool
    public var fetchedAt: Date
    public var error: String?

    public init(total: Double, currency: String, granted: Double, toppedUp: Double,
                isAvailable: Bool, fetchedAt: Date, error: String? = nil) {
        self.total = total
        self.currency = currency
        self.granted = granted
        self.toppedUp = toppedUp
        self.isAvailable = isAvailable
        self.fetchedAt = fetchedAt
        self.error = error
    }

    public var symbol: String { currency.uppercased() == "USD" ? "$" : currency.uppercased() + " " }
    public var isLastReading: Bool { error?.hasSuffix(" — showing last reading") == true }

    public func preservingLastReading(_ previous: BalanceReading?) -> BalanceReading {
        guard let error, var previous, previous.error == nil || previous.isLastReading else { return self }
        previous.error = error + " — showing last reading"
        previous.isAvailable = false
        return previous
    }
}

public struct BurnEstimate: Sendable {
    public var perDay: Double
    public var daysLeft: Double?
    public var windowDays: Int

    public init(perDay: Double, daysLeft: Double?, windowDays: Int) {
        self.perDay = perDay
        self.daysLeft = daysLeft
        self.windowDays = windowDays
    }
}

public enum DeepSeekClient {
    public static let balanceURL = URL(string: "https://api.deepseek.com/user/balance")!

    public static func fetch(key: String?, transport: HTTPTransport = HTTPLive.transport, now: Date = Date()) async -> BalanceReading? {
        guard let key, !key.isEmpty else { return nil }
        var request = URLRequest(url: balanceURL)
        request.httpMethod = "GET"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15
        let (data, response) = await transport(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200:
            return parse(data, now: now)
        case 401, 403:
            return BalanceReading(total: 0, currency: "USD", granted: 0, toppedUp: 0, isAvailable: false,
                                  fetchedAt: now, error: "Key rejected (HTTP \(status))")
        case 0:
            return BalanceReading(total: 0, currency: "USD", granted: 0, toppedUp: 0, isAvailable: false,
                                  fetchedAt: now, error: "Network unavailable")
        default:
            return BalanceReading(total: 0, currency: "USD", granted: 0, toppedUp: 0, isAvailable: false,
                                  fetchedAt: now, error: "Balance endpoint error — HTTP \(status)")
        }
    }

    public static func parse(_ data: Data, now: Date = Date()) -> BalanceReading {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return BalanceReading(total: 0, currency: "USD", granted: 0, toppedUp: 0, isAvailable: false,
                                  fetchedAt: now, error: "Response was not JSON")
        }
        let available = (root["is_available"] as? Bool) ?? false
        let infos = (root["balance_infos"] as? [[String: Any]]) ?? []
        guard let first = infos.first, let total = decimal(first["total_balance"]) else {
            return BalanceReading(total: 0, currency: "USD", granted: 0, toppedUp: 0, isAvailable: available,
                                  fetchedAt: now, error: "No balance_infos in response")
        }
        return BalanceReading(
            total: total,
            currency: (first["currency"] as? String) ?? "USD",
            granted: decimal(first["granted_balance"]) ?? 0,
            toppedUp: decimal(first["topped_up_balance"]) ?? 0,
            isAvailable: available,
            fetchedAt: now,
            error: available ? nil : "Account reports balance unavailable"
        )
    }

    private static func decimal(_ value: Any?) -> Double? {
        if let s = value as? String { return Double(s) }
        if let d = value as? Double { return d }
        if let n = value as? NSNumber { return n.doubleValue }
        return nil
    }
}

/// One balance reading per day, kept locally so a burn rate and a days-left
/// estimate can be shown. Never stores the key.
public struct BalanceHistory: Codable, Sendable {
    public struct Entry: Codable, Sendable {
        public var day: String
        public var total: Double
        public var currency: String
    }

    public var entries: [Entry]

    public init(entries: [Entry] = []) {
        self.entries = entries
    }

    public static var fileURL: URL { Paths.supportDirectory.appendingPathComponent("deepseek-balance.json") }

    public static func load() -> BalanceHistory {
        guard let data = try? Data(contentsOf: fileURL),
              let history = try? JSONDecoder().decode(BalanceHistory.self, from: data) else {
            return BalanceHistory()
        }
        return history
    }

    public func save() {
        try? FileManager.default.createDirectory(at: Paths.supportDirectory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(self) {
            try? data.write(to: Self.fileURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.fileURL.path)
        }
    }

    public mutating func record(_ reading: BalanceReading, now: Date = Date()) {
        guard reading.error == nil else { return }
        let day = DayStamp.string(for: now)
        if let index = entries.firstIndex(where: { $0.day == day }) {
            entries[index] = Entry(day: day, total: reading.total, currency: reading.currency)
        } else {
            entries.append(Entry(day: day, total: reading.total, currency: reading.currency))
        }
        entries.sort { $0.day < $1.day }
        if entries.count > 120 { entries.removeFirst(entries.count - 120) }
    }

    /// Average daily spend over the days actually recorded in the last week.
    public func burn(last7Days now: Date = Date(), calendar: Calendar = .current) -> BurnEstimate? {
        guard let latest = entries.last else { return nil }
        let cutoff = DayStamp.string(for: calendar.date(byAdding: .day, value: -7, to: now) ?? now, calendar: calendar)
        let recent = entries.filter { $0.day >= cutoff }
        guard recent.count >= 2, let first = recent.first, first.currency == latest.currency else { return nil }
        guard let firstDate = DayStamp.date(from: first.day, calendar: calendar),
              let lastDate = DayStamp.date(from: latest.day, calendar: calendar) else { return nil }
        let days = max(1, calendar.dateComponents([.day], from: firstDate, to: lastDate).day ?? 1)
        // Sum only positive day-to-day decreases so a mid-week top-up is not mistaken
        // for negative spend (which previously hid the burn rate entirely).
        var spent = 0.0
        for i in 1..<recent.count {
            let drop = recent[i - 1].total - recent[i].total
            if drop > 0 { spent += drop }
        }
        guard spent > 0 else { return nil }
        let perDay = spent / Double(days)
        return BurnEstimate(perDay: perDay, daysLeft: perDay > 0 ? latest.total / perDay : nil, windowDays: days)
    }
}

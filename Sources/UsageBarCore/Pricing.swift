import Foundation

public struct Pricing: Codable, Sendable {
    public struct Rate: Codable, Sendable, Hashable {
        public var input: Double
        public var output: Double
        public var cacheRead: Double
        public var cacheWrite: Double

        public init(input: Double, output: Double, cacheRead: Double, cacheWrite: Double) {
            self.input = input
            self.output = output
            self.cacheRead = cacheRead
            self.cacheWrite = cacheWrite
        }

        enum CodingKeys: String, CodingKey {
            case input
            case output
            case cacheRead = "cache_read"
            case cacheWrite = "cache_write"
        }

        public var isZero: Bool { input == 0 && output == 0 && cacheRead == 0 && cacheWrite == 0 }
    }

    public var currency: String
    public var unit: String
    public var updated: String
    public var models: [String: Rate]
    public var defaults: Rate

    public init(currency: String, unit: String, updated: String, models: [String: Rate], defaults: Rate) {
        self.currency = currency
        self.unit = unit
        self.updated = updated
        self.models = models
        self.defaults = defaults
    }

    public var currencySymbol: String {
        currency.uppercased() == "USD" ? "$" : currency
    }

    /// Exact model name, then the longest wildcard prefix ("claude-opus-5*"), then defaults.
    /// The Bool is false when the price came from defaults, so the UI can flag it.
    public func rate(for model: String) -> (rate: Rate, exact: Bool) {
        if let exact = models[model] { return (exact, true) }
        var best: (key: String, rate: Rate)?
        for (key, rate) in models where key.hasSuffix("*") {
            let prefix = String(key.dropLast())
            guard model.hasPrefix(prefix) else { continue }
            if best == nil || prefix.count > best!.key.dropLast().count {
                best = (key, rate)
            }
        }
        if let best { return (best.rate, true) }
        return (defaults, false)
    }

    public func cost(of tokens: TokenCounts, model: String) -> (cost: Double, exact: Bool) {
        cost(of: tokens, rate: rate(for: model).rate, exact: rate(for: model).exact)
    }

    public func cost(of tokens: TokenCounts, rate: Rate, exact: Bool) -> (cost: Double, exact: Bool) {
        let perMillion = 1_000_000.0
        let value = Double(tokens.input) * rate.input
            + Double(tokens.output) * rate.output
            + Double(tokens.cacheRead) * rate.cacheRead
            + Double(tokens.cacheWrite) * rate.cacheWrite
        return (value / perMillion, exact)
    }

    public static func decode(_ data: Data) throws -> Pricing {
        try JSONDecoder().decode(Pricing.self, from: data)
    }

    /// Prefers the user's editable copy, then the copy bundled with the app.
    /// When both exist, bundled models are merged underneath the user's models so
    /// models shipped in future releases work automatically while user overrides win.
    public static func load() -> (pricing: Pricing, source: PricingSource) {
        let userURL = Paths.supportDirectory.appendingPathComponent("pricing.json")
        let bundled = Pricing.bundledData().flatMap { try? decode($0) }
        if let data = try? Data(contentsOf: userURL), var pricing = try? decode(data) {
            if let bundled {
                pricing.models = bundled.models.merging(pricing.models) { _, userRate in userRate }
            }
            return (pricing, .user(userURL))
        }
        if let bundled {
            return (bundled, .bundled)
        }
        return (Pricing.empty, .fallback)
    }

    public static func bundledData() -> Data? {
        // Check Bundle.main paths first so the packaged UsageBar.app never triggers
        // SwiftPM's `Bundle.module` accessor (which fatalErrors when the resource
        // bundle lives in Contents/Resources instead of the .app root).
        let candidates = [
            Bundle.main.url(forResource: "pricing", withExtension: "json"),
            Bundle.main.resourceURL?.appendingPathComponent("pricing.json"),
            Bundle.main.resourceURL?.appendingPathComponent("UsageBar_UsageBarCore.bundle/Contents/Resources/pricing.json"),
            Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/pricing.json")
        ]
        for url in candidates {
            if let url, let data = try? Data(contentsOf: url) { return data }
        }
        #if SWIFT_PACKAGE
        if let url = Bundle.module.url(forResource: "pricing", withExtension: "json"),
           let data = try? Data(contentsOf: url) {
            return data
        }
        #endif
        return nil
    }

    public static var empty: Pricing {
        Pricing(
            currency: "USD",
            unit: "per_million_tokens",
            updated: "",
            models: [:],
            defaults: Rate(input: 0, output: 0, cacheRead: 0, cacheWrite: 0)
        )
    }

    public var isUsable: Bool { !models.isEmpty || !defaults.isZero }
}

public enum PricingSource: Equatable, Sendable {
    case user(URL)
    case bundled
    case fallback

    public var description: String {
        switch self {
        case .user(let url): return "pricing.json in \(url.deletingLastPathComponent().path)"
        case .bundled: return "bundled pricing.json"
        case .fallback: return "no pricing file found"
        }
    }
}

public enum Paths {
    public static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("UsageBar", isDirectory: true)
    }

    public static var cacheFile: URL {
        if let override = ProcessInfo.processInfo.environment["USAGEBAR_CACHE_FILE"] {
            return URL(fileURLWithPath: override)
        }
        return supportDirectory.appendingPathComponent("rollup.json")
    }
    public static var userPricingFile: URL { supportDirectory.appendingPathComponent("pricing.json") }

    public static var home: URL { URL(fileURLWithPath: NSHomeDirectory()) }

    /// Test-only overrides so the reader can be exercised against fixtures
    /// without ever touching the real ~/.claude or ~/.codex trees.
    public static func scanPaths() -> ScanPaths {
        let env = ProcessInfo.processInfo.environment
        let claude = env["USAGEBAR_CLAUDE_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let codex = env["USAGEBAR_CODEX_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        return ScanPaths(
            claudeRoot: claude ?? home.appendingPathComponent(".claude/projects", isDirectory: true),
            codexRoot: codex ?? home.appendingPathComponent(".codex/sessions", isDirectory: true)
        )
    }
}

public struct ScanPaths: Sendable {
    public var claudeRoot: URL
    public var codexRoot: URL

    public init(claudeRoot: URL, codexRoot: URL) {
        self.claudeRoot = claudeRoot
        self.codexRoot = codexRoot
    }
}

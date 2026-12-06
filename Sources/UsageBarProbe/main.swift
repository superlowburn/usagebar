import Foundation
import UsageBarCore

/// Developer probe: prints what UsageBar computes so the numbers can be checked
/// against an independent parse. Not part of the shipped app bundle.
/// Usage: swift run UsageBarProbe [--fresh] [--no-quota]

let args = CommandLine.arguments
let fresh = args.contains("--fresh")
let skipQuota = args.contains("--no-quota")
let start = Date()
let previous = fresh ? nil : RollupCache.load()
let report = Scanner.scan(paths: Paths.scanPaths(), previous: previous)
if report.cache.scannedAt != nil { report.cache.save() }
let loaded = Pricing.load()
print(String(format: "scan: %.2fs full=%@ files=%d cached=%@", report.duration, report.didFullScan ? "yes" : "no", report.fileCount, loaded.source.description))

var quotas: [ProviderKind: PlanQuota] = [:]
if !skipQuota {
    quotas[.claude] = await ClaudeQuotaClient.fetch()
    quotas[.codex] = await CodexQuotaClient.fetch(fallback: report.cache.codexQuota)
    quotas[.gemini] = await GeminiQuotaClient.fetch(cookieHeader: ProviderKeys.load(.gemini))
    for kind in [ProviderKind.claude, .codex, .gemini] {
        guard let quota = quotas[kind] else { continue }
        print("\n[quota \(kind.rawValue)] source=\(quota.source.label) plan=\(quota.planName ?? "-") at=\(quota.fetchedAt)")
        for w in quota.windows {
            let reset = w.resetsAt.map { $0.ISO8601Format() } ?? "-"
            print(String(format: "  %@ used=%.2f%% left=%.2f%% window=%@ resets=%@ in %@", w.displayLabel, w.usedPercent, w.leftPercent, "\(w.windowSeconds ?? 0)s", reset, w.resetsAt.map { Countdown.short(until: $0) } ?? "-"))
        }
        if let e = quota.error { print("  error: \(e)") }
    }
    print("\nmenu bar: \(QuotaSummary.menuBarText(claude: quotas[.claude], codex: quotas[.codex], gemini: quotas[.gemini]))")
}

for period in Period.allCases {
    var totals: [ProviderTotals] = []
    for kind in ProviderKind.allCases {
        totals.append(Aggregator.totals(for: kind, activity: report.providers[kind], pricing: loaded.pricing, period: period))
    }
    let combined = Aggregator.combined(totals)
    print("\n[\(period.title)] est \(Format.money(combined.cost, symbol: loaded.pricing.currencySymbol)) tokens \(Format.exactTokens(combined.tokens.total))")
    for t in totals {
        let status: String
        switch t.availability {
        case .available: status = "ok"
        case .idle: status = "idle"
        case .unavailable(let reason): status = "unavailable(\(reason))"
        }
        print("  \(t.kind.rawValue): \(status) cost=\(String(format: "%.4f", t.cost)) tokens=\(t.tokens.total) in=\(t.tokens.input) out=\(t.tokens.output) cr=\(t.tokens.cacheRead) cw=\(t.tokens.cacheWrite)")
        for m in t.models {
            print("     model \(m.model) tokens=\(m.tokens.total) cost=\(String(format: "%.4f", m.cost)) priced=\(m.priced)")
        }
        if let note = t.note { print("     note: \(note)") }
    }
}
print(String(format: "total elapsed %.2fs", Date().timeIntervalSince(start)))

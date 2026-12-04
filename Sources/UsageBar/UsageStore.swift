import Foundation
import Combine
import SwiftUI
import UsageBarCore

@MainActor
final class AppSettings: ObservableObject {
    @AppStorage("labelMode") var labelModeRaw: String = LabelMode.icon.rawValue
    @AppStorage("refreshMinutes") var refreshMinutes: Int = 5
    @AppStorage("showModelBreakdown") var showModelBreakdown: Bool = true

    enum LabelMode: String, CaseIterable, Identifiable {
        case icon
        case quota
        case tokens
        case cost
        var id: String { rawValue }
        var title: String {
            switch self {
            case .icon: return "Icon only"
            case .quota: return "Quota left"
            case .tokens: return "Today's tokens"
            case .cost: return "Today's est. cost"
            }
        }
    }

    var labelMode: LabelMode {
        get {
            if let stored = UserDefaults.standard.string(forKey: "labelMode") {
                return LabelMode(rawValue: stored) ?? .icon
            }
            return .icon
        }
        set { labelModeRaw = newValue.rawValue }
    }
}

@MainActor
final class UsageStore: ObservableObject {
    static let shared = UsageStore()

    @Published private(set) var snapshot = UsageSnapshot()
    @Published private(set) var pricing: Pricing = .empty
    @Published private(set) var pricingSource: PricingSource = .fallback
    @Published private(set) var isScanning = false
    @Published private(set) var lastError: String?
    @Published private(set) var balances: [ProviderKind: BalanceReading] = [:]
    @Published private(set) var burn: BurnEstimate?
    @Published private(set) var balanceHistory = BalanceHistory.load()

    let settings = AppSettings()
    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private var lastQuotaFetch: Date?
    private var quotaBackoffUntil: Date?

    private init() {
        let loaded = Pricing.load()
        pricing = loaded.pricing
        pricingSource = loaded.source
        if loaded.source == .bundled {
            installEditablePricingIfNeeded()
        }
        settings.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        for kind in ProviderKind.allCases {
            if let cached = QuotaCache.load(kind) {
                snapshot.quotas[kind] = cached
            }
        }
    }

    func start() {
        scheduleTimer()
        refresh(reason: "launch")
    }

    func scheduleTimer() {
        timer?.invalidate()
        let minutes = max(1, settings.refreshMinutes)
        timer = Timer.scheduledTimer(withTimeInterval: Double(minutes) * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh(reason: "timer") }
        }
        timer?.tolerance = 15
    }

    func refresh(reason: String) {
        guard !isScanning else { return }
        isScanning = true
        let previous = RollupCache.load()
        // The usage endpoints rate limit aggressive polling, so a refresh that
        // lands inside the cooldown reuses the last reading.
        let cooldown = Date().timeIntervalSince(lastQuotaFetch ?? .distantPast) < 120
            || Date() < (quotaBackoffUntil ?? .distantPast)
        let existingQuotas = snapshot.quotas
        Task.detached(priority: .utility) {
            let report = Scanner.scan(previous: previous)
            if report.cache.scannedAt != nil {
                report.cache.save()
            }
            var quotas: [ProviderKind: PlanQuota] = [:]
            var deepseekBalance: BalanceReading?
            if cooldown {
                quotas[.claude] = QuotaCache.load(.claude)
                quotas[.codex] = QuotaCache.load(.codex)
                quotas[.minimax] = QuotaCache.load(.minimax)
            } else {
                async let minimaxQuota = MiniMaxClient.fetch(key: ProviderKeys.load(.minimax))
                deepseekBalance = await DeepSeekClient.fetch(key: ProviderKeys.load(.deepseek))
                async let claudeQuota = ClaudeQuotaClient.fetch()
                async let codexQuota = CodexQuotaClient.fetch(fallback: report.cache.codexQuota)
                quotas[.claude] = await claudeQuota
                quotas[.codex] = await codexQuota
                quotas[.minimax] = await minimaxQuota
            }
            let loaded = Pricing.load()

            await MainActor.run {
                var snapshot = UsageSnapshot()
                snapshot.activities = report.providers
                for kind in ProviderKind.allCases {
                    guard let fresh = quotas[kind] else {
                        snapshot.quotas[kind] = existingQuotas[kind]
                        continue
                    }
                    if fresh.hasWindows {
                        QuotaCache.save(fresh)
                        snapshot.quotas[kind] = fresh
                    } else if var cached = QuotaCache.load(kind) {
                        cached.error = (fresh.error ?? "Refresh failed") + " — showing last reading"
                        snapshot.quotas[kind] = cached
                    } else {
                        snapshot.quotas[kind] = fresh
                    }
                }
                snapshot.localQuotaSnapshot = report.cache.codexQuota
                snapshot.scannedAt = report.cache.scannedAt ?? Date()
                snapshot.duration = report.duration
                snapshot.didFullScan = report.didFullScan
                snapshot.fileCount = report.fileCount
                snapshot.error = report.error
                if !cooldown {
                    self.lastQuotaFetch = Date()
                    let limited = quotas.values.contains { ($0.error ?? "").contains("429") }
                    self.quotaBackoffUntil = limited ? Date().addingTimeInterval(15 * 60) : nil
                }

                var history = BalanceHistory.load()
                if let deepseekBalance {
                    if deepseekBalance.error == nil {
                        history.record(deepseekBalance, now: Date())
                        history.save()
                    }
                    self.balances[.deepseek] = deepseekBalance
                } else if let last = history.entries.last {
                    self.balances[.deepseek] = BalanceReading(
                        total: last.total, currency: last.currency, granted: 0, toppedUp: 0,
                        isAvailable: true, fetchedAt: Date(), error: "Add key in Settings"
                    )
                } else {
                    self.balances[.deepseek] = nil
                }
                self.balanceHistory = history
                self.burn = history.burn()
                self.snapshot = snapshot
                self.pricing = loaded.pricing
                self.pricingSource = loaded.source
                self.lastError = report.error
                self.isScanning = false
                NSLog("UsageBar: refreshed (\(reason)) in \(String(format: "%.2f", report.duration))s")
            }
        }
    }

    func totals(for period: Period) -> [ProviderTotals] {
        ProviderKind.allCases.map { kind in
            Aggregator.totals(
                for: kind,
                activity: snapshot.activities[kind],
                pricing: pricing,
                period: period
            )
        }
    }

    var todayTotals: ProviderTotals? {
        totals(for: .today).first { $0.kind == .claude }
    }

    var todayCost: Double {
        Aggregator.combined(totals(for: .today)).cost
    }

    var todayTokens: Int {
        Aggregator.combined(totals(for: .today)).tokens.total
    }

    var currencySymbol: String { pricing.currencySymbol }

    var menuBarText: String {
        QuotaSummary.menuBarText(claude: snapshot.quotas[.claude], codex: snapshot.quotas[.codex])
    }

    var tooltip: String {
        QuotaSummary.tooltip(claude: snapshot.quotas[.claude], codex: snapshot.quotas[.codex])
    }

    func saveKey(_ key: String, for kind: ProviderKeyKind) -> Bool {
        let ok = ProviderKeys.save(key, for: kind)
        if ok { refresh(reason: "key-saved") }
        return ok
    }

    func removeKey(_ kind: ProviderKeyKind) {
        ProviderKeys.delete(kind)
        if kind == .minimax {
            snapshot.quotas[.minimax] = nil
        } else {
            balances[.deepseek] = nil
        }
        refresh(reason: "key-removed")
    }

    func hasKey(_ kind: ProviderKeyKind) -> Bool { ProviderKeys.hasKey(kind) }

    var tightestLeft: Double? {
        [snapshot.quotas[.claude], snapshot.quotas[.codex]]
            .compactMap { $0?.tightest?.leftPercent }
            .min()
    }

    func reloadPricing() {
        let loaded = Pricing.load()
        pricing = loaded.pricing
        pricingSource = loaded.source
    }

    /// Copies the bundled price list into Application Support once so it can be
    /// edited without rebuilding the app.
    func installEditablePricingIfNeeded() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: Paths.userPricingFile.path) else { return }
        guard let data = Pricing.bundledData() else { return }
        try? fm.createDirectory(at: Paths.supportDirectory, withIntermediateDirectories: true)
        try? data.write(to: Paths.userPricingFile, options: .atomic)
        let loaded = Pricing.load()
        pricing = loaded.pricing
        pricingSource = loaded.source
    }

    func resetPricingToBundled() {
        guard let data = Pricing.bundledData() else { return }
        try? data.write(to: Paths.userPricingFile, options: .atomic)
        reloadPricing()
    }

    func revealPricingFile() {
        installEditablePricingIfNeeded()
        NSWorkspace.shared.activateFileViewerSelecting([Paths.userPricingFile])
    }

    func openPricingFile() {
        installEditablePricingIfNeeded()
        NSWorkspace.shared.open(Paths.userPricingFile)
    }
}

extension UsageStore {
    /// A store filled with plausible sample numbers, used only to render the
    /// README screenshot. It never scans or calls an API.
    static func sample() -> UsageStore {
        let store = UsageStore.shared
        var snapshot = UsageSnapshot()
        let today = DayStamp.string(for: Date())
        snapshot.activities[.claude] = ProviderActivity(
            buckets: [
                BucketKey(model: "claude-sonnet-5-5", day: today):
                    TokenCounts(input: 30_000, output: 120_000, cacheRead: 8_000_000, cacheWrite: 50_000)
            ],
            sourceFiles: 14,
            lastRecordAt: Date()
        )
        snapshot.activities[.codex] = ProviderActivity(
            buckets: [
                BucketKey(model: "gpt-6.1-sol", day: today):
                    TokenCounts(input: 1_200_000, output: 40_000, cacheRead: 900_000, cacheWrite: 0)
            ],
            sourceFiles: 3,
            lastRecordAt: Date()
        )
        let now = Date()
        snapshot.quotas[.claude] = PlanQuota(
            provider: .claude,
            planName: "MAX",
            windows: [
                QuotaWindow(id: "five_hour", label: "5-hour", usedPercent: 22, windowSeconds: 5 * 3600,
                            resetsAt: now.addingTimeInterval(2 * 3600 + 14 * 60)),
                QuotaWindow(id: "seven_day", label: "Weekly", usedPercent: 61, windowSeconds: 7 * 86400,
                            resetsAt: now.addingTimeInterval(2 * 86400 + 5 * 3600))
            ],
            fetchedAt: now,
            source: .live
        )
        snapshot.quotas[.codex] = PlanQuota(
            provider: .codex,
            planName: "pro",
            windows: [
                QuotaWindow(id: "primary", label: "Weekly", usedPercent: 12, windowSeconds: 604_800,
                            resetsAt: now.addingTimeInterval(5 * 86400 + 12 * 3600))
            ],
            fetchedAt: now,
            source: .live
        )
        snapshot.quotas[.minimax] = PlanQuota(
            provider: .minimax,
            planName: "M PLAN",
            windows: [
                QuotaWindow(id: "weekly", label: "Weekly", usedPercent: 47, windowSeconds: 7 * 86400,
                            resetsAt: now.addingTimeInterval(3 * 86400 + 2 * 3600), remaining: 5_300, limit: 10_000)
            ],
            fetchedAt: now,
            source: .live
        )
        snapshot.scannedAt = now
        snapshot.fileCount = 17
        store.snapshot = snapshot
        store.balances[.deepseek] = BalanceReading(
            total: 42.10, currency: "USD", granted: 2.00, toppedUp: 40.10,
            isAvailable: true, fetchedAt: now
        )
        store.burn = BurnEstimate(perDay: 1.20, daysLeft: 35, windowDays: 6)
        return store
    }
}

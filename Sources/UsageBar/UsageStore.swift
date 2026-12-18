import Foundation
import Combine
import SwiftUI
import UsageBarCore

enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case picks
    case providers
    case advanced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .picks: return "Picks"
        case .providers: return "Providers"
        case .advanced: return "Advanced"
        }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    @AppStorage("labelMode") var labelModeRaw: String = LabelMode.alerts.rawValue
    @AppStorage("refreshMinutes") var refreshMinutes: Int = 5
    @AppStorage("showModelBreakdown") var showModelBreakdown: Bool = true
    @AppStorage("autoCheckUpdates") var autoCheckUpdates: Bool = true
    @AppStorage("autoInstallUpdates") var autoInstallUpdates: Bool = false
    @AppStorage("notifyRunway") var notifyRunway: Bool = true
    @AppStorage("notifyDegraded") var notifyDegraded: Bool = true
    @AppStorage("useGeminiCompanion") var useGeminiCompanion = true

    enum LabelMode: String, CaseIterable, Identifiable {
        case alerts
        case icon
        case quota
        case pins
        case tokens
        case cost
        var id: String { rawValue }
        var title: String {
            switch self {
            case .alerts: return "Icon + alerts"
            case .icon: return "Icon only"
            case .quota: return "Quota left"
            case .pins: return "Custom pins"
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
            return .alerts
        }
        set { labelModeRaw = newValue.rawValue }
    }
}

@MainActor
final class UsageStore: ObservableObject {
    static let shared = UsageStore()

    @Published private(set) var snapshot = UsageSnapshot()
    @Published private(set) var lastUpdatedAt: Date?
    @Published private(set) var pricing: Pricing = .empty
    @Published private(set) var pricingSource: PricingSource = .fallback
    @Published private(set) var isScanning = false
    @Published private(set) var lastError: String?
    @Published private(set) var balances: [ProviderKind: BalanceReading] = [:]
    @Published private(set) var burn: BurnEstimate?
    @Published private(set) var balanceHistory: BalanceHistory
    @Published private(set) var isConnectingGemini = false
    @Published private(set) var geminiConnectError: String?
    @Published private(set) var geminiConnectStatus: String?
    @Published private(set) var geminiNeedsPrivacyAccess = false
    @Published private(set) var companionQuota: PlanQuota?
    var usingCompanion: Bool { settings.useGeminiCompanion && companionQuota != nil }
    @Published private(set) var modelPulses: [ProviderKind: ModelPulseReading] = [:]
    @Published private(set) var configuredKeys: Set<ProviderKeyKind> = []
    @Published var selectedSettingsTab: SettingsTab = .general
    @Published var advisor = Advisor() {
        didSet {
            if !isSample, let data = try? JSONEncoder().encode(advisor) {
                UserDefaults.standard.set(data, forKey: "advisor")
            }
        }
    }
    @Published private(set) var availableUpdate: UpdateRelease?
    @Published private(set) var isCheckingUpdates = false
    @Published private(set) var isInstallingUpdate = false
    @Published private(set) var updateStatusMessage: String?
    @Published private(set) var updateStatusIsError = false
    @Published var notificationsDenied = false

    let settings = AppSettings()
    var onAlertsCheck: ((_ rows: [Glance], _ pulses: [ProviderKind: ModelPulseReading], _ active: Set<ProviderKind>, _ checkRunway: Bool, _ checkDegraded: Bool, _ now: Date) -> Void)?
    var onRequestNotificationAccess: (() -> Void)?
    var onCheckNotificationStatus: (() -> Void)?
    private let isSample: Bool
    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private var lastQuotaFetch: Date?
    private var lastPulseFetch: Date?
    @Published private(set) var isFetchingPulse = false
    private var lastUpdateCheck: Date?
    private var providerRefresh = ProviderRefresh()
    private var providerTimer: Timer?
    private var quotaHistory: [ProviderKind: [PlanQuota]] = [:]
    private var keyCacheGeneration = 0
    private var pendingForceRefreshReason: String?
    private var geminiSessionChanged = false

    private init(loadCaches: Bool = true) {
        self.isSample = !loadCaches
        self.balanceHistory = loadCaches ? BalanceHistory.load() : BalanceHistory()
        if loadCaches {
            if let data = UserDefaults.standard.data(forKey: "advisor"),
               let saved = try? JSONDecoder().decode(Advisor.self, from: data) {
                advisor = saved
            }
            let loaded = Pricing.load()
            pricing = loaded.pricing
            pricingSource = loaded.source
            if loaded.source == .bundled {
                installEditablePricingIfNeeded()
            }
            for kind in ProviderKind.allCases {
                if let cached = QuotaCache.load(kind) {
                    snapshot.quotas[kind] = cached
                }
            }
            modelPulses = LoboPulseCache.load()
        } else {
            if let data = Pricing.bundledData(), let bundled = try? Pricing.decode(data) {
                pricing = bundled
                pricingSource = .bundled
            }
        }

        settings.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    func start() {
        DistributedNotificationCenter.default().publisher(for: GeminiCompanion.notification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.readCompanion() }
            .store(in: &cancellables)
        refreshConfiguredKeys()
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refresh(reason: "wake")
            }
            .store(in: &cancellables)
        scheduleTimer()
        refresh(reason: "launch")
        if settings.autoCheckUpdates {
            checkForUpdates(manual: false)
        }
    }

    private func refreshConfiguredKeys() {
        let capturedGen = keyCacheGeneration
        Task.detached(priority: .userInitiated) {
            let keys = Set(ProviderKeyKind.allCases.filter { ProviderKeys.hasKey($0) })
            await MainActor.run {
                if self.keyCacheGeneration == capturedGen {
                    self.configuredKeys = keys
                }
            }
        }
    }

    func checkForUpdates(manual: Bool) {
        guard !isCheckingUpdates && !isInstallingUpdate else { return }
        if !manual, let last = lastUpdateCheck, Date().timeIntervalSince(last) < 6 * 3600 {
            return
        }
        isCheckingUpdates = true
        if manual {
            updateStatusIsError = false
            updateStatusMessage = "Checking GitHub releases…"
        }
        let current = AppUpdater.currentVersion()
        let autoInstall = settings.autoInstallUpdates
        Task.detached(priority: .utility) {
            do {
                let release = try await AppUpdater.checkLatest(currentVersion: current)
                await MainActor.run {
                    self.lastUpdateCheck = Date()
                    self.isCheckingUpdates = false
                    self.availableUpdate = release
                    if let release {
                        self.updateStatusIsError = false
                        self.updateStatusMessage = "Update v\(release.version) available (current v\(current))."
                        if !manual && autoInstall && release.zipDownloadURL != nil {
                            self.installAvailableUpdate()
                        }
                    } else if manual {
                        self.updateStatusIsError = false
                        self.updateStatusMessage = "UsageBar v\(current) is up to date."
                    }
                }
            } catch {
                await MainActor.run {
                    self.isCheckingUpdates = false
                    if manual {
                        self.updateStatusIsError = true
                        self.updateStatusMessage = error.localizedDescription
                    }
                }
            }
        }
    }

    func installAvailableUpdate() {
        guard let release = availableUpdate, !isInstallingUpdate else { return }
        guard release.zipDownloadURL != nil else {
            NSWorkspace.shared.open(release.htmlURL)
            return
        }
        isInstallingUpdate = true
        updateStatusIsError = false
        updateStatusMessage = "Downloading UsageBar v\(release.version)…"
        Task.detached(priority: .userInitiated) {
            do {
                let installedURL = try await AppUpdater.downloadAndInstall(release: release)
                await MainActor.run {
                    self.updateStatusIsError = false
                    self.updateStatusMessage = "Installed v\(release.version). Relaunching…"
                    let config = NSWorkspace.OpenConfiguration()
                    config.createsNewApplicationInstance = true
                    NSWorkspace.shared.openApplication(at: installedURL, configuration: config) { app, error in
                        let launched = (error == nil && app != nil)
                        let errorMessage = error?.localizedDescription
                        Task { @MainActor in
                            if launched {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                    NSApplication.shared.terminate(nil)
                                }
                            } else {
                                self.isInstallingUpdate = false
                                self.updateStatusIsError = true
                                self.updateStatusMessage = errorMessage ?? "Could not launch updated UsageBar."
                            }
                        }
                    }
                }
            } catch {
                await MainActor.run {
                    self.isInstallingUpdate = false
                    self.updateStatusIsError = true
                    self.updateStatusMessage = error.localizedDescription
                }
            }
        }
    }

    func scheduleTimer() {
        timer?.invalidate()
        let minutes = max(1, settings.refreshMinutes)
        timer = Timer.scheduledTimer(withTimeInterval: Double(minutes) * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh(reason: "timer")
                if self?.settings.autoCheckUpdates == true {
                    self?.checkForUpdates(manual: false)
                }
            }
        }
        timer?.tolerance = 15
    }

    private func scheduleProviderRefresh() {
        providerTimer?.invalidate()
        guard !isSample else { return }
        providerTimer = providerRefresh.schedule { [weak self] in
            self?.refresh(reason: "provider-due")
        }
    }

    func refresh(reason: String) {
        let forceQuota = (reason == "manual" || reason == "wake" || reason == "key-saved" || reason == "key-removed" || reason == "gemini-chrome-import")
        guard !isScanning else {
            if forceQuota {
                pendingForceRefreshReason = reason
            }
            return
        }
        readCompanion()
        isScanning = true
        let previous = RollupCache.load()
        // The usage endpoints rate limit aggressive polling, so automatic refreshes
        // inside the cooldown reuse the last reading. Manual, wake, and credential-change
        // refreshes bypass the 120s cooldown while still respecting 429 backoff.
        let now = Date()
        let cooldown = reason == "provider-due" || (!forceQuota && now.timeIntervalSince(lastQuotaFetch ?? .distantPast) < 120)
        var requested = cooldown ? providerRefresh.due(at: now) : Set(ProviderKind.allCases)
        if geminiSessionChanged { requested.insert(.gemini) }
        let targets = requested.filter { !providerRefresh.rateLimited($0, at: now) }
        let existingQuotas = snapshot.quotas
        let existingBalances = balances
        let capturedKeyGen = keyCacheGeneration
        let refreshGemini = targets.contains(.gemini) && !usingCompanion
        let refreshBalance = targets.contains(.deepseek)
        geminiSessionChanged = false
        if reason != "provider-due" { refreshPulseIfNeeded(force: forceQuota) }
        Task.detached(priority: .utility) {
            let keys = Set(ProviderKeyKind.allCases.filter { ProviderKeys.hasKey($0) })
            let report = Scanner.scan(previous: previous)
            if report.cache.scannedAt != nil {
                report.cache.save()
            }
            var quotas: [ProviderKind: PlanQuota] = [:]
            async let geminiQuota = refreshGemini ? GeminiQuotaClient.fetch(cookieHeader: ProviderKeys.load(.gemini)) : nil
            async let minimaxQuota = targets.contains(.minimax) ? MiniMaxClient.fetch(key: ProviderKeys.load(.minimax)) : nil
            async let claudeQuota = targets.contains(.claude) ? ClaudeQuotaClient.fetch() : nil
            async let codexQuota = targets.contains(.codex) ? CodexQuotaClient.fetch(fallback: report.cache.codexQuota) : nil
            async let deepseekBalance = refreshBalance ? DeepSeekClient.fetch(key: ProviderKeys.load(.deepseek)) : nil
            quotas[.claude] = await claudeQuota
            quotas[.codex] = await codexQuota
            quotas[.minimax] = await minimaxQuota
            quotas[.gemini] = await geminiQuota
            let loaded = Pricing.load()
            let fetchedQuotas = quotas
            let fetchedBalance = await deepseekBalance

            await MainActor.run {
                if self.keyCacheGeneration == capturedKeyGen {
                    self.configuredKeys = keys
                }
                var snapshot = UsageSnapshot()
                snapshot.activities = report.providers
                for kind in ProviderKind.allCases {
                    if kind == .gemini && (self.usingCompanion || self.geminiSessionChanged) {
                        snapshot.quotas[.gemini] = self.snapshot.quotas[.gemini]
                        continue
                    }
                    if kind == .minimax && !self.hasKey(.minimax) {
                        self.providerRefresh.record(kind, error: nil, now: Date())
                        snapshot.quotas[.minimax] = nil
                        continue
                    }
                    guard let fresh = fetchedQuotas[kind] else {
                        snapshot.quotas[kind] = existingQuotas[kind]
                        continue
                    }
                    let reset = fresh.isLive ? fresh.windows.compactMap(\.resetsAt).min() : nil
                    self.providerRefresh.record(kind, error: fresh.error, reset: reset, now: Date(),
                                                maintainSession: kind == .gemini && keys.contains(.gemini))
                    if kind == .gemini && fresh.isLive && fresh.hasWindows {
                        self.geminiConnectError = nil
                        self.geminiNeedsPrivacyAccess = false
                    }
                    let newerReading = fresh.fetchedAt > (existingQuotas[kind]?.fetchedAt ?? .distantPast)
                    if fresh.hasWindows && (fresh.isLive || newerReading || existingQuotas[kind]?.isLive != true) {
                        var history = self.quotaHistory[kind, default: []]
                        if let prior = existingQuotas[kind], prior.isLive, prior.error == nil || prior.error == "token refreshed" {
                            history.append(prior)
                        } else {
                            history.removeAll()
                        }
                        history.removeAll { fresh.fetchedAt.timeIntervalSince($0.fetchedAt) > 3600 }
                        self.quotaHistory[kind] = history
                        QuotaCache.save(fresh)
                        snapshot.quotas[kind] = fresh
                    } else if var cached = existingQuotas[kind], cached.hasWindows {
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
                if !cooldown { self.lastQuotaFetch = Date() }
                if fetchedQuotas.values.contains(where: { $0.isLive && $0.hasWindows }) ||
                    (fetchedBalance != nil && fetchedBalance?.error == nil) {
                    self.lastUpdatedAt = Date()
                } else if self.lastUpdatedAt == nil {
                    self.lastUpdatedAt = report.cache.scannedAt
                }
                if refreshBalance {
                    self.providerRefresh.record(.deepseek, error: fetchedBalance?.error, now: Date())
                }

                var history = BalanceHistory.load()
                if !self.hasKey(.deepseek) {
                    if let last = history.entries.last {
                        self.balances[.deepseek] = BalanceReading(
                            total: last.total, currency: last.currency, granted: 0, toppedUp: 0,
                            isAvailable: false, fetchedAt: Date(), error: "Add key in Settings"
                        )
                    } else {
                        self.balances[.deepseek] = nil
                    }
                } else if refreshBalance {
                    if let deepseekBalance = fetchedBalance {
                        if deepseekBalance.error == nil {
                            history.record(deepseekBalance, now: Date())
                            history.save()
                        }
                        self.balances[.deepseek] = deepseekBalance.preservingLastReading(existingBalances[.deepseek])
                    } else if let last = history.entries.last {
                        self.balances[.deepseek] = BalanceReading(
                            total: last.total, currency: last.currency, granted: 0, toppedUp: 0,
                            isAvailable: false, fetchedAt: Date(), error: "Add key in Settings"
                        )
                    } else {
                        self.balances[.deepseek] = nil
                    }
                } else {
                    self.balances[.deepseek] = existingBalances[.deepseek]
                }
                self.balanceHistory = history
                self.burn = history.burn()
                self.snapshot = snapshot
                self.pricing = loaded.pricing
                self.pricingSource = loaded.source
                self.lastError = report.error
                self.isScanning = false
                self.scheduleProviderRefresh()
                if !fetchedQuotas.isEmpty { self.checkQuotaAlerts() }
                NSLog("UsageBar: refreshed (\(reason)) in \(String(format: "%.2f", report.duration))s")
                if self.geminiSessionChanged {
                    self.pendingForceRefreshReason = nil
                    self.refresh(reason: "gemini-session-changed")
                } else if let pending = self.pendingForceRefreshReason {
                    self.pendingForceRefreshReason = nil
                    self.refresh(reason: pending)
                }
            }
        }
    }

    private func checkQuotaAlerts() {
        let runway = settings.notifyRunway
        let degraded = settings.notifyDegraded && !modelPulses.isEmpty
        guard !isSample, runway || degraded else { return }
        let now = Date()
        onAlertsCheck?(glances(now: now), livePulses(now: now), activeProviders(now: now), runway, degraded, now)
    }

    private func readCompanion() {
        guard !isSample, let fresh = GeminiCompanion.load(),
              fresh.fetchedAt > (companionQuota?.fetchedAt ?? .distantPast) else { return }
        let previous = companionQuota
        companionQuota = fresh
        guard settings.useGeminiCompanion else { return }
        if let previous {
            quotaHistory[.gemini, default: []].append(previous)
            quotaHistory[.gemini]?.removeAll { fresh.fetchedAt.timeIntervalSince($0.fetchedAt) > 3600 }
        } else {
            quotaHistory[.gemini] = nil
            providerRefresh.record(.gemini, error: nil, now: Date())
            scheduleProviderRefresh()
        }
        geminiConnectError = nil
        geminiNeedsPrivacyAccess = false
        snapshot.quotas[.gemini] = fresh
        lastUpdatedAt = max(lastUpdatedAt ?? .distantPast, fresh.fetchedAt)
        checkQuotaAlerts()
    }

    func useCompanion(_ enabled: Bool) {
        settings.useGeminiCompanion = enabled
        companionQuota = nil
        clearGeminiQuota()
        refresh(reason: "gemini-session-changed")
    }

    private func refreshPulseIfNeeded(force: Bool) {
        guard !isFetchingPulse else { return }
        let stale = Date().timeIntervalSince(lastPulseFetch ?? .distantPast) >= 300 || modelPulses.isEmpty
        guard force || stale else { return }
        isFetchingPulse = true
        Task.detached(priority: .utility) {
            let fetchedPulses = await LoboPulseClient.fetch()
            await MainActor.run {
                self.isFetchingPulse = false
                if !fetchedPulses.isEmpty {
                    LoboPulseCache.save(fetchedPulses)
                    self.lastPulseFetch = Date()
                    self.modelPulses = fetchedPulses
                    if !self.isSample && self.settings.notifyDegraded {
                        let checkNow = Date()
                        self.onAlertsCheck?(self.glances(now: checkNow), fetchedPulses, self.activeProviders(now: checkNow), false, true, checkNow)
                    }
                }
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

    private func shouldShowQuotaProvider(_ kind: ProviderKind) -> Bool {
        let quota = snapshot.quotas[kind]
        if quota?.hasWindows == true { return true }
        if (snapshot.activities[kind]?.sourceFiles ?? 0) > 0 { return true }

        switch kind {
        case .claude:
            guard let error = quota?.error, !error.isEmpty else { return false }
            return error.localizedCaseInsensitiveContains("re-connect")
                || error.localizedCaseInsensitiveContains("expired")
                || error.localizedCaseInsensitiveContains("keychain")
                || error.localizedCaseInsensitiveContains("rate limited")
                || error.localizedCaseInsensitiveContains("rejected")
                || error.localizedCaseInsensitiveContains("http")
        case .codex:
            guard let error = quota?.error, !error.isEmpty else { return false }
            return error.localizedCaseInsensitiveContains("expired")
                || error.localizedCaseInsensitiveContains("rate limited")
                || error.localizedCaseInsensitiveContains("rejected")
                || error.localizedCaseInsensitiveContains("http")
        case .gemini:
            return hasKey(.gemini)
                || (quota?.error?.localizedCaseInsensitiveContains("expired") == true)
        case .minimax:
            return hasKey(.minimax)
        case .deepseek:
            return false
        }
    }

    private var shouldShowDeepSeek: Bool {
        if hasKey(.deepseek) { return true }
        if (snapshot.activities[.deepseek]?.sourceFiles ?? 0) > 0 { return true }
        guard let balance = balances[.deepseek] else { return false }
        return balance.error != "Add key in Settings" || balance.isAvailable
    }

    func pulse(for kind: ProviderKind, now: Date) -> ModelPulseReading? {
        guard isSample || now.timeIntervalSince(lastPulseFetch ?? .distantPast) < 600 else { return nil }
        return modelPulses[kind]
    }

    private func livePulses(now: Date) -> [ProviderKind: ModelPulseReading] {
        guard isSample || now.timeIntervalSince(lastPulseFetch ?? .distantPast) < 600 else { return [:] }
        return modelPulses
    }

    func activeProviders(now: Date) -> Set<ProviderKind> {
        var active = Set<ProviderKind>()
        if let favorite = advisor.favorite, !advisor.onBreak(favorite, now: now) {
            active.insert(favorite)
        }
        for (kind, activity) in snapshot.activities {
            if let last = activity.lastRecordAt,
               now.timeIntervalSince(last) <= 3600,
               !advisor.onBreak(kind, now: now) {
                active.insert(kind)
            }
        }
        for (kind, quota) in snapshot.quotas where quota.isLive && quota.hasWindows && !advisor.onBreak(kind, now: now) {
            guard let history = quotaHistory[kind], !history.isEmpty else { continue }
            let dropped = history.contains { old in
                guard old.isLive, quota.fetchedAt.timeIntervalSince(old.fetchedAt) <= 3600 else { return false }
                return quota.windows.contains { win in
                    guard let prev = old.windows.first(where: { $0.id == win.id && $0.scope == win.scope && $0.resetsAt == win.resetsAt }) else {
                        return false
                    }
                    return prev.leftPercent > win.leftPercent
                }
            }
            if dropped { active.insert(kind) }
        }
        return active
    }

    var quotaMaxAge: TimeInterval { TimeInterval(max(2, settings.refreshMinutes) * 60 + 60) }

    func retryStatus(_ kind: ProviderKind, now: Date) -> String? {
        guard let retry = providerRefresh.retryDate(kind) else { return nil }
        if retry.timeIntervalSince(now) < 1 { return "Retrying…" }
        return "Auto-retry in " + Countdown.short(until: retry, now: now)
    }

    func glances(now: Date) -> [Glance] {
        return ProviderKind.allCases.compactMap { kind in
            guard kind == .deepseek ? shouldShowDeepSeek : shouldShowQuotaProvider(kind) else { return nil }
            let quota = snapshot.quotas[kind]
            let previous = quotaHistory[kind]?.last { (quota?.fetchedAt.timeIntervalSince($0.fetchedAt) ?? 0) >= 600 }
            var row = Glance(kind: kind, quota: quota, previous: previous,
                          balance: balances[kind], burn: burn, pulse: pulse(for: kind, now: now)?.signalStatus,
                          now: now, maxAge: quotaMaxAge)
            if kind == .gemini && usingCompanion && row.stale {
                row.subtitle = "Last known · Check Chrome sync tab"
            } else if row.stale, let status = retryStatus(kind, now: now) {
                row.retrying = true
                row.needsReconnect = false
                row.subtitle = row.value == "—" ? status : "Last known · " + status
            } else if row.needsReconnect {
                row.subtitle = kind == .gemini ? "Session expired"
                    : (kind == .minimax || kind == .deepseek) ? "Key rejected"
                    : "Needs sign-in"
            }
            return row
        }
    }

    func saveKey(_ key: String, for kind: ProviderKeyKind) -> Bool {
        let ok = ProviderKeys.save(key, for: kind)
        if ok {
            keyCacheGeneration &+= 1
            configuredKeys.insert(kind)
            if kind == .gemini { clearGeminiQuota() }
            refresh(reason: "key-saved")
        }
        return ok
    }

    func removeKey(_ kind: ProviderKeyKind) {
        guard ProviderKeys.delete(kind) else { return }
        keyCacheGeneration &+= 1
        configuredKeys.remove(kind)
        switch kind {
        case .gemini:
            clearGeminiQuota()
        case .minimax:
            QuotaCache.remove(.minimax)
            snapshot.quotas[.minimax] = nil
        case .deepseek:
            balances[.deepseek] = nil
        }
        refresh(reason: "key-removed")
    }

    func hasKey(_ kind: ProviderKeyKind) -> Bool { configuredKeys.contains(kind) }

    var hasGeminiOAuth: Bool { isSample ? false : GeminiOAuthAuth.hasCredentials() }

    nonisolated private static let diagnosticLock = NSLock()
    nonisolated private static let maxDiagnosticBytes: UInt64 = 256 * 1024
    nonisolated private static let trimmedDiagnosticBytes = 64 * 1024

    nonisolated static func appendDiagnostic(_ message: String) {
        let line = String(format: "%.3f ", Date().timeIntervalSince1970) + message + "\n"
        guard let data = line.data(using: .utf8) else { return }
        let url = Paths.supportDirectory.appendingPathComponent("diagnostics.log")
        diagnosticLock.lock()
        defer { diagnosticLock.unlock() }
        try? FileManager.default.createDirectory(at: Paths.supportDirectory, withIntermediateDirectories: true)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? UInt64,
           size >= maxDiagnosticBytes,
           let existing = try? Data(contentsOf: url) {
            var trimmed = Data(existing.suffix(trimmedDiagnosticBytes))
            trimmed.append(data)
            try? trimmed.write(to: url, options: .atomic)
            return
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    func connectGeminiFromChrome() {
        guard !isConnectingGemini else { return }
        isConnectingGemini = true
        geminiConnectError = nil
        geminiConnectStatus = "Reading Gemini session from Chrome…"
        geminiNeedsPrivacyAccess = false
        Self.appendDiagnostic("chrome_import start")

        Task {
            let result = await Task.detached(priority: .userInitiated) {
                await ChromeGeminiImporter.importFromChrome(log: { msg in
                    Self.appendDiagnostic(msg)
                })
            }.value

            switch result {
            case .success(let imported):
                guard ProviderKeys.save(imported.cookies, for: .gemini) else {
                    Self.appendDiagnostic("chrome_import save_keychain_failed")
                    self.geminiConnectStatus = nil
                    self.geminiConnectError = "Found Chrome session, but could not save it to Keychain."
                    self.isConnectingGemini = false
                    return
                }
                QuotaCache.save(imported.quota)
                self.keyCacheGeneration &+= 1
                self.configuredKeys.insert(.gemini)
                self.quotaHistory[.gemini] = nil
                self.snapshot.quotas[.gemini] = imported.quota
                self.lastUpdatedAt = Date()
                self.geminiSessionChanged = true
                self.geminiConnectError = nil
                self.geminiNeedsPrivacyAccess = false
                self.geminiConnectStatus = "Connected from Chrome (\(imported.profileName))"
                self.isConnectingGemini = false
                Self.appendDiagnostic("chrome_import connected profile=\(imported.profileName)")
                self.refresh(reason: "gemini-chrome-import")
            case .failure(let error):
                Self.appendDiagnostic("chrome_import failed=\(error)")
                self.geminiConnectStatus = nil
                self.geminiConnectError = error.message
                self.geminiNeedsPrivacyAccess = (error == .chromeAccessDenied)
                self.isConnectingGemini = false
            }
        }
    }

    private func clearGeminiQuota() {
        quotaHistory[.gemini] = nil
        geminiConnectStatus = nil
        geminiConnectError = nil
        QuotaCache.remove(.gemini)
        snapshot.quotas[.gemini] = nil
        geminiSessionChanged = true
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
        try? FileManager.default.createDirectory(at: Paths.supportDirectory, withIntermediateDirectories: true)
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
    /// README screenshot and QA suite. It never scans, calls an API, or touches
    /// UserDefaults or disk caches.
    static func sample(low: Bool = false, stale: Bool = false) -> UsageStore {
        let store = UsageStore(loadCaches: false)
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
        if var claude = snapshot.quotas[.claude] {
            if low {
                claude.fetchedAt = now.addingTimeInterval(-1200)
                claude.windows[1].usedPercent = 91
                store.quotaHistory[.claude] = [claude]
                claude.fetchedAt = now
                claude.windows[1].usedPercent = 94
            }
            if stale {
                claude.fetchedAt = now.addingTimeInterval(-1920)
                claude.error = "Refresh failed — showing last reading"
            }
            snapshot.quotas[.claude] = claude
        }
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
        snapshot.quotas[.gemini] = PlanQuota(
            provider: .gemini,
            planName: nil,
            windows: [
                QuotaWindow(id: "five_hour", label: "5-hour", usedPercent: 25, windowSeconds: 5 * 3600,
                            resetsAt: now.addingTimeInterval(3 * 3600)),
                QuotaWindow(id: "weekly", label: "Weekly", usedPercent: 8, windowSeconds: 7 * 86400,
                            resetsAt: now.addingTimeInterval(4 * 86400))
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
        store.lastUpdatedAt = now
        store.balances[.deepseek] = BalanceReading(
            total: 42.10, currency: "USD", granted: 2.00, toppedUp: 40.10,
            isAvailable: true, fetchedAt: now
        )
        store.burn = BurnEstimate(perDay: 1.20, daysLeft: 35, windowDays: 6)
        store.configuredKeys = [.gemini, .minimax, .deepseek]
        store.modelPulses = [
            .claude: ModelPulseReading(
                provider: .claude,
                status: .green,
                verdict: "Looking solid",
                summary: "Normal complaint volume over the past hour."
            ),
            .codex: ModelPulseReading(
                provider: .codex,
                status: .green,
                verdict: "Looking solid",
                summary: "Normal complaint volume over the past hour."
            ),
            .gemini: ModelPulseReading(
                provider: .gemini,
                status: .yellow,
                verdict: "Mixed reports",
                summary: "Slightly elevated reports of slow responses.",
                crowdVotes1h: 7,
                baselineRatio: 1.8
            ),
            .deepseek: ModelPulseReading(
                provider: .deepseek,
                status: .green,
                verdict: "Looking solid",
                summary: "Normal complaint volume over the past hour."
            )
        ]
        return store
    }

    /// An empty store with no connected providers or local activity, used for
    /// empty-state QA rendering without touching UserDefaults or disk caches.
    static func sampleEmpty() -> UsageStore {
        let store = UsageStore(loadCaches: false)
        let now = Date()
        var snapshot = UsageSnapshot()
        snapshot.scannedAt = now
        store.snapshot = snapshot
        store.lastUpdatedAt = now
        store.balances = [:]
        store.modelPulses = [:]
        store.burn = nil
        store.configuredKeys = []
        return store
    }

    /// A single-provider store reproducing a stale Claude auth-error state
    /// (Keychain denied with a 10h-old cached reading), used for visual QA.
    static func sampleAuthError() -> UsageStore {
        let store = UsageStore(loadCaches: false)
        let now = Date()
        var snapshot = UsageSnapshot()
        snapshot.quotas[.claude] = PlanQuota(
            provider: .claude,
            planName: "MAX",
            windows: [
                QuotaWindow(
                    id: "five_hour",
                    label: "5-hour",
                    usedPercent: 17,
                    windowSeconds: 5 * 3600,
                    resetsAt: now.addingTimeInterval(-5 * 3600)
                ),
                QuotaWindow(
                    id: "seven_day",
                    label: "Weekly",
                    usedPercent: 94,
                    windowSeconds: 7 * 86400,
                    resetsAt: now.addingTimeInterval(2 * 86400 + 10 * 3600)
                )
            ],
            fetchedAt: now.addingTimeInterval(-10 * 3600),
            source: .live,
            error: "Keychain denied access to Claude Code — click Retry or sign in again — showing last reading"
        )
        snapshot.scannedAt = now
        store.snapshot = snapshot
        store.lastUpdatedAt = now.addingTimeInterval(-10 * 3600)
        store.balances = [:]
        store.burn = nil
        store.configuredKeys = []
        store.modelPulses = [
            .claude: ModelPulseReading(
                provider: .claude,
                status: .green,
                verdict: "Looking solid",
                summary: "Mostly smooth sailing — just a couple isolated gripes, nothing unusual."
            )
        ]
        return store
    }
}

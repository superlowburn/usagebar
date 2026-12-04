import SwiftUI
import UsageBarCore

enum ProviderTheme {
    static func color(for kind: ProviderKind) -> Color {
        switch kind {
        case .claude: return Color(red: 0.85, green: 0.45, blue: 0.25)
        case .codex: return Color(red: 0.10, green: 0.65, blue: 0.50)
        case .minimax: return Color(red: 0.60, green: 0.35, blue: 0.90)
        case .deepseek: return Color(red: 0.25, green: 0.45, blue: 0.95)
        }
    }

    static func initial(for kind: ProviderKind) -> String {
        switch kind {
        case .claude: return "C"
        case .codex: return "X"
        case .minimax: return "M"
        case .deepseek: return "D"
        }
    }

    static func severity(_ left: Double) -> Color {
        if left <= 5 { return .red }
        if left <= 20 { return .orange }
        return .green
    }
}

struct MenuBarLabelView: View {
    @ObservedObject var store: UsageStore

    var body: some View {
        Group {
            switch store.settings.labelMode {
            case .icon:
                Image(nsImage: MenuBarIcon.image())
            case .quota:
                Text(store.menuBarText)
                    .foregroundStyle(severityColor)
            case .tokens:
                Text("\(Format.tokens(store.todayTokens)) tok today")
            case .cost:
                Text("\(Format.money(store.todayCost, symbol: store.currencySymbol)) est.")
            }
        }
        .font(.system(size: 12, weight: .medium))
        .monospacedDigit()
        .help(store.tooltip)
    }

    private var severityColor: Color {
        guard let left = store.tightestLeft else { return .primary }
        return ProviderTheme.severity(left)
    }
}

struct PopoverView: View {
    @ObservedObject var store: UsageStore
    var openSettings: () -> Void = {}
    @State private var period: Period = .today
    @State private var expanded: Set<ProviderKind> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            TimelineView(.periodic(from: .now, by: 15)) { context in
                cardStack(now: context.date)
            }
            Divider()
            usageSection
            Divider()
            footer
        }
        .frame(width: 384)
        .onAppear {
            store.refresh(reason: "popover")
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Usage")
                .font(.system(size: 13, weight: .semibold))
            if store.isScanning {
                ProgressView().controlSize(.small)
            }
            Spacer()
            Text(Format.relative(store.snapshot.quotas[.claude]?.fetchedAt))
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            Button {
                store.reloadPricing()
                store.refresh(reason: "manual")
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Refresh now")
            .disabled(store.isScanning)

            Menu {
                Button("Settings…") { openSettings() }
                Divider()
                Button("Open pricing.json…") { store.openPricingFile() }
                Button("Show pricing file in Finder") { store.revealPricingFile() }
                Button("Reset prices to bundled") { store.resetPricingToBundled() }
                Divider()
                Button("Quit UsageBar") { NSApplication.shared.terminate(nil) }
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 22)
            .help("Settings")
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private func cardStack(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach([ProviderKind.claude, .codex, .minimax]) { kind in
                QuotaCardView(
                    kind: kind,
                    quota: store.snapshot.quotas[kind],
                    detail: store.totals(for: period).first { $0.kind == kind },
                    period: period,
                    symbol: store.currencySymbol,
                    now: now,
                    isExpanded: expanded.contains(kind),
                    hasLocalLogs: store.snapshot.activities[kind]?.sourceFiles ?? 0 > 0,
                    openSettings: openSettings,
                    toggle: { toggle(kind) }
                )
            }
            BalanceCardView(
                balance: store.balances[.deepseek],
                burn: store.burn,
                openSettings: openSettings
            )
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
    }

    private var usageSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Local logs · estimated")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("Period", selection: $period) {
                    ForEach(Period.allCases) { p in
                        Text(p.title).tag(p)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 210)
            }
            combinedUsageLine
            Text("Quota comes from each provider's own usage API; tokens and cost are read from local Claude Code and Codex logs and priced with your pricing.json.")
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var combinedUsageLine: some View {
        let combined = Aggregator.combined(store.totals(for: period))
        let label = period == .today ? "Today" : period.title
        return HStack(spacing: 6) {
            Text("\(label): \(Format.tokens(combined.tokens.total)) tokens")
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
            Text("·").foregroundStyle(.tertiary)
            Text("\(Format.money(combined.cost, symbol: store.currencySymbol)) est.")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer()
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("Scanned \(Format.relative(store.snapshot.scannedAt))")
                if store.isScanning { Text("· scanning") }
                Spacer()
                Text("\(store.snapshot.fileCount) log files")
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)

            let unpriced = Aggregator.unpricedModels(store.totals(for: period))
            if !unpriced.isEmpty {
                Text("Unpriced model(s) using default rates: \(unpriced.joined(separator: ", "))")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
            }
            if let error = store.lastError {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func toggle(_ kind: ProviderKind) {
        if expanded.contains(kind) {
            expanded.remove(kind)
        } else {
            expanded.insert(kind)
        }
    }
}

struct QuotaCardView: View {
    let kind: ProviderKind
    let quota: PlanQuota?
    let detail: ProviderTotals?
    let period: Period
    let symbol: String
    let now: Date
    let isExpanded: Bool
    let hasLocalLogs: Bool
    let openSettings: () -> Void
    let toggle: () -> Void

    private var needsKey: Bool {
        guard let quota else { return false }
        return quota.windows.isEmpty && quota.error == "Add key in Settings"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            titleRow
            if let quota, !quota.windows.isEmpty {
                ForEach(quota.windows) { window in
                    windowRow(window)
                }
                if let error = quota.error {
                    Text(error)
                        .font(.system(size: 9))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if needsKey {
                addKeyRow
            } else if let quota, let error = quota.error {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Checking quota…")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            localLine
            if isExpanded { breakdown }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.045)))
    }

    private var titleRow: some View {
        HStack(spacing: 7) {
            ZStack {
                Circle().fill(ProviderTheme.color(for: kind).opacity(0.18))
                Text(ProviderTheme.initial(for: kind))
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(ProviderTheme.color(for: kind))
            }
            .frame(width: 20, height: 20)

            Text(kind.displayName)
                .font(.system(size: 12, weight: .semibold))

            if let plan = quota?.planName {
                Text(plan)
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(ProviderTheme.color(for: kind).opacity(0.16)))
                    .foregroundStyle(ProviderTheme.color(for: kind))
            }
            Spacer()
            if let quota, quota.hasWindows {
                Text(quota.isLive ? "live" : quota.source.label)
                    .font(.system(size: 9))
                    .foregroundStyle(quota.isLive ? Color.secondary : Color.orange)
            }
        }
    }

    private var addKeyRow: some View {
        HStack(spacing: 6) {
            Text("Add key in Settings")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            Button("Settings…", action: openSettings)
                .controlSize(.mini)
                .buttonStyle(.borderless)
        }
    }

    private func windowRow(_ window: QuotaWindow) -> some View {
        let color = ProviderTheme.severity(window.leftPercent)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.displayLabel)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(QuotaSummary.percentText(window.leftPercent)) left")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(color)
                    .monospacedDigit()
            }
            ProgressView(value: min(max(window.usedPercent / 100, 0), 1))
                .progressViewStyle(.linear)
                .tint(color)
            HStack {
                if let resets = window.resetsAt {
                    Text("resets in \(Countdown.short(until: resets, now: now))")
                        .monospacedDigit()
                    Spacer()
                    Text(resets.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                } else {
                    Text("reset time unknown")
                }
            }
            .font(.system(size: 9))
            .foregroundStyle(.tertiary)
        }
    }

    private var localLine: some View {
        Button(action: toggle) {
            HStack(spacing: 4) {
                Text(localText)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer(minLength: 2)
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!hasLocalLogs)
    }

    private var localText: String {
        let label = period == .today ? "Today" : period.title
        guard hasLocalLogs else {
            return "No local \(kind.displayName) token log on this Mac"
        }
        guard let detail, detail.availability.isAvailable else {
            return "No local token log on this Mac"
        }
        guard detail.hasActivity else {
            return "No \(kind.displayName) tokens \(period == .today ? "today" : "in this range")"
        }
        return "\(label): \(Format.tokens(detail.tokens.total)) tokens · \(Format.money(detail.cost, symbol: symbol)) est."
    }

    private var breakdown: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let detail, detail.hasActivity {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 2) {
                    GridRow {
                        tokenCell("Input", detail.tokens.input)
                        tokenCell("Output", detail.tokens.output)
                    }
                    GridRow {
                        tokenCell("Cache read", detail.tokens.cacheRead)
                        tokenCell("Cache write", detail.tokens.cacheWrite)
                    }
                }
                ForEach(detail.models) { model in
                    HStack(spacing: 6) {
                        Text(model.model)
                            .font(.system(size: 10))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(model.priced ? Color.primary : Color.orange)
                        Spacer(minLength: 4)
                        Text(Format.tokens(model.tokens.total))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Text(Format.money(model.cost, symbol: symbol))
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .frame(minWidth: 50, alignment: .trailing)
                    }
                }
            } else {
                Text(hasLocalLogs ? "No records in \(period.title.lowercased())" : "UsageBar reads Claude Code and Codex logs only; this provider has none on this Mac")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func tokenCell(_ title: String, _ value: Int) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
            Text(Format.exactTokens(value))
                .font(.system(size: 9, weight: .medium))
                .monospacedDigit()
        }
    }
}

struct BalanceCardView: View {
    let balance: BalanceReading?
    let burn: BurnEstimate?
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                ZStack {
                    Circle().fill(ProviderTheme.color(for: .deepseek).opacity(0.18))
                    Text("D")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(ProviderTheme.color(for: .deepseek))
                }
                .frame(width: 20, height: 20)
                Text("DeepSeek")
                    .font(.system(size: 12, weight: .semibold))
                Text("prepaid")
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(ProviderTheme.color(for: .deepseek).opacity(0.16)))
                    .foregroundStyle(ProviderTheme.color(for: .deepseek))
                Spacer()
                if let balance {
                    Text(balance.error == nil ? "live" : "stale")
                        .font(.system(size: 9))
                        .foregroundStyle(balance.error == nil ? Color.secondary : Color.orange)
                }
            }

            if let balance, balance.error == nil || balance.error == "Add key in Settings" {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(balance.symbol)\(String(format: "%.2f", balance.total))")
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("balance")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Text("Money left on a pay-per-token account — not a quota percentage")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                if let burn {
                    Text(burnText(burn, symbol: balance.symbol))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            if let balance, let error = balance.error, error != "Add key in Settings" {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
            }

            if balance == nil || balance?.error == "Add key in Settings" {
                HStack(spacing: 6) {
                    Text(balance == nil ? "Add key in Settings" : "Last known balance — add key in Settings")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Button("Settings…", action: openSettings)
                        .controlSize(.mini)
                        .buttonStyle(.borderless)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.045)))
    }

    private func burnText(_ burn: BurnEstimate, symbol: String) -> String {
        let perDay = String(format: "%@%.2f", symbol, burn.perDay)
        guard let days = burn.daysLeft else {
            return "Burning about \(perDay)/day"
        }
        let rounded = days >= 10 ? String(format: "%.0f days", days) : String(format: "%.1f days", days)
        return "Burning about \(perDay)/day over \(burn.windowDays) days · ~\(rounded) left"
    }
}

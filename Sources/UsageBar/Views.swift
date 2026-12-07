import SwiftUI
import UsageBarCore

enum ProviderTheme {
    static func color(for kind: ProviderKind) -> Color {
        switch kind {
        case .claude: return Color(red: 0.85, green: 0.45, blue: 0.25)
        case .codex: return Color(red: 0.10, green: 0.65, blue: 0.50)
        case .gemini: return Color(red: 0.26, green: 0.57, blue: 0.95)
        case .minimax: return Color(red: 0.60, green: 0.35, blue: 0.90)
        case .deepseek: return Color(red: 0.25, green: 0.45, blue: 0.95)
        }
    }

    static func initial(for kind: ProviderKind) -> String {
        switch kind {
        case .claude: return "C"
        case .codex: return "X"
        case .gemini: return "G"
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

private struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct PopoverView: View {
    @ObservedObject var store: UsageStore
    var openSettings: () -> Void = {}
    var heightLimit: CGFloat?
    var onPreferredHeight: ((CGFloat) -> Void)? = nil
    @State private var period: Period = .today
    @State private var expanded: Set<ProviderKind> = []
    @State private var measuredHeight: CGFloat = 0

    var body: some View {
        let limit = heightLimit ?? 900
        let needsScroll = measuredHeight > limit + 1
        let targetHeight: CGFloat? = measuredHeight > 0 ? min(measuredHeight, limit) : nil

        Group {
            if needsScroll {
                ScrollView(.vertical) {
                    measuredContent
                }
            } else {
                measuredContent
            }
        }
        .frame(width: 384, height: targetHeight, alignment: .top)
        .onPreferenceChange(ContentHeightKey.self) { height in
            guard height > 0 else { return }
            measuredHeight = height
            onPreferredHeight?(height)
        }
    }

    private var measuredContent: some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: ContentHeightKey.self, value: geo.size.height)
                }
            )
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            TimelineView(.periodic(from: .now, by: 15)) { context in
                cardStack(now: context.date)
            }
            Divider()
            usageSection
            footer
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("UsageBar")
                .font(.system(size: 13, weight: .bold))
            if store.isScanning {
                ProgressView().controlSize(.small)
            }
            Spacer()
            Text("Updated \(Format.relative(store.snapshot.scannedAt))")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .help("Last local scan · \(store.snapshot.fileCount) log files")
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
                if let release = store.availableUpdate {
                    Button("Install Update v\(release.version)…") { store.installAvailableUpdate() }
                } else {
                    Button("Check for Updates…") { store.checkForUpdates(manual: true) }
                }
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
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private func isOptionalUnconnected(_ kind: ProviderKind) -> Bool {
        if kind == .deepseek {
            guard let b = store.balances[.deepseek] else { return true }
            return b.error == "Add key in Settings" && !b.isAvailable
        }
        if kind == .minimax {
            guard let q = store.snapshot.quotas[.minimax] else { return !store.hasKey(.minimax) }
            return !q.hasWindows && (q.error == "Add key in Settings" || !store.hasKey(.minimax))
        }
        return false
    }

    private func cardStack(now: Date) -> some View {
        let totals = store.totals(for: period)
        let visibleQuotaKinds = [ProviderKind.claude, .codex, .gemini, .minimax].filter { !isOptionalUnconnected($0) }
        let showDeepSeek = !isOptionalUnconnected(.deepseek)
        var unconnectedNames: [String] = []
        if !showDeepSeek { unconnectedNames.append("DeepSeek") }
        if isOptionalUnconnected(.minimax) { unconnectedNames.append("MiniMax") }

        return VStack(alignment: .leading, spacing: 7) {
            ForEach(visibleQuotaKinds) { kind in
                QuotaCardView(
                    kind: kind,
                    quota: store.snapshot.quotas[kind],
                    pulse: store.modelPulses[kind],
                    detail: totals.first { $0.kind == kind },
                    period: period,
                    symbol: store.currencySymbol,
                    now: now,
                    isExpanded: expanded.contains(kind),
                    hasLocalLogs: store.snapshot.activities[kind]?.sourceFiles ?? 0 > 0,
                    openSettings: openSettings,
                    reconnectGemini: { store.connectGeminiFromChrome() },
                    toggle: { toggle(kind) }
                )
            }
            if showDeepSeek {
                BalanceCardView(
                    balance: store.balances[.deepseek],
                    pulse: store.modelPulses[.deepseek],
                    burn: store.burn,
                    openSettings: openSettings
                )
            }
            if !unconnectedNames.isEmpty {
                Button(action: openSettings) {
                    HStack(spacing: 6) {
                        Image(systemName: "plus.circle")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Text("Connect \(unconnectedNames.joined(separator: " or "))")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("Add →")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .foregroundStyle(Color.primary.opacity(0.14))
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    private var usageSection: some View {
        HStack(spacing: 8) {
            combinedUsageLine
            Spacer(minLength: 0)
            Picker("Period", selection: $period) {
                ForEach(Period.allCases) { p in
                    Text(p.title).tag(p)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    private var combinedUsageLine: some View {
        let combined = Aggregator.combined(store.totals(for: period))
        return HStack(spacing: 6) {
            Text("\(Format.tokens(combined.tokens.total)) tokens")
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
            Text("·").foregroundStyle(.tertiary)
            Text("\(Format.money(combined.cost, symbol: store.currencySymbol)) est.")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .help("Claude Code and Codex local logs · estimated cost")
    }

    private var footer: some View {
        let unpriced = Aggregator.unpricedModels(store.totals(for: period))
        return VStack(alignment: .leading, spacing: 3) {
            if !unpriced.isEmpty {
                Text("Default pricing for \(unpriced.count) \(unpriced.count == 1 ? "model" : "models")")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .help(unpriced.joined(separator: ", "))
            }
            if let error = store.lastError {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, !unpriced.isEmpty || store.lastError != nil ? 6 : 0)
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
    let pulse: ModelPulseReading?
    let detail: ProviderTotals?
    let period: Period
    let symbol: String
    let now: Date
    let isExpanded: Bool
    let hasLocalLogs: Bool
    let openSettings: () -> Void
    let reconnectGemini: () -> Void
    let toggle: () -> Void

    private var isLimitReached: Bool {
        guard let quota, !quota.windows.isEmpty else { return false }
        return quota.windows.contains { $0.leftPercent <= 0.5 }
    }

    private var isGeminiExpired: Bool {
        kind == .gemini && (quota?.error?.localizedCaseInsensitiveContains("expired") == true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            titleRow
            if isGeminiExpired {
                inlineFixRow(message: "Session expired", buttonTitle: "Reconnect", action: reconnectGemini)
            } else if let quota, !quota.windows.isEmpty {
                ForEach(quota.windows) { window in
                    windowRow(window)
                }
                if let error = quota.error {
                    Text(error)
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if let error = quota?.error,
                      kind == .gemini || error == "Add key in Settings" {
                connectionRow(kind == .gemini ? "Not connected yet" : error)
            } else if let quota, let error = quota.error {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Checking limit…")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            if hasLocalLogs {
                localLine
                if isExpanded { breakdown }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 11)
                .fill(isLimitReached ? Color.red.opacity(0.07) : Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11)
                .strokeBorder(isLimitReached ? Color.red.opacity(0.28) : Color.primary.opacity(0.07), lineWidth: 1)
        )
    }

    private var titleRow: some View {
        HStack(spacing: 7) {
            ZStack {
                Circle().fill(ProviderTheme.color(for: kind).opacity(0.18))
                Text(ProviderTheme.initial(for: kind))
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(ProviderTheme.color(for: kind))
            }
            .frame(width: 18, height: 18)

            Text(kind.displayName)
                .font(.system(size: 12.5, weight: .semibold))

            if let plan = quota?.planName {
                Text(plan.uppercased())
                    .font(.system(size: 8.5, weight: .bold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(ProviderTheme.color(for: kind).opacity(0.16)))
                    .foregroundStyle(ProviderTheme.color(for: kind))
            }
            Spacer()
            if let pulse {
                LoboPulseDot(pulse: pulse)
            } else if let quota, quota.hasWindows, !quota.isLive {
                Text("cached")
                    .font(.system(size: 9))
                    .foregroundStyle(.orange)
            }
        }
    }

    private func inlineFixRow(message: String, buttonTitle: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(message)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.orange)
            Spacer()
            Button(buttonTitle, action: action)
                .font(.system(size: 10, weight: .semibold))
                .controlSize(.mini)
                .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.orange.opacity(0.12)))
    }

    private func connectionRow(_ message: String) -> some View {
        HStack(spacing: 6) {
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(kind == .gemini ? "Connect…" : "Settings…", action: openSettings)
                .controlSize(.mini)
                .buttonStyle(.bordered)
        }
    }

    private func windowRow(_ window: QuotaWindow) -> some View {
        let color = ProviderTheme.severity(window.leftPercent)
        let fraction = max(0.02, min(1.0, window.leftPercent / 100.0))
        let isEmpty = window.leftPercent <= 0.5
        let labelText = isEmpty ? "Limit reached" : "\(window.displayLabel) limit"
        let resetText: String? = window.resetsAt.map { reset in
            let cd = Countdown.short(until: reset, now: now)
            return cd == "due" ? "Resetting now" : "Resets in \(cd)"
        }

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(labelText)
                    .font(.system(size: 11))
                    .foregroundStyle(isEmpty ? color : .secondary)
                Spacer(minLength: 4)
                Text("\(QuotaSummary.percentText(window.leftPercent)) left")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(color)
                    .monospacedDigit()
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule()
                        .fill(color)
                        .frame(width: max(4, geo.size.width * fraction))
                }
            }
            .frame(height: 6)

            if let resetText {
                Text(resetText)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .help(window.resetsAt?.formatted(date: .abbreviated, time: .shortened) ?? "")
            }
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
        guard hasLocalLogs else { return "Idle" }
        guard let detail, detail.availability.isAvailable else { return "Idle" }
        guard detail.hasActivity else {
            return period == .today ? "Idle today" : "Idle (\(period.title.lowercased()))"
        }
        return "\(label): \(Format.money(detail.cost, symbol: symbol)) est. · \(Format.tokens(detail.tokens.total)) tok"
    }

    private var breakdown: some View {
        VStack(alignment: .leading, spacing: 4) {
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
    let pulse: ModelPulseReading?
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
                .frame(width: 17, height: 17)
                Text("DeepSeek")
                    .font(.system(size: 12, weight: .semibold))
                Text("prepaid")
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(ProviderTheme.color(for: .deepseek).opacity(0.16)))
                    .foregroundStyle(ProviderTheme.color(for: .deepseek))
                if let pulse {
                    LoboPulseDot(pulse: pulse)
                }
                Spacer()
                if let balance, balance.error == nil || balance.error == "Add key in Settings" {
                    Text("\(balance.symbol)\(String(format: "%.2f", balance.total))")
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .accessibilityLabel("Balance \(balance.symbol)\(String(format: "%.2f", balance.total))")
                }
            }

            if let balance, let burn, balance.error == nil {
                Text(burnText(burn, symbol: balance.symbol))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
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
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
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

struct LoboPulseDot: View {
    let pulse: ModelPulseReading

    private var dotColor: Color {
        switch pulse.status {
        case .green: return .green
        case .yellow: return .orange
        case .red: return .red
        }
    }

    private var label: String {
        switch pulse.status {
        case .green: return "Solid"
        case .yellow: return "Mixed"
        case .red: return "Rough day"
        }
    }

    var body: some View {
        Button {
            NSWorkspace.shared.open(LoboPulseClient.siteURL)
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                Text(label)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(dotColor)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(dotColor.opacity(0.14)))
        }
        .buttonStyle(.plain)
        .help(pulse.tooltip)
    }
}

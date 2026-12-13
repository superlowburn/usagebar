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

    static func symbol(for kind: ProviderKind) -> String {
        switch kind {
        case .claude: return "sun.max.fill"
        case .codex: return "terminal.fill"
        case .gemini: return "sparkle"
        case .minimax: return "waveform"
        case .deepseek: return "water.waves"
        }
    }

    static func severity(_ left: Double) -> Color {
        if left <= 5 { return .red }
        if left <= 20 { return .orange }
        return .green
    }
}

private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct PopoverView: View {
    @ObservedObject var store: UsageStore
    var openSettings: () -> Void = {}
    var openProvidersSettings: (() -> Void)? = nil
    var closePopover: () -> Void = {}
    var heightLimit: CGFloat?
    var onPreferredHeight: ((CGFloat) -> Void)? = nil
    @State private var period: Period = .today
    @State var expanded: ProviderKind? = nil
    @State private var measuredHeight: CGFloat = 0

    private var hasAnyLocalLogs: Bool {
        store.snapshot.activities.values.contains { $0.sourceFiles > 0 }
    }

    private var providersAction: () -> Void {
        openProvidersSettings ?? openSettings
    }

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
        .frame(width: 360, height: targetHeight, alignment: .top)
        .onPreferenceChange(ContentHeightKey.self) { height in
            guard height > 0 else { return }
            measuredHeight = height
            onPreferredHeight?(height)
        }
    }

    private var measuredContent: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            timelineContent(now: context.date)
                .task(id: context.date) {
                    store.refreshIfResetPassed(now: context.date)
                }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: ContentHeightKey.self, value: geo.size.height)
            }
        )
    }

    private func timelineContent(now: Date) -> some View {
        let rows = store.glances(now: now)
        let outdated = rows.filter(\.stale).count
        return VStack(alignment: .leading, spacing: 0) {
            header(now: now, outdated: outdated)
            cardStack(rows, now: now)
            if hasAnyLocalLogs {
                Divider()
                usageSection
            }
            footer
        }
    }

    private func header(now: Date, outdated: Int) -> some View {
        HStack(spacing: 8) {
            Text("UsageBar")
                .font(.system(size: 16, weight: .bold))
            if store.isScanning {
                ProgressView()
                    .controlSize(.mini)
            }
            Spacer(minLength: 4)
            Text(outdated > 0 ? "\(outdated) outdated" : "Updated \(Format.relative(store.lastUpdatedAt ?? store.snapshot.scannedAt, now: now))")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help("Last refresh · \(store.snapshot.fileCount) log files")
            Button {
                store.reloadPricing()
                store.refresh(reason: "manual")
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.75))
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
                Button("Quit UsageBar") { NSApplication.shared.terminate(nil) }
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .overlay(alignment: .topTrailing) {
                        if store.availableUpdate != nil {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 5.5, height: 5.5)
                                .offset(x: 2, y: -2)
                        }
                    }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 22)
            .help(store.availableUpdate.map { "Settings · Update v\($0.version) available" } ?? "Settings")
        }
        .padding(.horizontal, 14)
        .padding(.top, 11)
        .padding(.bottom, 9)
    }

    @ViewBuilder
    private func cardStack(_ rows: [Glance], now: Date) -> some View {
        if rows.isEmpty {
            emptyStateCard.padding(12)
        } else {
            GlanceBanner(rows: rows).padding(.horizontal, 10).padding(.bottom, 5)
            ForEach(rows) { row in
                let kind = row.id
                let pulse = store.pulse(for: kind, now: now)
                if kind != rows.first?.id { Divider().padding(.leading, 14) }
                ProviderRow(row: row, expanded: expanded == kind) {
                    expanded = expanded == kind ? nil : kind
                }
                if expanded == kind {
                    VStack(alignment: .leading, spacing: 9) {
                        if let pulse {
                            HStack {
                                LoboPulseDot(pulse: pulse, onOpen: closePopover)
                                Text(pulse.verdict).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if kind == .deepseek {
                            BalanceCardView(balance: store.balances[kind], burn: row.stale ? nil : store.burn,
                                            openSettings: providersAction)
                        } else {
                            QuotaCardView(kind: kind, quota: store.snapshot.quotas[kind],
                                          detail: store.totals(for: period).first { $0.kind == kind },
                                          period: period, symbol: store.currencySymbol, now: now,
                                          hasLocalLogs: store.snapshot.activities[kind]?.sourceFiles ?? 0 > 0,
                                          openSettings: providersAction,
                                          reconnectGemini: { store.connectGeminiFromChrome() })
                        }
                    }
                    .padding(.leading, 54).padding(.trailing, 16).padding(.bottom, 14)
                }
            }
        }
    }

    private var emptyStateCard: some View {
        ProviderCardContainer(isLimitReached: false) {
            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(0.12))
                        .frame(width: 40, height: 40)
                    Image(systemName: "gauge.with.dots.needle.50percent")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
                VStack(spacing: 4) {
                    Text("Connect an AI tool")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Track remaining quota for Claude, Codex, Gemini, MiniMax, or DeepSeek.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Open Settings", action: providersAction)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .padding(.top, 2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .padding(.horizontal, 6)
        }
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
        .padding(.vertical, 7)
    }

    private var combinedUsageLine: some View {
        let combined = Aggregator.combined(store.totals(for: period))
        return HStack(spacing: 5) {
            Text("\(Format.money(combined.cost, symbol: store.currencySymbol)) est.")
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
            Text("·").foregroundStyle(.secondary)
            Text("\(Format.tokens(combined.tokens.total)) tokens")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .help("Local CLI logs · estimated cost")
    }

    @ViewBuilder
    private var footer: some View {
        if let error = store.lastError {
            Text(error)
                .font(.system(size: 10))
                .foregroundStyle(.red)
                .lineLimit(2)
                .padding(.horizontal, 14)
                .padding(.top, hasAnyLocalLogs ? 0 : 2)
                .padding(.bottom, 8)
        }
    }

}

private struct GlanceBanner: View {
    let rows: [Glance]

    private var message: (String, String, String, Color) {
        if let row = rows.priority {
            if let alert = row.alert {
                let alternative = rows.filter(\.canSuggest).max { ($0.left ?? 0) < ($1.left ?? 0) }
                let hint = alternative.map { ". \($0.id.displayName) has \($0.value)." } ?? ""
                return (alert, row.subtitle + hint, "exclamationmark.circle", row.left == 0 ? .red : .orange)
            }
            return ("\(row.id.displayName) needs a refresh", row.subtitle, "clock", .blue)
        }
        if rows.contains(where: { $0.value == "—" }) {
            return ("Checking usage…", "Waiting for provider readings.", "clock", .blue)
        }
        if let row = rows.first(where: \.degraded) {
            return ("\(row.id.displayName) performance issues", "Your usage limits look fine.", "waveform", .orange)
        }
        return ("You’re on track", "No low balances or quota warnings.", "checkmark.circle", .green)
    }

    var body: some View {
        let (title, detail, icon, tint) = message
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: icon).font(.system(size: 16, weight: .medium)).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(.primary.opacity(0.8))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct ProviderRow: View {
    let row: Glance
    let expanded: Bool
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 10) {
                Image(systemName: ProviderTheme.symbol(for: row.id))
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(ProviderTheme.color(for: row.id))
                    .frame(width: 31, height: 31)
                    .background(.background, in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.id.displayName).font(.system(size: 14, weight: .semibold))
                    if row.stale || row.alert != nil || row.performance == nil {
                        Text(row.subtitle).foregroundStyle(.secondary)
                    }
                    if let performance = row.performance { Text(performance).foregroundStyle(.orange) }
                }.font(.system(size: 12))
                Spacer(minLength: 0)
                Text(row.value).font(.system(size: 14, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(row.stale ? Color.secondary : row.alert == nil ? Color.primary : row.left == 0 ? .red : .orange)
                    .fixedSize()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded ? 90 : 0)).accessibilityHidden(true)
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(Color.primary.opacity(hovering || expanded ? 0.045 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
    }
}

private struct ProviderCardContainer<Content: View>: View {
    let isLimitReached: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            content()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(isLimitReached ? Color.red.opacity(0.07) : Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(
                    isLimitReached ? Color.red.opacity(0.28) : Color.primary.opacity(0.08),
                    lineWidth: 1
                )
        )
    }
}

struct QuotaCardView: View {
    let kind: ProviderKind
    let quota: PlanQuota?
    let detail: ProviderTotals?
    let period: Period
    let symbol: String
    let now: Date
    let hasLocalLogs: Bool
    let openSettings: () -> Void
    let reconnectGemini: () -> Void

    private var isGeminiExpired: Bool {
        kind == .gemini && (quota?.error?.localizedCaseInsensitiveContains("expired") == true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let badge = PlanQuota.sanitizedBadgeName(quota?.planName) {
                Text(badge.uppercased()).font(.caption.bold()).foregroundStyle(.secondary)
            }
            if isGeminiExpired {
                inlineFixRow(message: "Session expired", buttonTitle: "Reconnect", action: reconnectGemini)
            } else if let quota, !quota.windows.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(quota.windows) { window in
                        windowRow(window)
                    }
                }
                if let error = quota.error, !error.isEmpty, error != "token refreshed" {
                    Text(error)
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if let error = quota?.error,
                      error == "Add key in Settings"
                        || (kind == .gemini && error == GeminiWebClient.missingSession)
                        || (kind == .minimax && error.localizedCaseInsensitiveContains("rejected")) {
                connectionRow(kind == .gemini ? "Not connected yet" : error)
            } else if let quota, let error = quota.error, !error.isEmpty {
                Text(error)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Checking limit…")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            if hasLocalLogs {
                VStack(alignment: .leading, spacing: 5) {
                    Divider().opacity(0.45)
                    Text(localText).font(.caption).foregroundStyle(.secondary)
                    breakdown
                }
                .padding(.top, 1)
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
                .font(.system(size: 10.5))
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
        let fraction = max(0.0, min(1.0, window.leftPercent / 100.0))
        let isEmpty = window.leftPercent == 0
        let labelText = isEmpty ? "\(window.displayLabel) · Limit reached" : window.displayLabel
        let resetText: String? = window.resetsAt.map { reset in
            let cd = Countdown.short(until: reset, now: now)
            return cd == "due" ? "Reset due · awaiting refresh" : "Resets in \(cd)"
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
                    Capsule().fill(Color.primary.opacity(0.09))
                    Capsule()
                        .fill(color)
                        .frame(width: geo.size.width * fraction)
                }
            }
            .frame(height: 5)

            if let resetText {
                Text(resetText)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .help(window.resetsAt?.formatted(date: .abbreviated, time: .shortened) ?? "")
            }
        }
    }

    private var localText: String {
        let label = period == .today ? "Today" : period.title
        guard hasLocalLogs else { return "Idle" }
        guard let detail, detail.availability.isAvailable else { return "Idle" }
        guard detail.hasActivity else {
            return period == .today ? "Idle today" : "Idle (\(period.title.lowercased()))"
        }
        return "\(label) · \(Format.money(detail.cost, symbol: symbol)) est. · \(Format.tokens(detail.tokens.total)) tokens"
    }

    private var breakdown: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let detail, detail.hasActivity {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 3) {
                    GridRow {
                        tokenCell("Input", detail.tokens.input)
                        tokenCell("Output", detail.tokens.output)
                    }
                    GridRow {
                        tokenCell("Cached", detail.tokens.cacheRead)
                        tokenCell("Cache write", detail.tokens.cacheWrite)
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(detail.models) { model in
                        HStack(spacing: 5) {
                            if !model.priced {
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 5, height: 5)
                            }
                            Text(model.model)
                                .font(.system(size: 10))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 4)
                            Text(Format.tokens(model.tokens.total))
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            Text(Format.money(model.cost, symbol: symbol))
                                .font(.system(size: 10, weight: .medium))
                                .monospacedDigit()
                                .frame(minWidth: 46, alignment: .trailing)
                        }
                        .help(model.priced ? model.model : "Using default pricing")
                    }
                }
            } else {
                Text(hasLocalLogs ? "No records in \(period.title.lowercased())" : "No local logs found on this Mac")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 2)
    }

    private func tokenCell(_ title: String, _ value: Int) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(Format.exactTokens(value))
                .font(.system(size: 9.5, weight: .medium))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct BalanceCardView: View {
    let balance: BalanceReading?
    let burn: BurnEstimate?
    let openSettings: () -> Void
    private var isDepleted: Bool {
        guard let balance, balance.error == nil else { return false }
        return balance.total <= 0.01
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let balance, balance.error == nil || balance.error == "Add key in Settings" {
                HStack(spacing: 8) {
                    Text("Balance")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Text("\(balance.symbol)\(String(format: "%.2f", balance.total))")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(isDepleted ? .red : .primary)
                        .monospacedDigit()
                        .accessibilityLabel("Balance \(balance.symbol)\(String(format: "%.2f", balance.total))")
                }
            } else if balance == nil {
                Text("Checking balance…")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            if let balance, let burn, balance.error == nil {
                Text(burnText(burn, symbol: balance.symbol))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let balance, let error = balance.error {
                if error == "Add key in Settings" {
                    HStack(spacing: 6) {
                        Text("Last known balance — add key in Settings")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Button("Settings…", action: openSettings)
                            .controlSize(.mini)
                            .buttonStyle(.bordered)
                    }
                } else {
                    Text(error)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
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
    var onOpen: () -> Void = {}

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
            onOpen()
        } label: {
            if pulse.status == .green {
                ZStack {
                    Circle()
                        .fill(dotColor.opacity(0.18))
                        .frame(width: 13, height: 13)
                    Circle()
                        .fill(dotColor)
                        .frame(width: 7, height: 7)
                }
                .frame(width: 18, height: 18)
                .contentShape(Circle())
            } else {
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
        }
        .buttonStyle(.plain)
        .help(pulse.tooltip)
        .accessibilityLabel("\(pulse.provider.displayName) status: \(label), \(pulse.verdict)")
    }
}

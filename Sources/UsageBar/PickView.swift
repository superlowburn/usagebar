import SwiftUI
import UsageBarCore

struct PickView: View {
    @ObservedObject var store: UsageStore
    let rows: [Glance]
    let now: Date
    @Binding var explaining: Bool
    @Environment(\.colorScheme) private var scheme

    private var lime: Color { scheme == .dark ? Color(red: 0.76, green: 0.96, blue: 0.39) : Color(red: 0.28, green: 0.46, blue: 0.03) }
    private var aqua: Color { scheme == .dark ? Color.mint : Color.teal }

    var body: some View {
        let ranked = store.advisor.ranked(rows, now: now)
        let models = store.totals(for: .month)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(ranked.first?.prepaidAvailable == true ? "PAID FALLBACK" : "USE NOW", systemImage: "scope")
                    .font(.system(size: 10, weight: .bold)).tracking(1).foregroundStyle(lime)
                Spacer()
                Picker("Task", selection: $store.advisor.task) {
                    ForEach(Advisor.Work.allCases, id: \.self) { work in Text(work.rawValue).tag(work) }
                }.labelsHidden().controlSize(.small).fixedSize()
            }
            if let pick = ranked.first {
                let windows = store.snapshot.quotas[pick.id]?.windows.sorted { $0.leftPercent < $1.leftPercent } ?? []
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(pick.id.displayName).font(.system(size: 30, weight: .bold, design: .rounded))
                        Text(suggestion(pick, models)).font(.system(size: 13, weight: .semibold)).foregroundStyle(lime)
                            .lineLimit(2).help(suggestion(pick, models))
                        Text(headline(pick, ranked: ranked)).font(.callout).fixedSize(horizontal: false, vertical: true).padding(.top, 3)
                    }
                    Spacer(minLength: 0)
                    QuotaOrbit(kind: pick.id, windows: Array(windows.prefix(2)), colors: [lime, aqua])
                }
                if windows.count > 1 {
                    HStack(spacing: 12) {
                        ForEach(Array(windows.prefix(2))) { window in
                            HStack(spacing: 4) {
                                Circle().fill(window.leftPercent <= 20 ? Color.orange : window == windows.first ? lime : aqua).frame(width: 6, height: 6)
                                Text(QuotaSummary.percentText(window.leftPercent)).bold()
                                Text(window.displayLabel).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }.font(.caption)
                }
                if let other = ranked.dropFirst().first {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.branch")
                        Text("Next: " + other.id.displayName).fontWeight(.semibold)
                        Text(other.prepaidAvailable ? "Paid · \(other.value)" : suggestion(other, models) + " · " + other.value)
                            .lineLimit(1).truncationMode(.middle)
                    }.font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("No clear pick").font(.title2.bold())
                Text(rows.contains(where: \.retrying) || store.isScanning ? "Checking provider stats automatically." : "No current, available provider is clear to use. Check the reasons below.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button {
                    explaining.toggle()
                } label: {
                    Label(explaining ? "Hide reasons" : ranked.isEmpty ? "Why no pick?" : "Why this pick?", systemImage: explaining ? "chevron.up" : "chevron.down")
                }.buttonStyle(.plain)
                Spacer()
                if let pick = ranked.first { BreakButton(store: store, kind: pick.id, now: now) }
            }.font(.caption.weight(.medium))
            if explaining {
                ForEach(rows) { row in
                    HStack(alignment: .firstTextBaseline) {
                        Text(row.id.displayName).fontWeight(.semibold).frame(width: 66, alignment: .leading)
                        Text(reason(row)).foregroundStyle(.secondary)
                    }.font(.caption)
                }
                Text("Included plans first, then quota warnings, performance reports, your preference and remaining capacity. Model hints use Picks and 30 days of local activity. Nothing switches automatically.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(15)
        .background(LinearGradient(colors: [lime.opacity(0.09), aqua.opacity(0.06)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(lime.opacity(0.18)))
        .padding(.horizontal, 10)
    }

    private func suggestion(_ row: Glance, _ totals: [ProviderTotals]) -> String {
        store.advisor.suggestion(row.id, models: totals.first { $0.kind == row.id }?.models.sorted { $0.tokens.total > $1.tokens.total }.map(\.model) ?? [])
    }

    private func headline(_ pick: Glance, ranked: [Glance]) -> String {
        guard pick.alert == nil, !pick.prepaidAvailable, pick.performance == nil,
              pick.id != store.advisor.favorite else { return reason(pick) }
        let lead: String
        if let favorite = rows.first(where: { $0.id == store.advisor.favorite }) {
            lead = favorite.id.displayName + (store.advisor.onBreak(favorite.id, now: now) ? " is on break." : favorite.stale ? " needs fresh stats." : favorite.degraded ? " has poor reports." : favorite.alert != nil ? " is running low." : " has mixed reports.")
        } else if ranked.filter({ $0.id.isSubscription && $0.alert == nil && $0.performance == nil }).count > 1 {
            lead = "Most room to work."
        } else {
            lead = "Best available plan."
        }
        return lead + " " + reason(pick)
    }

    private func reason(_ row: Glance) -> String {
        if let until = store.advisor.paused[row.id], until > now { return "On break for " + Countdown.short(until: until, now: now) }
        if row.stale || row.value == "—" { return row.subtitle }
        if row.degraded { return "Poor performance reported." }
        if row.prepaidAvailable { return "Uses prepaid credit (\(row.value)). \(row.subtitle)." }
        if let alert = row.alert { return alert + " · " + row.subtitle }
        let prefix = row.performance != nil ? "Mixed reports. " : store.advisor.favorite == row.id ? "Your first choice. " : ""
        return prefix + row.value + " · " + row.subtitle
    }
}

struct BreakButton: View {
    @ObservedObject var store: UsageStore
    let kind: ProviderKind
    let now: Date

    var body: some View {
        let paused = store.advisor.onBreak(kind, now: now)
        Button {
            store.advisor.paused[kind] = paused ? nil : Date().addingTimeInterval(3600)
        } label: {
            Label(paused ? "Resume \(kind.displayName)" : "Getting stupid?", systemImage: paused ? "play.fill" : "pause.circle")
        }.controlSize(.small)
        .help(paused ? "Allow suggestions again" : "Leave \(kind.displayName) out of suggestions for one hour. No model will be switched.")
    }
}

private struct QuotaOrbit: View {
    let kind: ProviderKind
    let windows: [QuotaWindow]
    let colors: [Color]

    var body: some View {
        ZStack {
            Canvas { context, size in
                context.translateBy(x: size.width / 2, y: size.height / 2)
                for (index, window) in windows.enumerated() {
                    let radius = index == 0 ? 46.0 : 31.0
                    let count = index == 0 ? 84 : 58
                    var ring = context
                    for tick in 0..<count {
                        let progress = Double(tick) / Double(count)
                        let length = 8 + 3 * sin(progress * .pi * 6)
                        let rect = CGRect(x: -1.1, y: -radius - length / 2, width: 2.2, height: length)
                        let tint = window.leftPercent <= 20 ? Color.orange : colors[index]
                        ring.fill(Path(roundedRect: rect, cornerRadius: 1.1), with: .color(progress * 100 < window.leftPercent ? tint : Color.primary.opacity(0.12)))
                        ring.rotate(by: .degrees(360 / Double(count)))
                    }
                }
            }
            Image(systemName: ProviderTheme.symbol(for: kind)).font(.system(size: 21, weight: .semibold))
        }.frame(width: 108, height: 108)
        .help(windows.map { "\($0.displayLabel): \(QuotaSummary.percentText($0.leftPercent)) left" }.joined(separator: "\n"))
        .accessibilityHidden(true)
    }
}

struct CapacityTicks: View {
    let left: Double
    let color: Color
    var body: some View {
        Canvas { context, _ in
            for tick in 0..<22 {
                let rect = CGRect(x: tick * 3, y: 0, width: 2, height: 7)
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(Double(tick) / 22 * 100 < left ? color : Color.primary.opacity(0.13)))
            }
        }.frame(width: 66, height: 7).accessibilityHidden(true)
    }
}

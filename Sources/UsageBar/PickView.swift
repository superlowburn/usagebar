import SwiftUI
import UsageBarCore

struct PickView: View {
    @ObservedObject var store: UsageStore
    let rows: [Glance]
    let now: Date
    @Binding var explaining: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let ranked = store.advisor.ranked(rows, now: now)
        let models = store.totals(for: .month)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                if let pick = ranked.first {
                    Text(pick.prepaidAvailable ? "Use " : "Use ") + Text(pick.id.displayName).bold()
                        + Text(pick.prepaidAvailable ? " (prepaid)" : " now")
                } else {
                    Text("No clear pick").bold()
                }
                Spacer()
                Button(explaining ? "Hide why" : "Why?") { explaining.toggle() }
                    .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
            }.font(.system(size: 17, design: .rounded))
            if let pick = ranked.first {
                Text(suggestion(pick, models) + " · " + pick.value)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(rows.contains(where: \.retrying) || store.isScanning ? "Checking provider stats automatically." : "No current, available provider is clear to use.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if explaining {
                ForEach(rows) { row in
                    HStack(alignment: .firstTextBaseline) {
                        Text(row.id.displayName).fontWeight(.semibold).frame(width: 66, alignment: .leading)
                        Text(reason(row)).foregroundStyle(.secondary)
                    }.font(.caption)
                }.padding(.top, 4)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 11))
        .padding(.horizontal, 10)
    }

    private func suggestion(_ row: Glance, _ totals: [ProviderTotals]) -> String {
        store.advisor.suggestion(row.id, models: totals.first { $0.kind == row.id }?.models.sorted { $0.tokens.total > $1.tokens.total }.map(\.model) ?? [])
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

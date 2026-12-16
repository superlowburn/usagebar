import SwiftUI
import UsageBarCore

struct PickView: View {
    @ObservedObject var store: UsageStore
    let rows: [Glance]
    let now: Date
    @Binding var explaining: Bool
    var openSettings: () -> Void = {}

    var body: some View {
        let ranked = store.advisor.ranked(rows, now: now)
        let models = store.totals(for: .month)
        let broken = ranked.isEmpty ? rows.first(where: \.needsReconnect) : nil
        let isActionBanner = broken != nil
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                if let pick = ranked.first {
                    Text("Use ") + Text(pick.id.displayName).bold()
                        + Text(pick.prepaidAvailable ? " (prepaid)" : " now")
                } else if let broken {
                    Text(reconnectTitle(for: broken.id)).bold()
                } else {
                    Text(fallbackTitle).bold()
                }
                Spacer()
                if rows.count >= 2 {
                    Button(explaining ? "Hide why" : "Why?") { explaining.toggle() }
                        .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                }
            }.font(.system(size: 17, design: .rounded))
            if let pick = ranked.first {
                Text(suggestion(pick, models) + " · " + pick.value)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if let broken {
                Text(reconnectMessage(for: broken.id))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                reconnectActions(for: broken.id)
                    .padding(.top, 3)
            } else if rows.contains(where: \.retrying) || store.isScanning {
                Text("Checking provider stats…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if rows.allSatisfy({ !$0.stale && $0.value != "—" }) {
                Text(unavailableReason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Readings are outdated. Click Retry to refresh.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !store.isScanning {
                    Button("Retry") {
                        store.refresh(reason: "manual")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .padding(.top, 3)
                }
            }
            if explaining && rows.count >= 2 {
                ForEach(rows) { row in
                    HStack(alignment: .firstTextBaseline) {
                        Text(row.id.displayName).fontWeight(.semibold).frame(width: 66, alignment: .leading)
                        Text(reason(row)).foregroundStyle(.secondary)
                    }.font(.caption)
                }.padding(.top, 4)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(
            isActionBanner ? Color.orange.opacity(0.09) : Color.primary.opacity(0.045),
            in: RoundedRectangle(cornerRadius: 11)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11)
                .strokeBorder(isActionBanner ? Color.orange.opacity(0.22) : Color.clear, lineWidth: 1)
        )
        .padding(.horizontal, 10)
    }

    private func reconnectTitle(for kind: ProviderKind) -> String {
        switch kind {
        case .gemini: return "\(kind.displayName) session expired"
        case .minimax, .deepseek: return "\(kind.displayName) key rejected"
        case .claude, .codex: return "\(kind.displayName) needs sign-in"
        }
    }

    private func reconnectMessage(for kind: ProviderKind) -> String {
        let rawError = kind == .deepseek
            ? store.balances[kind]?.error
            : (store.snapshot.quotas[kind]?.error ?? store.balances[kind]?.error)
        return Glance.displayError(rawError) ?? "Reconnect to resume live quota tracking."
    }

    @ViewBuilder
    private func reconnectActions(for kind: ProviderKind) -> some View {
        let settingsPrimary = kind == .gemini || kind == .minimax || kind == .deepseek
        HStack(spacing: 8) {
            if settingsPrimary {
                Button("Settings…", action: openSettings)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button("Retry") {
                    store.refresh(reason: "manual")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.isScanning)
            } else {
                Button("Retry") {
                    store.refresh(reason: "manual")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(store.isScanning)
                Button("Settings…", action: openSettings)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
    }

    private var fallbackTitle: String {
        if rows.allSatisfy({ !$0.stale && $0.value != "—" }) {
            if rows.allSatisfy({ store.advisor.onBreak($0.id, now: now) }) {
                return rows.count == 1 ? "\(rows[0].id.displayName) is paused" : "All providers paused"
            }
            if rows.allSatisfy({ ($0.left ?? 0) == 0 && !$0.prepaidAvailable }) {
                return rows.count == 1 ? "\(rows[0].id.displayName) limit reached" : "All limits reached"
            }
            if rows.allSatisfy(\.degraded) {
                return rows.count == 1 ? "\(rows[0].id.displayName) degraded" : "All providers degraded"
            }
        }
        return rows.count == 1 ? "\(rows[0].id.displayName) unavailable" : "No clear pick"
    }

    private var unavailableReason: String {
        if rows.allSatisfy({ store.advisor.onBreak($0.id, now: now) }) {
            return "Expand a row below to resume suggestions."
        }
        if rows.allSatisfy({ ($0.left ?? 0) == 0 && !$0.prepaidAvailable }) {
            if let nextReset = rows.compactMap(\.reset).min() {
                return "Next reset in " + Countdown.short(until: nextReset, now: now) + "."
            }
            return "Waiting for a quota window to reset."
        }
        if rows.contains(where: \.degraded) {
            return "Elevated issues reported on Is It Lobotomized?."
        }
        return "No current, available provider is clear to use."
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
            Label(paused ? "Resume \(kind.displayName)" : "Pause 1h", systemImage: paused ? "play.fill" : "pause.circle")
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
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

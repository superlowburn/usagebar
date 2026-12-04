import SwiftUI
import UsageBarCore

struct SettingsView: View {
    @ObservedObject var store: UsageStore
    @State private var launchAtLogin: Bool = LoginItem.isEnabled
    @State private var loginError: String?
    @State private var savedNote: String?

    var body: some View {
        Form {
            Section("Menu bar") {
                Picker("Show", selection: Binding(
                    get: { store.settings.labelMode },
                    set: { store.settings.labelMode = $0 }
                )) {
                    ForEach(AppSettings.LabelMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                Text("Icon only is the default: the menu bar shows just the UsageBar icon. Pick a text mode to put the tightest Claude and Codex window (labelled 5h or 7d), today\u{2019}s tokens or today\u{2019}s estimated cost next to it. Details are always in the popover.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Refresh") {
                Picker("Refresh quota and logs every", selection: Binding(
                    get: { store.settings.refreshMinutes },
                    set: {
                        store.settings.refreshMinutes = $0
                        store.scheduleTimer()
                    }
                )) {
                    Text("1 minute").tag(1)
                    Text("5 minutes").tag(5)
                    Text("15 minutes").tag(15)
                    Text("30 minutes").tag(30)
                    Text("60 minutes").tag(60)
                }
                Text("The popover also refreshes when you open it. Reset countdowns tick locally between refreshes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Launch UsageBar at login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { newValue in
                        launchAtLogin = newValue
                        loginError = LoginItem.setEnabled(newValue)
                    }
                ))
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
            }

            Section("API keys") {
                KeyField(kind: .minimax, store: store, savedNote: $savedNote)
                KeyField(kind: .deepseek, store: store, savedNote: $savedNote)
                if let savedNote {
                    Text(savedNote).font(.caption).foregroundStyle(.secondary)
                }
                Text("Keys are stored only in your login Keychain (services UsageBar-minimax and UsageBar-deepseek) and sent only to that provider's own API. UsageBar never writes a key to a file, a plist or a log.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Sources") {
                LabeledContent("Claude", value: claudeStatus)
                LabeledContent("Codex", value: codexStatus)
                LabeledContent("MiniMax", value: minimaxStatus)
                LabeledContent("DeepSeek", value: deepseekStatus)
                Text("Claude uses the OAuth token Claude Code keeps in Keychain; Codex uses ~/.codex/auth.json. Both calls are read-only.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Local usage") {
                LabeledContent("Claude logs", value: "~/.claude/projects/**/*.jsonl")
                LabeledContent("Codex logs", value: "~/.codex/sessions/**/rollout-*.jsonl")
                Text("Token and cost figures come from these logs only; UsageBar never writes to them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Pricing (estimates only)") {
                LabeledContent("Source", value: store.pricingSource.description)
                LabeledContent("Price list updated", value: store.pricing.updated.isEmpty ? "unknown" : store.pricing.updated)
                HStack {
                    Button("Open pricing.json") { store.openPricingFile() }
                    Button("Reveal in Finder") { store.revealPricingFile() }
                    Button("Reset to bundled") { store.resetPricingToBundled() }
                }
                Text("Costs are local token counts multiplied by this price list, not billed amounts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("About") {
                LabeledContent("Version", value: "1.0")
                LabeledContent("Last scan", value: Format.relative(store.snapshot.scannedAt))
                LabeledContent("Scan duration", value: String(format: "%.2fs", store.snapshot.duration))
                LabeledContent("Log files", value: "\(store.snapshot.fileCount)")
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 640)
        .onAppear { launchAtLogin = LoginItem.isEnabled }
    }

    private var claudeStatus: String {
        guard let quota = store.snapshot.quotas[.claude] else { return "checking…" }
        if quota.windows.isEmpty { return quota.error ?? "no windows" }
        return "\(quota.isLive ? "live" : quota.source.label)\(quota.planName.map { " (\($0))" } ?? "") · \(Format.relative(quota.fetchedAt))"
    }

    private var codexStatus: String {
        guard let quota = store.snapshot.quotas[.codex] else { return "checking…" }
        if quota.windows.isEmpty { return quota.error ?? "no windows" }
        return "\(quota.source.label)\(quota.planName.map { " (\($0))" } ?? "") · \(Format.relative(quota.fetchedAt))"
    }

    private var minimaxStatus: String {
        guard let quota = store.snapshot.quotas[.minimax] else { return "checking…" }
        if quota.windows.isEmpty { return quota.error ?? "no windows" }
        return "live · \(Format.relative(quota.fetchedAt))"
    }

    private var deepseekStatus: String {
        guard let balance = store.balances[.deepseek] else { return "Add key in Settings" }
        if let error = balance.error { return error }
        return "live · \(Format.relative(balance.fetchedAt))"
    }
}

struct KeyField: View {
    let kind: ProviderKeyKind
    @ObservedObject var store: UsageStore
    @Binding var savedNote: String?

    @State private var value: String = ""
    @State private var configured: Bool = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(kind.title).font(.callout)
                Text(configured ? "stored in Keychain" : "not set")
                    .font(.caption2)
                    .foregroundStyle(configured ? Color.green : Color.secondary)
                Spacer()
            }
            HStack(spacing: 6) {
                SecureField("Paste key", text: $value)
                    .textFieldStyle(.roundedBorder)
                Button("Save") {
                    let ok = store.saveKey(value, for: kind)
                    if ok {
                        value = ""
                        configured = store.hasKey(kind)
                        failure = nil
                        savedNote = "\(kind.title) stored in Keychain"
                    } else {
                        failure = "Could not save the key to Keychain"
                    }
                }
                .disabled(value.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Remove") {
                    store.removeKey(kind)
                    configured = store.hasKey(kind)
                    value = ""
                    savedNote = "\(kind.title) removed"
                }
                .disabled(!configured)
            }
            Text(kind.hint).font(.caption2).foregroundStyle(.secondary)
            if let failure {
                Text(failure).font(.caption2).foregroundStyle(.red)
            }
        }
        .padding(.vertical, 2)
        .onAppear { configured = store.hasKey(kind) }
    }
}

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
                Text("Choose a text mode to show quota left for Claude, Codex and Gemini, today’s tokens, or today’s estimated cost.")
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

            Section("Updates") {
                LabeledContent("Installed version", value: "v\(AppUpdater.currentVersion())")
                Toggle("Automatically check for updates", isOn: Binding(
                    get: { store.settings.autoCheckUpdates },
                    set: { store.settings.autoCheckUpdates = $0 }
                ))
                Toggle("Auto-install updates when available", isOn: Binding(
                    get: { store.settings.autoInstallUpdates },
                    set: { store.settings.autoInstallUpdates = $0 }
                ))
                .disabled(!store.settings.autoCheckUpdates)
                HStack(spacing: 8) {
                    Button("Check for Updates") {
                        store.checkForUpdates(manual: true)
                    }
                    .disabled(store.isCheckingUpdates || store.isInstallingUpdate)
                    if let release = store.availableUpdate {
                        Button(release.zipDownloadURL != nil ? "Install v\(release.version)" : "Open Release v\(release.version)") {
                            store.installAvailableUpdate()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.isInstallingUpdate)
                    }
                    if store.isCheckingUpdates || store.isInstallingUpdate {
                        ProgressView().controlSize(.small)
                    }
                }
                if let msg = store.updateStatusMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(store.availableUpdate != nil ? Color.green : Color.secondary)
                }
            }

            Section("Gemini") {
                LabeledContent("Gemini Code Assist CLI") {
                    Text(store.hasGeminiOAuth ? "~/.gemini/oauth_creds.json detected (enterprise only)" : "optional — enterprise Code Assist CLI (~/.gemini/oauth_creds.json)")
                        .font(.caption)
                        .foregroundStyle(store.hasGeminiOAuth ? Color.green : Color.secondary)
                }
                HStack(spacing: 8) {
                    if store.hasKey(.gemini) {
                        Button("Reconnect from Chrome") {
                            store.connectGeminiFromChrome()
                        }
                        .disabled(store.isConnectingGemini)
                    } else {
                        Button("Connect from Chrome") {
                            store.connectGeminiFromChrome()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.isConnectingGemini)
                    }
                    if store.isConnectingGemini {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Spacer()
                    Link("Open Gemini Usage Limits", destination: GeminiWebClient.usagePage)
                }
                if let status = store.geminiConnectStatus {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(store.isConnectingGemini ? Color.secondary : Color.green)
                }
                if let error = store.geminiConnectError {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(error).font(.caption).foregroundStyle(.red)
                        if store.geminiNeedsPrivacyAccess {
                            Button("Open Privacy & Security Settings") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                            .controlSize(.small)
                        }
                    }
                }
                KeyField(kind: .gemini, store: store, savedNote: $savedNote)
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
                LabeledContent("Gemini", value: geminiStatus)
                LabeledContent("MiniMax", value: minimaxStatus)
                LabeledContent("DeepSeek", value: deepseekStatus)
                Text("Claude uses the OAuth token Claude Code keeps in Keychain; Codex uses ~/.codex/auth.json; Gemini CLI uses ~/.gemini/oauth_creds.json. All quota checks are read-only.")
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
                LabeledContent("Version", value: "1.1")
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

    private var geminiStatus: String {
        guard let quota = store.snapshot.quotas[.gemini] else { return "not connected" }
        if quota.windows.isEmpty { return quota.error ?? "not connected" }
        return "live\(quota.planName.map { " (\($0))" } ?? "") · \(Format.relative(quota.fetchedAt))"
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
                SecureField(kind == .gemini ? "Paste Cookie header" : "Paste key", text: $value)
                    .textFieldStyle(.roundedBorder)
                if kind == .gemini {
                    Button("Use Copied Request") {
                        let copied = NSPasteboard.general.string(forType: .string) ?? ""
                        guard let cookies = GeminiWebClient.sessionCookies(from: copied) else {
                            failure = "Copy a Gemini batchexecute request as cURL first."
                            return
                        }
                        save(cookies)
                    }
                }
                Button("Save") {
                    save(value)
                }
                .disabled(value.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Remove") {
                    store.removeKey(kind)
                    configured = store.hasKey(kind)
                    value = ""
                    failure = configured ? "Could not remove from Keychain" : nil
                    if !configured { savedNote = "\(kind.title) removed" }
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
        .onChange(of: store.isConnectingGemini) { _, _ in
            if kind == .gemini { configured = store.hasKey(.gemini) }
        }
        .onChange(of: store.geminiConnectStatus) { _, _ in
            if kind == .gemini { configured = store.hasKey(.gemini) }
        }
    }

    private func save(_ credential: String) {
        guard store.saveKey(credential, for: kind) else {
            failure = kind == .gemini && GeminiWebClient.sessionCookies(from: credential) == nil
                ? "Paste a Gemini Cookie header containing __Secure-1PSID."
                : "Could not save to Keychain"
            return
        }
        value = ""
        configured = store.hasKey(kind)
        failure = nil
        savedNote = "\(kind.title) stored in Keychain"
    }
}

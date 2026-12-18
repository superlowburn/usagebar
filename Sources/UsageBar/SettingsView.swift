import SwiftUI
import UsageBarCore

struct SettingsView: View {
    @ObservedObject var store: UsageStore
    @State private var launchAtLogin: Bool = LoginItem.isEnabled
    @State private var loginError: String?
    @State private var savedNote: String?
    @State private var geminiManualInput: String = ""
    @State private var geminiManualError: String?
    @State private var companionSetup: String?

    var body: some View {
        VStack(spacing: 0) {
            headerStrip
            Divider()
            tabBody
        }
        .frame(minWidth: 460, idealWidth: 490, minHeight: 400, idealHeight: idealHeightForTab)
        .onAppear {
            launchAtLogin = LoginItem.isEnabled
            store.onCheckNotificationStatus?()
        }
    }

    private var headerStrip: some View {
        HStack {
            Spacer(minLength: 0)
            Picker("", selection: $store.selectedSettingsTab) {
                ForEach(SettingsTab.allCases) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 372)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private var tabBody: some View {
        switch store.selectedSettingsTab {
        case .general:
            generalTab
        case .picks:
            picksTab
        case .providers:
            providersTab
        case .advanced:
            advancedTab
        }
    }

    private var idealHeightForTab: CGFloat {
        switch store.selectedSettingsTab {
        case .general: return 575
        case .picks: return 590
        case .providers: return 495
        case .advanced: return 590
        }
    }

    // MARK: - General

    private var generalTab: some View {
        Form {
            Section {
                Picker("Display", selection: Binding(
                    get: { store.settings.labelMode },
                    set: { store.settings.labelMode = $0 }
                )) {
                    ForEach(AppSettings.LabelMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                if store.settings.labelMode == .pins {
                    pinEditor
                }
            } header: {
                Text("Menu Bar")
            } footer: {
                Text(store.settings.labelMode == .pins ? "Only visible providers use space. X = Codex, C = Claude. Status shows warnings without numbers." : "Choose Custom pins to set the order and detail for each provider.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Behavior") {
                Picker("Refresh interval", selection: Binding(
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
                .pickerStyle(.menu)

                Toggle("Notify when quota is almost out", isOn: Binding(
                    get: { store.settings.notifyRunway },
                    set: { newValue in
                        store.settings.notifyRunway = newValue
                        if newValue {
                            store.onRequestNotificationAccess?()
                        }
                    }
                ))

                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Notify when an active AI is degraded", isOn: Binding(
                        get: { store.settings.notifyDegraded },
                        set: { newValue in
                            store.settings.notifyDegraded = newValue
                            if newValue {
                                store.onRequestNotificationAccess?()
                            }
                        }
                    ))
                    if (store.settings.notifyRunway || store.settings.notifyDegraded) && store.notificationsDenied {
                        HStack(spacing: 8) {
                            Text("Notifications are turned off in System Settings.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("Open Settings") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                            .controlSize(.mini)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Launch UsageBar at login", isOn: Binding(
                        get: { launchAtLogin },
                        set: { newValue in
                            launchAtLogin = newValue
                            loginError = LoginItem.setEnabled(newValue)
                        }
                    ))
                    if let loginError {
                        Text(loginError)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Section("Updates") {
                LabeledContent("Current version", value: "v\(AppUpdater.currentVersion())")
                Toggle("Check automatically", isOn: Binding(
                    get: { store.settings.autoCheckUpdates },
                    set: { store.settings.autoCheckUpdates = $0 }
                ))
                Toggle("Install automatically", isOn: Binding(
                    get: { store.settings.autoInstallUpdates },
                    set: { store.settings.autoInstallUpdates = $0 }
                ))
                .disabled(!store.settings.autoCheckUpdates)

                VStack(alignment: .leading, spacing: 6) {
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
                            ProgressView()
                                .controlSize(.small)
                        }
                        Spacer(minLength: 0)
                    }

                    if let msg = store.updateStatusMessage {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(updateStatusColor)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var updateStatusColor: Color {
        if store.updateStatusIsError { return .red }
        if store.availableUpdate != nil { return .green }
        return .secondary
    }

    // MARK: - Providers

    private var pinEditor: some View {
        let pins = store.advisor.pins
        let order = pins + ProviderKind.allCases.filter { !pins.contains($0) }
        return ForEach(order) { kind in
            HStack {
                Toggle(kind.displayName, isOn: Binding(get: { store.advisor.pins.contains(kind) }, set: { enabled in
                    store.advisor.pins.removeAll { $0 == kind }
                    if enabled { store.advisor.pins.append(kind) }
                })).toggleStyle(.checkbox)
                Spacer()
                if let index = pins.firstIndex(of: kind) {
                    Picker("Detail for \(kind.displayName)", selection: Binding(get: { store.advisor.metrics[kind] ?? .left }, set: { store.advisor.metrics[kind] = $0 })) {
                        ForEach(Advisor.Metric.allCases.filter { kind.isSubscription || $0 == .left || $0 == .signal }, id: \.self) { metric in
                            Text(metric.rawValue).tag(metric)
                        }
                    }.labelsHidden().frame(width: 125)
                    Button { store.advisor.pins.swapAt(index, index - 1) } label: { Image(systemName: "chevron.up") }
                        .disabled(index == 0).help("Move up")
                    Button { store.advisor.pins.swapAt(index, index + 1) } label: { Image(systemName: "chevron.down") }
                        .disabled(index == pins.count - 1).help("Move down")
                }
            }
        }
    }

    private var picksTab: some View {
        Form {
            Section {
                Picker("Task", selection: $store.advisor.task) {
                    ForEach(Advisor.Work.allCases, id: \.self) { work in Text(work.rawValue).tag(work) }
                }.pickerStyle(.segmented).labelsHidden()
                Picker("First choice", selection: $store.advisor.favorite) {
                    Text("Most room").tag(ProviderKind?.none)
                    ForEach(ProviderKind.allCases.filter(\.isSubscription)) { kind in
                        Text(kind.displayName).tag(Optional(kind))
                    }
                }
            } footer: {
                Text("Low quota or poor reports can override your first choice. Prepaid credit comes last. UsageBar never changes your model.")
            }
            Section {
                ForEach(ProviderKind.allCases) { kind in
                    HStack {
                        Text(kind.displayName).frame(width: 72, alignment: .leading)
                        TextField("", text: Binding(get: { store.advisor.models[kind] ?? "" }, set: { store.advisor.models[kind] = $0 }), prompt: Text("Automatic"))
                            .textFieldStyle(.roundedBorder).accessibilityLabel("\(kind.displayName) model")
                        let models = store.totals(for: .month).first { $0.kind == kind }?.models ?? []
                        if !models.isEmpty {
                            Menu {
                                Button("Automatic") { store.advisor.models[kind] = nil }
                                ForEach(models) { model in
                                    Button(model.model) { store.advisor.models[kind] = model.model }
                                }
                            } label: { Image(systemName: "clock.arrow.circlepath") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 18).help("Recently used models")
                        }
                        Picker("Effort", selection: $store.advisor.efforts[kind]) {
                            Text("Auto").tag(Advisor.Effort?.none)
                            ForEach(Advisor.Effort.allCases, id: \.self) { effort in Text(effort.rawValue).tag(Optional(effort)) }
                        }.labelsHidden().frame(width: 96)
                    }
                }
            } header: { Text("Model and effort · \(store.advisor.task.rawValue)") } footer: {
                Text("Automatic uses model names from your last 30 days of local logs. Codex effort follows the task. Enter overrides for models your plan supports.")
            }
        }.formStyle(.grouped)
    }

    private var providersTab: some View {
        Form {
            Section {
                cliProviderRow(
                    kind: .claude,
                    description: "Automatically uses your active Claude Code sign-in.",
                    status: claudePill
                )
                cliProviderRow(
                    kind: .codex,
                    description: "Automatically uses your active Codex CLI sign-in.",
                    status: codexPill
                )
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    geminiRow(now: context.date)
                }
                KeyField(kind: .minimax, store: store, savedNote: $savedNote)
                KeyField(kind: .deepseek, store: store, savedNote: $savedNote)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let savedNote {
                        Text(savedNote)
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                    Text("Keys and session cookies stay locally in your Mac's Keychain.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func cliProviderRow(
        kind: ProviderKind,
        description: String,
        status: (text: String, tone: StatusPill.Tone)
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ProviderHeaderRow(kind: kind, statusText: status.text, statusTone: status.tone)
            Text(description)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }

    private func geminiRow(now: Date) -> some View {
        let quota = store.snapshot.quotas[.gemini]
        let connection = geminiConnection(now: now)
        let pill = geminiPill(connection)

        return VStack(alignment: .leading, spacing: 8) {
            ProviderHeaderRow(kind: .gemini, statusText: pill.text, statusTone: pill.tone)

            if store.companionQuota != nil {
                Toggle("Use Chrome companion", isOn: Binding(
                    get: { store.usingCompanion }, set: { store.useCompanion($0) }
                ))
            }
            if store.usingCompanion {
                Label("Chrome · Last synced " + Format.relative(quota?.fetchedAt, now: now), systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption).foregroundStyle(.secondary)
                if connection != .connected {
                    Text("Open the UsageBar extension in Chrome. Keep its tab pinned and sign in to Google if asked.")
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                HStack {
                    Button("Set up Chrome companion") {
                        do {
                            try GeminiCompanion.install()
                            NSWorkspace.shared.activateFileViewerSelecting([GeminiCompanion.folder])
                            companionSetup = "In chrome://extensions, enable Developer mode and click Load unpacked. Press ⇧⌘G and paste the folder path below. Select Gemini Companion, not UsageBar. Keep the sync tab pinned.\n\(GeminiCompanion.folder.path)"
                        } catch {
                            companionSetup = "Couldn’t set up the companion. " + error.localizedDescription
                        }
                    }.buttonStyle(.borderedProminent)
                    Text("No Full Disk Access").font(.caption).foregroundStyle(.secondary)
                }
                if let companionSetup {
                    Text(companionSetup).font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                geminiSessionControls(connection: connection, quota: quota, now: now)
            }
        }
        .padding(.vertical, 2)
    }

    private func geminiSessionControls(connection: GeminiConnection, quota: PlanQuota?, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                switch connection {
                case .connected:
                    Label("Last synced \(Format.relative(quota?.fetchedAt, now: now))", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                case .stale, .unverified:
                    if let status = store.retryStatus(.gemini, now: now) {
                        Label(status, systemImage: "clock").font(.caption)
                    } else {
                        Button("Retry") { store.refresh(reason: "manual") }
                            .disabled(store.isScanning || store.isConnectingGemini)
                    }
                    if let quota, quota.hasWindows {
                        Text("Last synced \(Format.relative(quota.fetchedAt, now: now))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                case .expired:
                    if let status = store.retryStatus(.gemini, now: now) {
                        Label(status, systemImage: "arrow.clockwise").font(.caption)
                    } else {
                        Button("Retry saved session") { store.refresh(reason: "manual") }
                            .disabled(store.isScanning)
                    }
                case .disconnected:
                    Text("Waiting for a Gemini reading").font(.caption).foregroundStyle(.secondary)
                }

                if store.isConnectingGemini {
                    ProgressView()
                        .controlSize(.small)
                }

                Spacer(minLength: 8)

                Link("Open Limits Page", destination: GeminiWebClient.usagePage)
                    .font(.callout)
            }

            if connection == .expired && store.retryStatus(.gemini, now: now) == nil {
                Text("If Google signed you out, use Manual setup to replace the session without Full Disk Access.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if store.isConnectingGemini, let status = store.geminiConnectStatus {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let error = store.geminiConnectError {
                VStack(alignment: .leading, spacing: 6) {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                    if store.geminiNeedsPrivacyAccess {
                        HStack(spacing: 8) {
                            Button("Open Full Disk Access") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                            if Bundle.main.bundleURL.pathExtension == "app" {
                                Button("Reveal UsageBar.app") {
                                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                                }
                            }
                        }
                        .controlSize(.small)
                    }
                }
            }

            DisclosureGroup(connection == .disconnected || connection == .expired ? "Manual setup" : "Manage") {
                VStack(alignment: .leading, spacing: 8) {
                    Button("One-time Chrome import (Full Disk Access)") { store.connectGeminiFromChrome() }
                        .disabled(store.isConnectingGemini)
                    Text("Copy any request from antigravity.google.com/remote as cURL in Chrome DevTools, then click Use Copied Request.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    SecureField("", text: $geminiManualInput, prompt: Text("Paste cURL or Cookie header"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            if !geminiManualInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                saveGeminiManual(geminiManualInput)
                            }
                        }

                    HStack(spacing: 8) {
                        Button("Use Copied Request") {
                            let copied = NSPasteboard.general.string(forType: .string) ?? ""
                            guard let cookies = GeminiWebClient.sessionCookies(from: copied) else {
                                geminiManualError = "Copy a GetUserQuotaSummary or ListAvailableModels request as cURL first."
                                return
                            }
                            saveGeminiManual(cookies)
                        }
                        Spacer(minLength: 8)
                        Button("Save") {
                            saveGeminiManual(geminiManualInput)
                        }
                        .disabled(geminiManualInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("Remove") {
                            store.removeKey(.gemini)
                            geminiManualInput = ""
                            geminiManualError = store.hasKey(.gemini) ? "Could not remove from Keychain" : nil
                            if geminiManualError == nil {
                                savedNote = "\(ProviderKeyKind.gemini.title) removed"
                            }
                        }
                        .disabled(!store.hasKey(.gemini))
                    }

                    if let geminiManualError {
                        Text(geminiManualError)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if store.hasGeminiOAuth {
                        LabeledContent("Enterprise CLI") {
                            Text("Credentials found")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.top, 4)
            }
            .font(.callout)
        }
        .padding(.vertical, 2)
    }

    private func saveGeminiManual(_ credential: String) {
        guard store.saveKey(credential, for: .gemini) else {
            geminiManualError = GeminiWebClient.sessionCookies(from: credential) == nil
                ? "Paste a Gemini Cookie header containing __Secure-1PSID."
                : "Could not save to Keychain"
            return
        }
        geminiManualInput = ""
        geminiManualError = nil
        savedNote = "\(ProviderKeyKind.gemini.title) stored in Keychain"
    }

    // MARK: - Advanced

    private var advancedTab: some View {
        Form {
            Section("Provider Diagnostics") {
                diagnosticRow("Claude", value: claudeDiagnostic)
                diagnosticRow("Codex", value: codexDiagnostic)
                diagnosticRow("Gemini", value: geminiDiagnostic)
                diagnosticRow("MiniMax", value: minimaxDiagnostic)
                diagnosticRow("DeepSeek", value: deepseekDiagnostic)
                LabeledContent("Last refresh", value: Format.relative(store.lastUpdatedAt ?? store.snapshot.scannedAt))
                LabeledContent("Log scan", value: String(format: "%.2fs · %d files", store.snapshot.duration, store.snapshot.fileCount))
            }

            Section("Cost Estimates") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Customize per-model token rates used for local cost estimates.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button("Open pricing.json") { store.openPricingFile() }
                        Button("Reveal in Finder") { store.revealPricingFile() }
                        Spacer(minLength: 8)
                        Button("Reset Defaults") { store.resetPricingToBundled() }
                    }
                }
                .padding(.vertical, 2)
            }

            Section("About") {
                HStack(spacing: 10) {
                    Text("UsageBar v\(AppUpdater.currentVersion())")
                        .font(.callout.weight(.medium))
                    Spacer(minLength: 0)
                    Link("GitHub Repository", destination: URL(string: "https://github.com/superlowburn/usagebar")!)
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Link("IsItLobotomized", destination: LoboPulseClient.siteURL)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func diagnosticRow(_ title: String, value: String) -> some View {
        LabeledContent(title) {
            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
    }

    // MARK: - Status Helpers

    private func cliPill(for kind: ProviderKind) -> (text: String, tone: StatusPill.Tone) {
        guard let quota = store.snapshot.quotas[kind] else {
            return ("Not detected", .neutral)
        }
        if Glance.isAuthFailure(quota.error) {
            let label = quota.error?.localizedCaseInsensitiveContains("expired") == true ? "Expired" : "Needs sign-in"
            return (label, .warning)
        }
        if quota.hasWindows {
            if quota.isCurrent(now: Date(), maxAge: store.quotaMaxAge) {
                let badge = PlanQuota.sanitizedBadgeName(quota.planName).map { " (\($0.uppercased()))" } ?? ""
                return ("Connected\(badge)", .connected)
            }
            return ("Outdated", .warning)
        }
        return ("Not detected", .neutral)
    }

    private var claudePill: (text: String, tone: StatusPill.Tone) { cliPill(for: .claude) }

    private var codexPill: (text: String, tone: StatusPill.Tone) { cliPill(for: .codex) }

    private func geminiConnection(now: Date) -> GeminiConnection {
        GeminiConnection(quota: store.snapshot.quotas[.gemini], saved: store.hasKey(.gemini) || store.hasGeminiOAuth,
                         now: now, maxAge: store.quotaMaxAge)
    }

    private func geminiPill(_ connection: GeminiConnection) -> (text: String, tone: StatusPill.Tone) {
        switch connection {
        case .connected: return ("Connected", .connected)
        case .expired: return store.retryStatus(.gemini, now: Date()) != nil ? ("Reconnecting…", .neutral) : ("Expired", .warning)
        case .disconnected: return ("Not connected", .neutral)
        case .stale: return ("Outdated", .warning)
        case .unverified: return store.isScanning ? ("Checking…", .neutral) : ("Not verified", .warning)
        }
    }

    private var claudeDiagnostic: String {
        guard let quota = store.snapshot.quotas[.claude] else {
            return store.isScanning ? "Checking…" : "Not detected"
        }
        if quota.windows.isEmpty { return quota.error ?? "No windows" }
        return "\(quota.isLive ? "Live" : quota.source.label.capitalized)\(quota.planName.map { " (\($0))" } ?? "") · \(Format.relative(quota.fetchedAt))"
    }

    private var codexDiagnostic: String {
        guard let quota = store.snapshot.quotas[.codex] else {
            return store.isScanning ? "Checking…" : "Not detected"
        }
        if quota.windows.isEmpty { return quota.error ?? "No windows" }
        return "\(quota.isLive ? "Live" : quota.source.label.capitalized)\(quota.planName.map { " (\($0))" } ?? "") · \(Format.relative(quota.fetchedAt))"
    }

    private var geminiDiagnostic: String {
        let connection = geminiConnection(now: Date())
        guard connection == .connected, let quota = store.snapshot.quotas[.gemini] else {
            return store.snapshot.quotas[.gemini]?.error ?? geminiPill(connection).text
        }
        return "Live\(quota.planName.map { " (\($0))" } ?? "") · \(Format.relative(quota.fetchedAt))"
    }

    private var minimaxDiagnostic: String {
        guard let quota = store.snapshot.quotas[.minimax] else {
            return store.hasKey(.minimax)
                ? (store.isScanning ? "Checking…" : "No reading")
                : "Not connected"
        }
        if quota.windows.isEmpty { return quota.error ?? "No windows" }
        return "\(quota.isLive ? "Live" : quota.source.label.capitalized) · \(Format.relative(quota.fetchedAt))"
    }

    private var deepseekDiagnostic: String {
        guard let balance = store.balances[.deepseek] else {
            return store.hasKey(.deepseek)
                ? (store.isScanning ? "Checking…" : "No reading")
                : "Not connected"
        }
        if let error = balance.error { return error }
        return "Live · \(Format.relative(balance.fetchedAt))"
    }
}

private struct ProviderBadge: View {
    let kind: ProviderKind

    private var color: Color {
        switch kind {
        case .claude: return Color(red: 0.85, green: 0.45, blue: 0.25)
        case .codex: return Color(red: 0.10, green: 0.65, blue: 0.50)
        case .gemini: return Color(red: 0.26, green: 0.57, blue: 0.95)
        case .minimax: return Color(red: 0.60, green: 0.35, blue: 0.90)
        case .deepseek: return Color(red: 0.25, green: 0.45, blue: 0.95)
        }
    }

    private var initial: String {
        switch kind {
        case .claude: return "C"
        case .codex: return "X"
        case .gemini: return "G"
        case .minimax: return "M"
        case .deepseek: return "D"
        }
    }

    var body: some View {
        ZStack {
            Circle().fill(color.opacity(0.18))
            Text(initial)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(color)
        }
        .frame(width: 18, height: 18)
    }
}

private struct StatusPill: View {
    enum Tone {
        case connected
        case warning
        case neutral
    }

    let text: String
    let tone: Tone

    private var foreground: Color {
        switch tone {
        case .connected: return .green
        case .warning: return .orange
        case .neutral: return .secondary
        }
    }

    private var background: Color {
        switch tone {
        case .connected: return Color.green.opacity(0.14)
        case .warning: return Color.orange.opacity(0.14)
        case .neutral: return Color.primary.opacity(0.07)
        }
    }

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(foreground)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Capsule().fill(background))
    }
}

private struct ProviderHeaderRow: View {
    let kind: ProviderKind
    let subtitle: String?
    let statusText: String
    let statusTone: StatusPill.Tone

    init(kind: ProviderKind, subtitle: String? = nil, statusText: String, statusTone: StatusPill.Tone) {
        self.kind = kind
        self.subtitle = subtitle
        self.statusText = statusText
        self.statusTone = statusTone
    }

    var body: some View {
        HStack(spacing: 8) {
            ProviderBadge(kind: kind)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(kind.displayName)
                    .font(.body.weight(.medium))
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            StatusPill(text: statusText, tone: statusTone)
        }
    }
}

struct KeyField: View {
    let kind: ProviderKeyKind
    @ObservedObject var store: UsageStore
    @Binding var savedNote: String?

    @State private var value: String = ""
    @State private var failure: String?

    private var providerKind: ProviderKind {
        switch kind {
        case .gemini: return .gemini
        case .minimax: return .minimax
        case .deepseek: return .deepseek
        }
    }

    private var subtitle: String {
        switch kind {
        case .gemini: return "Browser session"
        case .minimax: return "M Plan API key"
        case .deepseek: return "API key"
        }
    }

    private var promptText: String {
        switch kind {
        case .gemini: return "Paste cURL or Cookie header"
        case .minimax: return "Paste MiniMax M Plan key"
        case .deepseek: return "Paste DeepSeek API key"
        }
    }

    private var isConnected: Bool {
        if store.hasKey(kind) { return true }
        switch kind {
        case .gemini:
            return store.snapshot.quotas[.gemini]?.hasWindows == true
        case .minimax:
            return store.snapshot.quotas[.minimax]?.hasWindows == true
        case .deepseek:
            return store.balances[.deepseek] != nil && store.balances[.deepseek]?.error == nil
        }
    }

    private var trimmedValue: String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ProviderHeaderRow(
                kind: providerKind,
                subtitle: subtitle,
                statusText: isConnected ? "Connected" : "Not set",
                statusTone: isConnected ? .connected : .neutral
            )
            HStack(spacing: 6) {
                SecureField("", text: $value, prompt: Text(promptText))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        if !trimmedValue.isEmpty { save(value) }
                    }
                Button("Save") {
                    save(value)
                }
                .disabled(trimmedValue.isEmpty)
                Button("Remove") {
                    store.removeKey(kind)
                    value = ""
                    failure = store.hasKey(kind) ? "Could not remove from Keychain" : nil
                    if failure == nil {
                        savedNote = "\(kind.title) removed"
                    }
                }
                .disabled(!store.hasKey(kind))
            }
            if let failure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }

    private func save(_ credential: String) {
        guard store.saveKey(credential, for: kind) else {
            failure = kind == .gemini && GeminiWebClient.sessionCookies(from: credential) == nil
                ? "Paste a Gemini Cookie header containing __Secure-1PSID."
                : "Could not save to Keychain"
            return
        }
        value = ""
        failure = nil
        savedNote = "\(kind.title) stored in Keychain"
    }
}

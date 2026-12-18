import AppKit
import Combine
import SwiftUI
import UsageBarCore

@MainActor
final class SettingsWindow {
    static let shared = SettingsWindow()
    private var window: NSWindow?

    var isVisible: Bool { window?.isVisible == true }

    func close() {
        window?.orderOut(nil)
    }

    func show(store: UsageStore, tab: SettingsTab? = nil) {
        if let tab {
            store.selectedSettingsTab = tab
        }
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView(store: store))
            let created = NSWindow(contentViewController: hosting)
            created.title = "UsageBar Settings"
            created.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            created.minSize = NSSize(width: 460, height: 420)
            created.setContentSize(NSSize(width: 500, height: 590))
            created.isReleasedWhenClosed = false
            created.center()
            window = created
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

private final class EdgePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var lastIconAttention: Bool?
    private let panel = EdgePanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
    private var panelScreen: NSScreen?
    private var contentHeight: CGFloat = 490
    private let store = UsageStore.shared
    private var notifier: RunwayNotifier?
    private var cancellables = Set<AnyCancellable>()
    private var dismissMonitors: [Any] = []

    static let toggleNotification = Notification.Name("dev.usagebar.toggle")
    static let openSettingsNotification = Notification.Name("dev.usagebar.openSettings")

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMainMenu()
        setupStatusItem()
        setupPanel()
        setupNotifications()

        Timer.publish(every: 30, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.updateStatusItem() }
            .store(in: &cancellables)
        store.$snapshot.combineLatest(store.$modelPulses, store.$advisor, store.$balances)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateStatusItem() }
            .store(in: &cancellables)
        store.settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateStatusItem() }
            .store(in: &cancellables)

        DistributedNotificationCenter.default().addObserver(
            forName: Self.toggleNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.togglePopover()
            }
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Self.openSettingsNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.menuOpenSettings()
            }
        }

        store.start()
        if store.settings.notifyRunway || store.settings.notifyDegraded {
            store.onRequestNotificationAccess?()
        }
        updateStatusItem()

        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, let button = self.statusItem?.button else {
                NSLog("UsageBar: no status item button")
                return
            }
            UsageStore.appendDiagnostic("status item visible=\(button.isHidden == false) frame=\(button.window?.frame.debugDescription ?? "nil")")
        }

        let args = ProcessInfo.processInfo.arguments
        if args.contains("--settings") {
            let connectGeminiChrome = args.contains("--connect-gemini-chrome")
            var requestedTab: SettingsTab?
            if let tabIndex = args.firstIndex(of: "--tab"), args.count > tabIndex + 1 {
                requestedTab = SettingsTab(rawValue: args[tabIndex + 1].lowercased())
            } else if let eqArg = args.first(where: { $0.hasPrefix("--tab=") }) {
                let value = String(eqArg.dropFirst("--tab=".count)).lowercased()
                requestedTab = SettingsTab(rawValue: value)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self else { return }
                self.closePanel()
                SettingsWindow.shared.show(store: self.store, tab: requestedTab)
                if connectGeminiChrome {
                    self.store.connectGeminiFromChrome()
                }
            }
        }

        if args.contains("--show") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                self?.showPopover()
            }
        }
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "UsageBar")
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit UsageBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
            button.image = MenuBarIcon.image()
        }
        statusItem = item
    }

    private func buttonScreenFrame() -> NSRect? {
        guard let window = statusItem?.button?.window else { return nil }
        let frameInWindow = statusItem!.button!.convert(statusItem!.button!.bounds, to: nil)
        return window.convertToScreen(frameInWindow)
    }

    private func setupPanel() {
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.transient, .fullScreenAuxiliary, .moveToActiveSpace]
        panel.backgroundColor = .windowBackgroundColor
        panel.hasShadow = true
        NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.panel.isVisible else { return }
                UsageStore.appendDiagnostic("didResignActive — closing")
                self.closePanel()
            }
        }

    }

    private func layoutPanel() {
        guard let screen = panelScreen else { return }
        let bounds = screen.visibleFrame
        let height = min(bounds.height, ceil(contentHeight))
        let frame = NSRect(x: bounds.maxX - 390, y: bounds.maxY - height, width: 390, height: height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        if panel.isVisible { closePanel() }
    }

    private func setupNotifications() {
        let notifier = RunwayNotifier { [weak self] provider in
            self?.showPopover(expanding: provider)
        }
        self.notifier = notifier
        store.onAlertsCheck = { [weak self] rows, pulses, active, checkRunway, checkDegraded, now in
            guard let self else { return }
            self.notifier?.evaluate(
                rows: rows,
                pulses: pulses,
                active: active,
                advisor: self.store.advisor,
                checkRunway: checkRunway,
                checkDegraded: checkDegraded,
                now: now
            )
        }
        store.onRequestNotificationAccess = { [weak self] in
            self?.notifier?.requestAuthorizationIfNeeded { [weak self] denied in
                self?.store.notificationsDenied = denied
            }
        }
        store.onCheckNotificationStatus = { [weak self] in
            self?.notifier?.refreshAuthorizationStatus { [weak self] denied in
                self?.store.notificationsDenied = denied
            }
        }
    }

    private func loadPanel(on screen: NSScreen, expanded: ProviderKind? = nil) {
        panelScreen = screen
        let hosting = NSHostingController(
            rootView: PopoverView(
                store: store,
                openSettings: { [weak self] in
                    guard let self else { return }
                    self.closePanel()
                    SettingsWindow.shared.show(store: self.store)
                },
                openProvidersSettings: { [weak self] in
                    guard let self else { return }
                    self.closePanel()
                    SettingsWindow.shared.show(store: self.store, tab: .providers)
                },
                closePopover: { [weak self] in
                    self?.closePanel()
                },
                heightLimit: screen.visibleFrame.height,
                onPreferredHeight: { [weak self] height in
                    guard let self else { return }
                    self.contentHeight = height
                    self.layoutPanel()
                },
                expanded: expanded
            )
        )
        hosting.sizingOptions = []
        panel.contentViewController = hosting
        layoutPanel()
    }

    private func closePanel() {
        panel.orderOut(nil)
        removeDismissMonitors()
        panelScreen = nil
    }

    private func statusText(_ rows: [Glance]) -> (String, NSColor) {
        switch store.settings.labelMode {
        case .icon:
            return ("", .labelColor)
        case .alerts:
            if let row = rows.filter({ !$0.retrying }).priority {
                return (row.id.displayName + (row.stale ? " ?" : " " + row.value.replacingOccurrences(of: " left", with: "")), .labelColor)
            }
            return ("", .labelColor)
        case .pins:
            return (store.advisor.pinText(rows, now: Date()), .labelColor)
        case .quota:
            let text = rows.filter { $0.id.isSubscription }.map { row in
                let tag = row.id == .codex ? "X" : String(row.id.displayName.prefix(1))
                return tag + " " + (row.stale ? "?" : row.value.replacingOccurrences(of: " left", with: ""))
            }.joined(separator: " · ")
            let color = rows.compactMap(\.left).min().map(Self.color(for:)) ?? .labelColor
            return (text.isEmpty ? "—" : text, color)
        case .tokens:
            return ("\(Format.tokens(store.todayTokens)) tok", .labelColor)
        case .cost:
            return ("\(Format.money(store.todayCost, symbol: store.currencySymbol)) est.", .labelColor)
        }
    }

    static func color(for left: Double) -> NSColor {
        if left <= 5 { return .systemRed }
        if left <= 20 { return .systemOrange }
        return .systemGreen
    }

    func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let rows = store.glances(now: Date())
        let needsAttention = rows.contains(where: \.needsReconnect)
        if lastIconAttention != needsAttention {
            button.image = MenuBarIcon.image(attention: needsAttention)
            lastIconAttention = needsAttention
        }
        let (text, color) = statusText(rows)
        if text.isEmpty {
            button.attributedTitle = NSAttributedString(string: "")
            button.title = ""
            button.imagePosition = .imageOnly
        } else {
            button.imagePosition = .imageLeading
            button.attributedTitle = NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                .foregroundColor: color
            ])
        }
        button.toolTip = rows.isEmpty ? "UsageBar" : rows.map {
            "\($0.id.displayName): \($0.value) · \($0.subtitle)"
        }.joined(separator: "\n")
    }

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showStatusContextMenu()
            return
        }
        if panel.isVisible {
            UsageStore.appendDiagnostic("click: close (was shown)")
            closePanel()
        } else {
            UsageStore.appendDiagnostic("click: open (was closed)")
            showPopover()
        }
    }

    private func showStatusContextMenu() {
        if panel.isVisible {
            closePanel()
        }
        guard let button = statusItem?.button else { return }
        let menu = NSMenu()
        let refreshItem = NSMenuItem(title: "Refresh Now", action: #selector(menuRefreshNow), keyEquivalent: "")
        refreshItem.target = self
        menu.addItem(refreshItem)
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(menuOpenSettings), keyEquivalent: "")
        settingsItem.target = self
        menu.addItem(settingsItem)
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit UsageBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        quitItem.target = NSApp
        menu.addItem(quitItem)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    @objc private func menuRefreshNow() {
        store.reloadPricing()
        store.refresh(reason: "manual")
    }

    @objc private func menuOpenSettings() {
        closePanel()
        SettingsWindow.shared.show(store: store)
    }

    private func showPopover(expanding provider: ProviderKind? = nil) {
        if panel.isVisible {
            guard let provider else { return }
            let screen = panelScreen
                ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? NSScreen.main
            guard let screen else { return }
            SettingsWindow.shared.close()
            loadPanel(on: screen, expanded: provider)
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            return
        }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        SettingsWindow.shared.close()
        store.refresh(reason: "popover-open")
        loadPanel(on: screen, expanded: provider)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        installDismissMonitors()
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.panel.isVisible else { return }
            let point = NSEvent.mouseLocation
            if self.panel.frame.contains(point) { return }
            // A click on the status item belongs to the button's own toggle action;
            // closing here would race it and reopen on mouse-up.
            if self.buttonScreenFrame()?.contains(point) == true { return }
            UsageStore.appendDiagnostic("outside click (global) — closing")
            self.closePanel()
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 {
                    UsageStore.appendDiagnostic("escape — closing")
                    self.closePanel()
                    return nil
                }
                return event
            }
            if let win = event.window, win !== self.panel,
               win.level.rawValue >= NSWindow.Level.popUpMenu.rawValue ||
               win.className.contains("Menu") ||
               win.className.contains("Popup") {
                return event
            }
            let point = NSEvent.mouseLocation
            if self.panel.frame.contains(point) { return event }
            if self.buttonScreenFrame()?.contains(point) == true {
                // The status button's own action toggles this one.
                return event
            }
            UsageStore.appendDiagnostic("outside click (local) — closing")
            self.closePanel()
            return event
        }
        dismissMonitors = [global, local].compactMap { $0 }
    }

    private func removeDismissMonitors() {
        for monitor in dismissMonitors {
            NSEvent.removeMonitor(monitor)
        }
        dismissMonitors = []
    }

    /// Used by the distributed-notification hook and `--show`; it is not a mouse
    /// click, so it never needs the reopen guard.
    func togglePopover() {
        if panel.isVisible {
            closePanel()
        } else {
            showPopover()
        }
    }
}

if CommandLine.arguments.dropFirst().first == GeminiCompanion.origin {
    do {
        try GeminiCompanion.receive(input: .standardInput, output: .standardOutput)
        exit(0)
    } catch {
        exit(1)
    }
}

if CommandLine.arguments.dropFirst().first == "--setup-gemini-companion" {
    do {
        try GeminiCompanion.install()
        print(GeminiCompanion.folder.path)
        exit(0)
    } catch {
        print(error.localizedDescription)
        exit(1)
    }
}

MainActor.assumeIsolated {
    if let index = ProcessInfo.processInfo.arguments.firstIndex(of: "--render-screenshot"),
       ProcessInfo.processInfo.arguments.count > index + 1 {
        let path = ProcessInfo.processInfo.arguments[index + 1]
        let ok = ScreenshotRenderer.render(to: path)
        exit(ok ? 0 : 1)
    }

    if let index = ProcessInfo.processInfo.arguments.firstIndex(of: "--render-qa"),
       ProcessInfo.processInfo.arguments.count > index + 1 {
        let path = ProcessInfo.processInfo.arguments[index + 1]
        let ok = ScreenshotRenderer.renderQASuite(to: path)
        exit(ok ? 0 : 1)
    }

    if let index = ProcessInfo.processInfo.arguments.firstIndex(of: "--dump-icon"),
       ProcessInfo.processInfo.arguments.count > index + 1 {
        let path = ProcessInfo.processInfo.arguments[index + 1]
        let icon = MenuBarIcon.image(size: 36)
        if let tiff = icon.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
            print("wrote \(path) \(rep.pixelsWide)x\(rep.pixelsHigh) template=\(icon.isTemplate)")
        }
        exit(0)
    }

    let application = NSApplication.shared
    let delegate = AppDelegate()
    application.delegate = delegate
    application.run()
}

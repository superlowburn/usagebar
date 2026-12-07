import AppKit
import Combine
import SwiftUI
import UsageBarCore

@MainActor
final class SettingsWindow {
    static let shared = SettingsWindow()
    private var window: NSWindow?

    func show(store: UsageStore) {
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView(store: store))
            let created = NSWindow(contentViewController: hosting)
            created.title = "UsageBar Settings"
            created.styleMask = [.titled, .closable, .miniaturizable]
            created.isReleasedWhenClosed = false
            created.center()
            window = created
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private let store = UsageStore.shared
    private var cancellables = Set<AnyCancellable>()
    private var dismissMonitors: [Any] = []

    static let toggleNotification = Notification.Name("dev.usagebar.toggle")

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupStatusItem()
        setupPopover()

        store.$snapshot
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
            self?.togglePopover()
        }

        store.start()
        updateStatusItem()

        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, let button = self.statusItem?.button else {
                NSLog("UsageBar: no status item button")
                return
            }
            let line = "UsageBar: status item visible=\(button.isHidden == false) frame=\(button.window?.frame.debugDescription ?? "nil")\n"
            if let data = line.data(using: .utf8) {
                let url = Paths.supportDirectory.appendingPathComponent("diagnostics.log")
                if let handle = try? FileHandle(forWritingTo: url) {
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                    try? handle.close()
                } else {
                    try? data.write(to: url)
                }
            }
        }

        if ProcessInfo.processInfo.arguments.contains("--settings") {
            let connectGeminiChrome = ProcessInfo.processInfo.arguments.contains("--connect-gemini-chrome")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self else { return }
                SettingsWindow.shared.show(store: self.store)
                if connectGeminiChrome {
                    self.store.connectGeminiFromChrome()
                }
            }
        }

        if ProcessInfo.processInfo.arguments.contains("--show") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                self?.showPopover()
            }
        }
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

    private func diag(_ message: String) {
        let line = String(format: "%.3f ", Date().timeIntervalSince1970) + message + "\n"
        guard let data = line.data(using: .utf8) else { return }
        let url = Paths.supportDirectory.appendingPathComponent("diagnostics.log")
        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    private func buttonScreenFrame() -> NSRect? {
        guard let window = statusItem?.button?.window else { return nil }
        let frameInWindow = statusItem!.button!.convert(statusItem!.button!.bounds, to: nil)
        return window.convertToScreen(frameInWindow)
    }

    private func setupPopover() {
        popover.behavior = .applicationDefined
        popover.animates = false
        NotificationCenter.default.addObserver(
            forName: NSPopover.didCloseNotification,
            object: popover,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let inside = self.buttonScreenFrame()?.contains(NSEvent.mouseLocation) ?? false
            self.removeDismissMonitors()
            self.diag("didClose insideButton=\(inside) STATE shown=0")
        }

        NotificationCenter.default.addObserver(
            forName: NSPopover.didShowNotification,
            object: popover,
            queue: .main
        ) { [weak self] _ in
            self?.diag("didShow STATE shown=1")
        }

        let maxHeight = max(480, ((statusItem?.button?.window?.screen ?? NSScreen.main)?.visibleFrame.height ?? 800) - 48)
        let hosting = NSHostingController(
            rootView: PopoverView(
                store: store,
                openSettings: { [weak self] in
                    guard let self else { return }
                    self.popover.performClose(nil)
                    SettingsWindow.shared.show(store: self.store)
                },
                heightLimit: maxHeight,
                onPreferredHeight: { [weak self] h in
                    guard let self else { return }
                    let target = NSSize(width: 384, height: min(max(220, ceil(h)), maxHeight))
                    if abs(self.popover.contentSize.height - target.height) > 1 {
                        self.popover.contentSize = target
                    }
                }
            )
        )
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
    }

    private func statusText() -> (String, NSColor) {
        switch store.settings.labelMode {
        case .icon:
            return ("", .labelColor)
        case .quota:
            let text = store.menuBarText
            guard let left = store.tightestLeft else { return (text, .labelColor) }
            return (text, Self.color(for: left))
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
        let (text, color) = statusText()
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
        button.toolTip = store.tooltip
        if let left = store.tightestLeft {
            button.appearsDisabled = false
            statusItem?.button?.alphaValue = left <= 5 ? 0.95 : 1
        }
    }

    @objc private func statusItemClicked() {
        if popover.isShown {
            diag("click: close (was shown)")
            popover.performClose(nil)
        } else {
            diag("click: open (was closed)")
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusItem?.button, !popover.isShown else { return }
        store.refresh(reason: "popover-open")
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
        // An accessory app's popover is not key by default, so make it key and add
        // explicit dismissal. Both are deferred to the next runloop turn: doing this
        // inside the status button's mouse-up makes AppKit redeliver that event to the
        // button, which would immediately toggle the popover shut again.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.popover.contentViewController?.view.window?.makeKeyAndOrderFront(nil)
            self.installDismissMonitors()
        }
    }

    private func popoverFrameContains(_ point: NSPoint) -> Bool {
        popover.contentViewController?.view.window?.frame.contains(point) ?? false
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.popover.isShown else { return }
            let point = NSEvent.mouseLocation
            if self.popoverFrameContains(point) { return }
            // A click on the status item belongs to the button's own toggle action;
            // closing here would race it and reopen on mouse-up.
            if self.buttonScreenFrame()?.contains(point) == true { return }
            self.diag("outside click (global) — closing")
            self.popover.performClose(nil)
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, self.popover.isShown else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 {
                    self.diag("escape — closing")
                    self.popover.performClose(nil)
                    return nil
                }
                return event
            }
            let point = NSEvent.mouseLocation
            if self.popoverFrameContains(point) { return event }
            if self.buttonScreenFrame()?.contains(point) == true {
                // The status button's own action toggles this one.
                return event
            }
            self.diag("outside click (local) — closing")
            self.popover.performClose(nil)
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
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }
}

MainActor.assumeIsolated {
    if let index = ProcessInfo.processInfo.arguments.firstIndex(of: "--render-screenshot"),
       ProcessInfo.processInfo.arguments.count > index + 1 {
        let path = ProcessInfo.processInfo.arguments[index + 1]
        let ok = ScreenshotRenderer.render(to: path)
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

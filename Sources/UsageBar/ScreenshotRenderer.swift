import AppKit
import SwiftUI
import UsageBarCore

/// Renders the popover and settings UIs with sample data onto neutral
/// backdrops for README screenshots and visual QA.
@MainActor
enum ScreenshotRenderer {
    private static let popoverWidth: CGFloat = 390
    private static let settingsWidth: CGFloat = 490
    private static let scale: CGFloat = 2

    static func render(to path: String) -> Bool {
        let store = UsageStore.sample()
        guard let aqua = NSAppearance(named: .aqua),
              let image = composePopoverScene(store: store, appearance: aqua) else {
            return false
        }
        return writePNG(image, to: path)
    }

    static func renderQASuite(to directory: String) -> Bool {
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        } catch {
            return false
        }

        guard let aqua = NSAppearance(named: .aqua),
              let darkAqua = NSAppearance(named: .darkAqua) else {
            return false
        }

        let dirURL = URL(fileURLWithPath: directory, isDirectory: true)
        var allOK = true

        let popoverCases: [(String, NSAppearance, () -> UsageStore)] = [
            ("popover-light.png", aqua, { UsageStore.sample() }),
            ("popover-dark.png", darkAqua, { UsageStore.sample() }),
            ("popover-low.png", aqua, { UsageStore.sample(low: true) }),
            ("popover-stale.png", darkAqua, { UsageStore.sample(stale: true) }),
            ("popover-empty-dark.png", darkAqua, { UsageStore.sampleEmpty() }),
        ]

        for (filename, appearance, makeStore) in popoverCases {
            let store = makeStore()
            let path = dirURL.appendingPathComponent(filename).path
            guard let image = composePopoverScene(store: store, appearance: appearance),
                  writePNG(image, to: path) else {
                allOK = false
                continue
            }
        }

        guard let expanded = composePopoverScene(store: .sample(low: true), appearance: aqua, expanded: .claude),
              writePNG(expanded, to: dirURL.appendingPathComponent("popover-expanded.png").path) else { return false }
        guard let authError = composePopoverScene(store: .sampleAuthError(), appearance: darkAqua, expanded: .claude),
              writePNG(authError, to: dirURL.appendingPathComponent("popover-auth-error-dark.png").path) else { return false }
        guard let insights = composePopoverScene(store: .sample(), appearance: darkAqua, expanded: .codex, insights: true),
              writePNG(insights, to: dirURL.appendingPathComponent("insights.png").path) else { return false }
        let paused = UsageStore.sample()
        paused.advisor.paused[.codex] = Date().addingTimeInterval(3600)
        paused.advisor.favorite = .claude
        guard let next = composePopoverScene(store: paused, appearance: aqua),
              writePNG(next, to: dirURL.appendingPathComponent("on-break.png").path) else { return false }

        let settingsCases: [(String, NSAppearance, SettingsTab)] = [
            ("settings-general-dark.png", darkAqua, .general),
            ("settings-picks-dark.png", darkAqua, .picks),
            ("settings-providers-dark.png", darkAqua, .providers),
            ("settings-advanced-dark.png", darkAqua, .advanced),
            ("settings-providers-light.png", aqua, .providers),
        ]

        for (filename, appearance, tab) in settingsCases {
            let store = UsageStore.sample()
            store.selectedSettingsTab = tab
            let path = dirURL.appendingPathComponent(filename).path
            guard let image = composeSettingsScene(store: store, appearance: appearance),
                  writePNG(image, to: path) else {
                allOK = false
                continue
            }
        }

        return allOK
    }

    private static func composePopoverScene(store: UsageStore, appearance: NSAppearance, expanded: ProviderKind? = nil, insights: Bool = false) -> CGImage? {
        guard let popover = renderHost(
            PopoverView(store: store, openSettings: {}, expanded: expanded, insights: insights),
            width: popoverWidth,
            initialHeight: 200,
            minHeight: 1,
            appearance: appearance
        ) else { return nil }

        let popoverSize = NSSize(
            width: CGFloat(popover.width) / scale,
            height: CGFloat(popover.height) / scale
        )
        let menuBarHeight: CGFloat = 30
        let margin: CGFloat = 18
        let canvasWidth = popoverSize.width + margin
        let canvasHeight = popoverSize.height + menuBarHeight + margin

        guard let ctx = makeContext(width: canvasWidth, height: canvasHeight) else { return nil }
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        // Backdrop
        ctx.setFillColor(isDark
            ? CGColor(srgbRed: 0.105, green: 0.108, blue: 0.120, alpha: 1)
            : CGColor(srgbRed: 0.949, green: 0.949, blue: 0.961, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight))

        // Menu bar strip along the top
        ctx.setFillColor(isDark
            ? CGColor(srgbRed: 0.150, green: 0.155, blue: 0.170, alpha: 1)
            : CGColor(srgbRed: 0.909, green: 0.909, blue: 0.925, alpha: 1))
        ctx.fill(CGRect(x: 0, y: canvasHeight - menuBarHeight, width: canvasWidth, height: menuBarHeight))

        // The app's own menu bar icon, right aligned like a real status item
        let iconTint = isDark
            ? NSColor(srgbRed: 0.92, green: 0.92, blue: 0.94, alpha: 1)
            : NSColor(srgbRed: 0.22, green: 0.22, blue: 0.24, alpha: 1)
        if let icon = tintedIcon(size: 16, color: iconTint),
           let iconImage = icon.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            ctx.draw(iconImage, in: CGRect(x: canvasWidth - 16 - 16, y: canvasHeight - menuBarHeight + 7, width: 16, height: 16))
        }

        let panel = CGRect(
            x: margin,
            y: margin,
            width: popoverSize.width,
            height: popoverSize.height
        )
        let panelFill = isDark
            ? resolvedCGColor(.windowBackgroundColor, appearance: appearance)
            : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -2),
            blur: 10,
            color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: isDark ? 0.45 : 0.18)
        )
        ctx.setFillColor(panelFill)
        ctx.fill(panel)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.draw(popover, in: panel)
        ctx.restoreGState()

        if isDark {
            ctx.saveGState()
            ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.12))
            ctx.setLineWidth(1)
            ctx.stroke(panel.insetBy(dx: 0.5, dy: 0.5))
            ctx.restoreGState()
        }

        return ctx.makeImage()
    }

    private static func composeSettingsScene(store: UsageStore, appearance: NSAppearance) -> CGImage? {
        guard let settings = renderHost(
            SettingsView(store: store),
            width: settingsWidth,
            initialHeight: 460,
            minHeight: 440,
            appearance: appearance
        ) else { return nil }

        let size = NSSize(
            width: CGFloat(settings.width) / scale,
            height: CGFloat(settings.height) / scale
        )
        guard let ctx = makeContext(width: size.width, height: size.height) else { return nil }

        ctx.setFillColor(resolvedCGColor(.windowBackgroundColor, appearance: appearance))
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.draw(settings, in: CGRect(origin: .zero, size: size))
        return ctx.makeImage()
    }

    private static func renderHost<V: View>(
        _ view: V,
        width: CGFloat,
        initialHeight: CGFloat,
        minHeight: CGFloat,
        appearance: NSAppearance
    ) -> CGImage? {
        let host = NSHostingView(rootView: view)
        host.appearance = appearance

        var fitted = NSSize(width: width, height: initialHeight)
        appearance.performAsCurrentDrawingAppearance {
            host.frame = NSRect(x: 0, y: 0, width: width, height: initialHeight)
            host.layoutSubtreeIfNeeded()
            fitted = NSSize(width: width, height: max(ceil(host.fittingSize.height), minHeight))
            host.frame = NSRect(origin: .zero, size: fitted)
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(fitted.width * scale),
            pixelsHigh: Int(fitted.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        rep.size = fitted

        appearance.performAsCurrentDrawingAppearance {
            host.cacheDisplay(in: host.bounds, to: rep)
        }
        return rep.cgImage
    }

    private static func makeContext(width: CGFloat, height: CGFloat) -> CGContext? {
        guard let ctx = CGContext(
            data: nil,
            width: Int(width * scale),
            height: Int(height * scale),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.interpolationQuality = .high
        return ctx
    }

    private static func resolvedCGColor(_ color: NSColor, appearance: NSAppearance) -> CGColor {
        var resolved = CGColor(srgbRed: 0.15, green: 0.15, blue: 0.15, alpha: 1)
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB)?.cgColor ?? color.cgColor
        }
        return resolved
    }

    private static func writePNG(_ image: CGImage, to path: String) -> Bool {
        let out = NSBitmapImageRep(cgImage: image)
        guard let data = out.representation(using: .png, properties: [:]) else { return false }
        do {
            try data.write(to: URL(fileURLWithPath: path))
            print("wrote \(path) \(image.width)x\(image.height) \(data.count) bytes")
            return true
        } catch {
            return false
        }
    }

    private static func tintedIcon(size: CGFloat, color: NSColor) -> NSImage? {
        guard let icon = MenuBarIcon.image(size: size) as NSImage? else { return nil }
        let tinted = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            icon.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        return tinted
    }
}

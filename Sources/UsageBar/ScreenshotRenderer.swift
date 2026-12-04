import AppKit
import SwiftUI

/// Renders the popover UI with sample data onto a neutral backdrop, for the
/// README screenshot. It draws only this app's own views and icon.
@MainActor
enum ScreenshotRenderer {
    static func render(to path: String) -> Bool {
        let store = UsageStore.sample()

        let scale: CGFloat = 2
        guard let popover = renderPopover(store: store) else { return false }
        let popoverSize = NSSize(width: CGFloat(popover.width) / scale, height: CGFloat(popover.height) / scale)

        let menuBarHeight: CGFloat = 30
        let margin: CGFloat = 18
        let canvasWidth = popoverSize.width + margin * 2
        let canvasHeight = popoverSize.height + menuBarHeight + margin * 1.5

        guard let ctx = CGContext(
            data: nil,
            width: Int(canvasWidth * scale),
            height: Int(canvasHeight * scale),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }

        ctx.scaleBy(x: scale, y: scale)
        ctx.interpolationQuality = .high
        let height = canvasHeight

        // Backdrop
        ctx.setFillColor(CGColor(srgbRed: 0.949, green: 0.949, blue: 0.961, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight))

        // Menu bar strip along the top
        ctx.setFillColor(CGColor(srgbRed: 0.909, green: 0.909, blue: 0.925, alpha: 1))
        ctx.fill(CGRect(x: 0, y: height - menuBarHeight, width: canvasWidth, height: menuBarHeight))

        // The app's own menu bar icon, right aligned like a real status item
        if let icon = tintedIcon(size: 16),
           let iconImage = icon.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            ctx.draw(iconImage, in: CGRect(x: canvasWidth - 16 - 16, y: height - menuBarHeight + 7, width: 16, height: 16))
        }

        // Popover panel with a soft shadow, clipped to a rounded rectangle
        let panel = CGRect(x: margin, y: height - menuBarHeight - margin * 0.5 - popoverSize.height,
                           width: popoverSize.width, height: popoverSize.height)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 10,
                      color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.18))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.addPath(CGPath(roundedRect: panel, cornerWidth: 12, cornerHeight: 12, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: panel, cornerWidth: 12, cornerHeight: 12, transform: nil))
        ctx.clip()
        ctx.draw(popover, in: panel)
        ctx.restoreGState()

        guard let composed = ctx.makeImage() else { return false }
        let out = NSBitmapImageRep(cgImage: composed)
        guard let data = out.representation(using: .png, properties: [:]) else { return false }
        do {
            try data.write(to: URL(fileURLWithPath: path))
            print("wrote \(path) \(composed.width)x\(composed.height) \(data.count) bytes")
            return true
        } catch {
            return false
        }
    }

    /// Renders the popover view at 2x into a CGImage.
    private static func renderPopover(store: UsageStore) -> CGImage? {
        let host = NSHostingView(rootView: PopoverView(store: store, openSettings: {}))
        host.appearance = NSAppearance(named: .aqua)
        host.frame = NSRect(x: 0, y: 0, width: 384, height: 200)
        host.layoutSubtreeIfNeeded()
        let fitted = NSSize(width: 384, height: max(604, host.fittingSize.height))
        host.frame = NSRect(origin: .zero, size: fitted)
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()

        let scale: CGFloat = 2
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
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep.cgImage
    }

    private static func tintedIcon(size: CGFloat) -> NSImage? {
        guard let icon = MenuBarIcon.image(size: size) as NSImage? else { return nil }
        let tinted = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            icon.draw(in: rect)
            NSColor(srgbRed: 0.22, green: 0.22, blue: 0.24, alpha: 1).set()
            rect.fill(using: .sourceAtop)
            return true
        }
        return tinted
    }
}

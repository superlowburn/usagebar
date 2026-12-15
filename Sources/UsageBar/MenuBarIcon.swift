import AppKit

/// Three usage bars drawn in code. Uses a monochrome template image normally so
/// macOS adapts it to light and dark menu bars, and adds a quiet amber dot in
/// the corner only when a connected provider needs user action to reconnect.
enum MenuBarIcon {
    static func image(size: CGFloat = 18, attention: Bool = false) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let scale = size / 18.0
            (attention ? NSColor.labelColor : NSColor.black).setFill()
            let barWidth: CGFloat = 3.4 * scale
            let gap: CGFloat = 2.2 * scale
            let heights: [CGFloat] = [0.44, 0.92, 0.66]
            let totalWidth = barWidth * CGFloat(heights.count) + gap * CGFloat(heights.count - 1)
            var x = (rect.width - totalWidth) / 2
            let base: CGFloat = 3.5 * scale
            let usable = rect.height - base - 1.5 * scale
            for factor in heights {
                let height = max(3 * scale, usable * factor)
                let bar = NSBezierPath(
                    roundedRect: NSRect(x: x, y: base, width: barWidth, height: height),
                    xRadius: 1.2 * scale,
                    yRadius: 1.2 * scale
                )
                bar.fill()
                x += barWidth + gap
            }
            if attention {
                let dotSize: CGFloat = 4.6 * scale
                let dotRect = NSRect(
                    x: rect.width - dotSize - 0.6 * scale,
                    y: rect.height - dotSize - 0.6 * scale,
                    width: dotSize,
                    height: dotSize
                )
                let halo = dotRect.insetBy(dx: -1.1 * scale, dy: -1.1 * scale)
                NSGraphicsContext.current?.saveGraphicsState()
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: halo).fill()
                NSGraphicsContext.current?.restoreGraphicsState()

                NSColor.systemOrange.setFill()
                NSBezierPath(ovalIn: dotRect).fill()
            }
            return true
        }
        image.isTemplate = !attention
        image.accessibilityDescription = attention ? "UsageBar — provider needs reconnect" : "UsageBar"
        return image
    }
}

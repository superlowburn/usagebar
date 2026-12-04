import AppKit

/// A monochrome template icon for the menu bar: three usage bars, drawn in code
/// so it needs no asset and adapts to light and dark menu bars automatically.
enum MenuBarIcon {
    static func image(size: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            NSColor.black.setFill()
            let barWidth: CGFloat = 3.4
            let gap: CGFloat = 2.2
            let heights: [CGFloat] = [0.44, 0.92, 0.66]
            let totalWidth = barWidth * CGFloat(heights.count) + gap * CGFloat(heights.count - 1)
            var x = (rect.width - totalWidth) / 2
            let base: CGFloat = 3.5
            let usable = rect.height - base - 1.5
            for factor in heights {
                let height = max(3, usable * factor)
                let bar = NSBezierPath(
                    roundedRect: NSRect(x: x, y: base, width: barWidth, height: height),
                    xRadius: 1.2,
                    yRadius: 1.2
                )
                bar.fill()
                x += barWidth + gap
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "UsageBar"
        return image
    }
}

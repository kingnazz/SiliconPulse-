import AppKit
import SwiftUI

/// The SiliconPulse mark, drawn like the app icon (Resources/AppIcon.svg) without its tile:
/// a silicon die with a pulse running through it, ending on Vlyntro's coral full stop.
/// One drawing routine serves the in-app mark and the menu bar template image, so they always match.
enum BrandMark {
    /// Draws the mark into `rect` (y-up), stroking with the current color. The full stop is filled with
    /// `dotColor`, or with the stroke color when nil (template images are a single color).
    static func draw(in rect: CGRect, lineWidth: CGFloat, dotColor: NSColor? = nil) {
        // Icon coordinates (1024 canvas, y down); the mark spans 196...828 of it.
        let span: CGFloat = 632, origin: CGFloat = 196
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + (x - origin) / span * rect.width,
                    y: rect.maxY - (y - origin) / span * rect.height)
        }
        let unit = rect.width / span
        let thin = lineWidth * 0.78

        let dieOrigin = p(300, 724)
        let die = CGRect(x: dieOrigin.x, y: dieOrigin.y, width: 424 * unit, height: 424 * unit)
        let body = NSBezierPath(roundedRect: die, xRadius: 92 * unit, yRadius: 92 * unit)
        body.lineWidth = thin
        body.stroke()

        // Pins: three above and below, two on each side (the pulse and the full stop take the middle).
        let pins = NSBezierPath()
        pins.lineWidth = thin
        pins.lineCapStyle = .round
        for c: CGFloat in [406, 512, 618] {
            pins.move(to: p(c, 222)); pins.line(to: p(c, 248))
            pins.move(to: p(c, 776)); pins.line(to: p(c, 802))
        }
        for c: CGFloat in [406, 618] {
            pins.move(to: p(222, c)); pins.line(to: p(248, c))
            pins.move(to: p(776, c)); pins.line(to: p(802, c))
        }
        NSGraphicsContext.current?.saveGraphicsState()
        NSGraphicsContext.current?.cgContext.setAlpha(0.55)
        pins.stroke()
        NSGraphicsContext.current?.restoreGraphicsState()

        let pulse = NSBezierPath()
        pulse.lineWidth = lineWidth
        pulse.lineJoinStyle = .round
        pulse.lineCapStyle = .round
        pulse.move(to: p(220, 512))
        for point in [p(404, 512), p(452, 418), p(540, 618), p(596, 512), p(700, 512)] { pulse.line(to: point) }
        pulse.stroke()

        let r = 40 * unit
        let center = p(790, 512)
        let dot = NSBezierPath(ovalIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        if let dotColor {
            NSGraphicsContext.current?.saveGraphicsState()
            dotColor.setFill()
            dot.fill()
            NSGraphicsContext.current?.restoreGraphicsState()
        } else {
            NSColor.black.setFill()
            dot.fill()
        }
    }

    /// Template image for the status item; macOS tints it for light/dark menu bars.
    static let menuBarImage: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            NSColor.black.setStroke()
            draw(in: rect, lineWidth: 1.5)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "SiliconPulse"
        return image
    }()

    /// Colored image for in-app use.
    static func image(size: CGFloat, color: NSColor, dotColor: NSColor) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            color.setStroke()
            draw(in: rect, lineWidth: max(1.3, size / 11), dotColor: dotColor)
            return true
        }
    }
}

/// In-app brand mark: ink (paper in dark mode) with the coral full stop.
struct AppMark: View {
    var size: CGFloat = 18
    @Environment(\.colorScheme) private var colorScheme

    /// One image per size and appearance: the popover re-renders every second while open, and a new
    /// NSImage each time would make SwiftUI redraw the mark every time.
    @MainActor private static var cache: [String: NSImage] = [:]

    var body: some View {
        Image(nsImage: Self.image(size: size, dark: colorScheme == .dark))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    @MainActor private static func image(size: CGFloat, dark: Bool) -> NSImage {
        let key = "\(size)|\(dark)"
        if let cached = cache[key] { return cached }
        // Resolve the colors for this appearance now; the drawing handler may run later under another one.
        var color = NSColor(Theme.ink)
        var dot = NSColor(Theme.coral)
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            color = NSColor(Theme.ink).usingColorSpace(.sRGB) ?? color
            dot = NSColor(Theme.coral).usingColorSpace(.sRGB) ?? dot
        }
        let image = BrandMark.image(size: size, color: color, dotColor: dot)
        cache[key] = image
        return image
    }
}

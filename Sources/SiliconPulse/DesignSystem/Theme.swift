import AppKit
import SiliconPulseCore
import SwiftUI

/// Design tokens, in the Vlyntro style: ink on paper, hairline cards, one coral accent.
/// Light values are Vlyntro's palette as published; dark values follow Vlyntro's derived dark theme
/// (ink becomes the surface, paper becomes the text). Color is reserved for data series,
/// the active AI workload, status and interaction.
enum Theme {
    // MARK: Vlyntro palette

    static let paper = hex(light: 0xFAF6F0, dark: 0x1D1D1D)
    static let card = hex(light: 0xFFFDF9, dark: 0x2A2A2A)
    /// Vlyntro "sand": the second neutral (sidebar, fills, tracks).
    static let sand = hex(light: 0xF2ECE2, dark: 0x303030)
    static let ink = hex(light: 0x2A2A2A, dark: 0xFAF6F0)
    static let sidebar = hex(light: 0xF2ECE2, dark: 0x171717)

    static let coral = hex(light: 0xE07856, dark: 0xE07856)
    static let coralInk = hex(light: 0x9A3F22, dark: 0xF0A58C)
    static let sage = hex(light: 0x6E8A56, dark: 0x8FB374)
    static let sageInk = hex(light: 0x4D6A39, dark: 0xB5C7A3)
    static let butter = hex(light: 0xD9A92A, dark: 0xF2C94C)
    static let butterInk = hex(light: 0x8A5D00, dark: 0xF2C94C)
    static let sky = hex(light: 0x5F9DBD, dark: 0x8FBCD4)
    static let skyInk = hex(light: 0x2F6A8A, dark: 0xA9CDE0)
    static let destructive = hex(light: 0xB54732, dark: 0xF4796B)

    // MARK: Resource hues (data series)

    // Vlyntro has four hues; GPU and network need two more that sit with them, derived here.
    static let cpu = sky
    static let gpu = hex(light: 0x8A6AA6, dark: 0xB89CD2)
    static let memory = sage
    static let disk = hex(light: 0xC08A1E, dark: 0xF2C94C)
    static let network = hex(light: 0x3F8C8A, dark: 0x7CC2BE)
    /// The local-AI accent: Vlyntro's coral, deepened in light mode so text in it stays readable on paper.
    static let ai = hex(light: 0xC85F3C, dark: 0xF0A58C)

    // MARK: Status

    static let good = sage
    static let caution = hex(light: 0xB07D00, dark: 0xF2C94C)
    static let critical = destructive
    static let muted = Color.secondary

    // MARK: Surfaces (three levels)

    /// Level 1: the page itself, paper.
    static let page = paper
    /// Level 2: a card on the page; always drawn with a hairline.
    static let raised = card
    /// Level 3: emphasized or interactive surfaces (hover, the active-model hero).
    static let emphasized = sand
    /// Ink (or paper, in dark mode) at 12%, as Vlyntro's border token.
    static let hairline = Color(nsColor: NSColor(name: "SP.hairline") { appearance in
        appearance.isDark ? Theme.rgb(0xFAF6F0, alpha: 0.12) : Theme.rgb(0x2A2A2A, alpha: 0.12)
    })
    static let grid = Color(nsColor: NSColor(name: "SP.grid") { appearance in
        appearance.isDark ? Theme.rgb(0xFAF6F0, alpha: 0.07) : Theme.rgb(0x2A2A2A, alpha: 0.07)
    })
    /// Track behind bars and meters.
    static let track = Color(nsColor: NSColor(name: "SP.track") { appearance in
        appearance.isDark ? Theme.rgb(0xFAF6F0, alpha: 0.10) : Theme.rgb(0x2A2A2A, alpha: 0.08)
    })

    // Legacy names kept for the few places that still use them.
    static let separator = hairline
    static let panelFill = raised

    // MARK: Geometry

    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    /// Vlyntro shapes: 12 pt controls, 20 pt panels and cards; buttons are capsules.
    enum Radius {
        static let small: CGFloat = 6
        static let medium: CGFloat = 12
        static let large: CGFloat = 20
    }

    static let pagePadding: CGFloat = 28
    static let sectionSpacing: CGFloat = 28
    static let panelRadius = Radius.large

    // MARK: Motion

    /// One curve, Vlyntro's ease-vx (0.2, 0.8, 0.2, 1): 150 ms feedback, 240 ms panels.
    enum Motion {
        static let quick = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.15)
        static let standard = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.24)
        /// Period of the live-inference pulse.
        static let pulsePeriod: CFTimeInterval = 1.8
    }

    // MARK: Status helpers

    static func color(for pressure: MemoryPressure) -> Color {
        switch pressure {
        case .normal: return good
        case .warning: return caution
        case .critical: return critical
        case .unknown: return muted
        }
    }

    static func color(for thermal: ThermalLevel) -> Color {
        switch thermal {
        case .normal: return good
        case .elevated: return caution
        case .serious, .critical: return critical
        case .unknown: return muted
        }
    }

    static func color(for state: AIWorkloadState) -> Color {
        switch state {
        case .modelLoaded, .processOnly: return good
        case .idle: return muted
        case .apiUnreachable: return caution
        }
    }

    /// Utilization-tinted color: neutral until load is genuinely high.
    static func load(_ fraction: Double, base: Color) -> Color {
        fraction >= 0.9 ? critical : (fraction >= 0.75 ? caution : base)
    }

    private static func hex(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            Theme.rgb(appearance.isDark ? dark : light)
        })
    }

    fileprivate static func rgb(_ value: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
                green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255,
                alpha: alpha)
    }
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}

/// Vlyntro typefaces, bundled in Contents/Resources/Fonts (SIL OFL): Parkinsans for page titles,
/// Manrope for everything a person reads or operates. Falls back to the system font when they are
/// not installed (for example under `swift run`, which has no bundle).
enum VXFont {
    private static let available: Bool = NSFont(name: "Manrope-Medium", size: 12) != nil

    /// Manrope, one step heavier than the requested system weight, as Vlyntro sets body text at 500.
    static func text(_ size: CGFloat, _ weight: Font.Weight) -> Font {
        guard available else { return .system(size: size, weight: weight) }
        let face: String
        switch weight {
        case .bold, .heavy, .black: face = "Manrope-Bold"
        case .semibold, .medium: face = "Manrope-SemiBold"
        default: face = "Manrope-Medium"
        }
        return .custom(face, fixedSize: size)
    }

    /// Parkinsans for titles.
    static func display(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font {
        guard available, NSFont(name: "Parkinsans-Bold", size: size) != nil else { return .system(size: size, weight: weight) }
        return .custom(weight == .semibold ? "Parkinsans-SemiBold" : "Parkinsans-Bold", fixedSize: size)
    }
}

extension Font {
    /// Body face at a fixed size; drop-in for `.system(size:weight:)`.
    static func vx(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        VXFont.text(size, weight)
    }
}

/// Type scale. Changing numbers use tabular digits (Manrope has them; Parkinsans does not, so
/// numbers never use the display face).
extension Font {
    static let pageTitle = VXFont.display(24)
    static let heroTitle = VXFont.display(24)
    static let heroMetric = Font.vx(size: 34, weight: .bold).monospacedDigit()
    static let metricLarge = Font.vx(size: 28, weight: .bold).monospacedDigit()
    static let metric = Font.vx(size: 20, weight: .semibold).monospacedDigit()
    static let metricSmall = Font.vx(size: 15, weight: .semibold).monospacedDigit()
    static let sectionTitle = Font.vx(size: 15, weight: .semibold)
    static let body13 = Font.vx(size: 13)
    static let label = Font.vx(size: 12, weight: .medium)
    static let meta = Font.vx(size: 11)
    static let metaMedium = Font.vx(size: 11, weight: .medium)
    /// Small label for hero markers and compact column labels (sentence case: Vlyntro uses no all-caps labels).
    static let overline = Font.vx(size: 11, weight: .semibold)
    static let numeric = Font.vx(size: 12).monospacedDigit()
    static let numericMedium = Font.vx(size: 12, weight: .medium).monospacedDigit()

    // Legacy names.
    static let metricValue = metricLarge
    static let metricValueLarge = heroMetric
    static let metricUnit = Font.vx(size: 13, weight: .medium)
    static let sectionLabel = overline
}

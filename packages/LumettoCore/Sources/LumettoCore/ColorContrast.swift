import Foundation

/// WCAG relative-luminance contrast helpers for custom calendar colors and account badge inks.
public enum ColorContrast {
    public struct RGB: Equatable, Sendable {
        public var r: Double
        public var g: Double
        public var b: Double

        public init(r: Double, g: Double, b: Double) {
            self.r = min(max(r, 0), 1)
            self.g = min(max(g, 0), 1)
            self.b = min(max(b, 0), 1)
        }
    }

    public static let darkSurfaceHex = "#211f1c"
    public static let lightSurfaceHex = "#faf7f0"
    public static let darkInkHex = "#2a2620"
    public static let lightInkHex = "#ede8df"

    public static func parseHex(_ hex: String) -> RGB? {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 7, trimmed.hasPrefix("#"),
              let value = UInt32(trimmed.dropFirst(), radix: 16) else { return nil }
        return RGB(
            r: Double((value >> 16) & 0xff) / 255.0,
            g: Double((value >> 8) & 0xff) / 255.0,
            b: Double(value & 0xff) / 255.0
        )
    }

    public static func formatHex(_ rgb: RGB) -> String {
        let r = Int((min(max(rgb.r, 0), 1) * 255.0).rounded())
        let g = Int((min(max(rgb.g, 0), 1) * 255.0).rounded())
        let b = Int((min(max(rgb.b, 0), 1) * 255.0).rounded())
        return String(format: "#%02x%02x%02x", r, g, b)
    }

    public static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        func linearize(_ channel: Double) -> Double {
            let c = min(max(channel, 0), 1)
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    public static func contrastRatio(_ l1: Double, _ l2: Double) -> Double {
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    public static func contrastRatio(between hexA: String, and hexB: String) -> Double? {
        guard let a = parseHex(hexA), let b = parseHex(hexB) else { return nil }
        return contrastRatio(
            relativeLuminance(r: a.r, g: a.g, b: a.b),
            relativeLuminance(r: b.r, g: b.g, b: b.b)
        )
    }

    private static func mix(_ base: RGB, toward target: RGB, amount: Double) -> RGB {
        let t = min(max(amount, 0), 1)
        return RGB(
            r: base.r + (target.r - base.r) * t,
            g: base.g + (target.g - base.g) * t,
            b: base.b + (target.b - base.b) * t
        )
    }

    /// Iteratively lifts dark custom colors on dark surfaces or deepens bright colors on light surfaces
    /// until the contrast ratio against the surface meets `minContrast`. Already-accessible colors pass through unchanged.
    public static func adjustedHex(_ hex: String, onDark: Bool, minContrast: Double = 3.2) -> String {
        guard let base = parseHex(hex) else { return hex }
        let surfaceHex = onDark ? darkSurfaceHex : lightSurfaceHex
        let targetHex = onDark ? lightInkHex : darkInkHex
        guard let surface = parseHex(surfaceHex), let target = parseHex(targetHex) else { return hex }

        let surfaceLum = relativeLuminance(r: surface.r, g: surface.g, b: surface.b)
        let baseLum = relativeLuminance(r: base.r, g: base.g, b: base.b)
        if contrastRatio(baseLum, surfaceLum) >= minContrast {
            return formatHex(base)
        }

        for step in 1...20 {
            let t = Double(step) / 20.0
            let candidate = mix(base, toward: target, amount: t)
            let lum = relativeLuminance(r: candidate.r, g: candidate.g, b: candidate.b)
            if contrastRatio(lum, surfaceLum) >= minContrast {
                return formatHex(candidate)
            }
        }
        return targetHex
    }

    /// High-contrast badge ink derived from an accent hex (`>= 4.5:1` against card surface).
    public static func badgeTextHex(from accentHex: String, onDark: Bool) -> String {
        adjustedHex(accentHex, onDark: onDark, minContrast: 4.5)
    }
}

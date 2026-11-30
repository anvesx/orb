import CoreGraphics

/// The ink's colours for one ground (drawing-engine.md section 5.6).
public struct Palette: Equatable, Sendable {
    public var base: InkColour
    public var luma: CGFloat
    public var ground: Ground
    public var stroke: InkColour
    public var words: InkColour
    public var highlighter: InkColour
}

/// Ink that reads on any screen: the companion's colour, kept in hue and darkened or lightened in 10 % steps until it
/// stands off the luma of the screen around the target. The app samples the ring; this decides.
public enum Contrast {
    public enum Use: Sendable { case stroke, words }

    static let nearBlack = InkColour(hex: 0x15171C)
    static let white = InkColour(hex: 0xFFFFFF)

    public static func palette(_ base: InkColour, on luma: CGFloat) -> Palette {
        let ground = ground(luma)
        return Palette(base: base, luma: luma, ground: ground, stroke: ink(base, on: luma, for: .stroke),
                       words: ink(base, on: luma, for: .words), highlighter: highlighter(on: ground))
    }

    /// Light from just above the perceptual middle grey (L* 50) up.
    public static func ground(_ luma: CGFloat) -> Ground { luma >= 0.18 ? .light : .dark }

    public static func ink(_ base: InkColour, on luma: CGFloat, for use: Use) -> InkColour {
        let ground = ground(luma)
        let needed: CGFloat = use == .stroke ? 0.2 : ground == .light ? 0.3 : 0.45
        let extreme = ground == .light ? nearBlack : white
        guard saturation(base) >= 0.15 else { return extreme }
        func reads(_ c: InkColour) -> Bool { abs(self.luma(c) - luma) >= needed }
        guard !reads(base) else { return base }
        for lighten in ground == .light ? [false, true] : [true, false] {
            var colour = base
            for _ in 0..<20 {
                colour = lighten ? colour.mixed(with: 1, by: 0.1) : colour.mixed(with: 0, by: 0.1)
                if reads(colour) { return colour }
            }
        }
        return extreme
    }

    /// Yellow on a light page. Over a dark one any yellow mixes to olive (judged in the gallery at alphas up to
    /// 0.55), so the band is a pink highlighter there, which stays a clear colour and keeps light text readable.
    static func highlighter(on ground: Ground) -> InkColour {
        ground == .light ? InkColour(hex: 0xFFE066, alpha: 0.34) : InkColour(hex: 0xFF5FA2, alpha: 0.4)
    }

    /// WCAG relative luminance of an sRGB colour, 0 black to 1 white.
    public static func luma(_ c: InkColour) -> CGFloat { luma(red: c.red, green: c.green, blue: c.blue) }

    public static func luma(red: CGFloat, green: CGFloat, blue: CGFloat) -> CGFloat {
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    public static func meanLuma(_ pixels: [(CGFloat, CGFloat, CGFloat)]) -> CGFloat? {
        guard !pixels.isEmpty else { return nil }
        return pixels.reduce(0) { $0 + luma(red: $1.0, green: $1.1, blue: $1.2) } / CGFloat(pixels.count)
    }

    /// Points every `step` in the band `width` wide around `rect`: the page a mark sits on, not what it marks.
    public static func ring(around rect: CGRect, width: CGFloat = 8, step: CGFloat = 2) -> [CGPoint] {
        let outer = rect.insetBy(dx: -width, dy: -width)
        var points: [CGPoint] = []
        for x in stride(from: outer.minX + step / 2, to: outer.maxX, by: step) {
            for y in stride(from: outer.minY + step / 2, to: rect.minY, by: step) { points.append(CGPoint(x: x, y: y)) }
            for y in stride(from: rect.maxY + step / 2, to: outer.maxY, by: step) { points.append(CGPoint(x: x, y: y)) }
        }
        for y in stride(from: rect.minY + step / 2, to: rect.maxY, by: step) {
            for x in stride(from: outer.minX + step / 2, to: rect.minX, by: step) { points.append(CGPoint(x: x, y: y)) }
            for x in stride(from: rect.maxX + step / 2, to: outer.maxX, by: step) { points.append(CGPoint(x: x, y: y)) }
        }
        return points
    }

    static func saturation(_ c: InkColour) -> CGFloat {
        let high = max(c.red, c.green, c.blue)
        return high > 0 ? (high - min(c.red, c.green, c.blue)) / high : 0
    }
}

extension InkColour {
    /// Each channel moved `share` of the way to `target` (0 black, 1 white): the hue stays.
    func mixed(with target: CGFloat, by share: CGFloat) -> InkColour {
        InkColour(red: red + (target - red) * share, green: green + (target - green) * share,
                  blue: blue + (target - blue) * share, alpha: alpha)
    }
}

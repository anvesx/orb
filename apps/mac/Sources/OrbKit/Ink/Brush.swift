import CoreGraphics

/// What a piece is drawn with (drawing-engine.md section 5.3).
public enum Brush: Equatable, Sendable {
    case pen, felt, highlighter, wash, paper, plate
    /// Handwriting: glyph outlines filled solid (section 5.4).
    case hand

    /// The pen's width in points, for the brushes that stroke a centreline.
    public var size: CGFloat? {
        switch self {
        case .pen: 3.2
        case .felt: 2.2
        case .highlighter, .wash, .paper, .plate, .hand: nil
        }
    }

    public var profile: Stroke.Profile? {
        switch self {
        case .pen: .pen
        case .felt: .felt
        case .highlighter, .wash, .paper, .plate, .hand: nil
        }
    }

    public func alpha(on ground: Ground) -> CGFloat {
        switch self {
        case .pen, .felt, .hand: 1
        case .highlighter: ground == .light ? 0.34 : 0.26
        case .wash: 0.14
        case .paper: 0.96
        case .plate: 0.5
        }
    }

    public static func highlighterHeight(forLine height: CGFloat) -> CGFloat { 0.95 * height }
}

/// Whether ink sits on a light or a dark screen; `Contrast` (section 5.6) decides it from the frame's luma.
public enum Ground: Equatable, Sendable { case light, dark }

public struct InkColour: Equatable, Sendable {
    public var red: CGFloat
    public var green: CGFloat
    public var blue: CGFloat
    public var alpha: CGFloat

    public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 1) {
        (self.red, self.green, self.blue, self.alpha) = (red, green, blue, alpha)
    }

    public init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    /// No multiply blend reaches other apps' windows from an overlay, so the yellow is chosen for the ground instead.
    public static func highlighter(on ground: Ground) -> InkColour {
        InkColour(hex: ground == .light ? 0xFFE066 : 0xFFD84D, alpha: Brush.highlighter.alpha(on: ground))
    }

    /// The alpha that, laid down twice, comes out at this colour's alpha.
    var halved: InkColour {
        var colour = self
        colour.alpha = 1 - (1 - alpha).squareRoot()
        return colour
    }
}

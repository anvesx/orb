import CoreGraphics
import Foundation

/// A mark ("m3") or a card part ("c1/cache", "c1/cache>db", "c1/title").
public typealias PartID = String

public struct InkPiece: Equatable, @unchecked Sendable {  // CGPath is immutable
    public enum Layer: Equatable, Sendable { case under, ink, words }

    public enum Reveal: Equatable, Sendable {
        case pen(length: CGFloat)
        case wipe(width: CGFloat)
        /// Words wiped in left to right behind a slanted edge, for longer the more letters there are.
        case write(characters: Int)
        case fade
        case pop
    }

    public var part: PartID
    public var outline: CGPath
    public var centreline: [CGPoint]
    public var brush: Brush
    public var colour: InkColour
    public var layer: Layer
    public var reveal: Reveal
    public var glow: Glow?
}

/// A glow in the ink's own colour, cast by the outline (marks over the screen only).
public struct Glow: Equatable, Sendable {
    public var blur: CGFloat
    public var opacity: CGFloat

    public static let mark = Glow(blur: 6, opacity: 0.5)
}

/// Pieces in draw order.
public struct InkPlan: Equatable, Sendable {
    public var pieces: [InkPiece]

    public init(pieces: [InkPiece]) { self.pieces = pieces }
}

public struct Timing: Equatable, Sendable {
    public var start: TimeInterval
    public var duration: TimeInterval

    public init(start: TimeInterval, duration: TimeInterval) {
        self.start = start
        self.duration = duration
    }

    /// How a hand would draw the plan unpaced (section 5.5): each piece starts when the one before is part done.
    public static func natural(_ plan: InkPlan) -> [Timing] {
        var start: TimeInterval = 0
        return plan.pieces.map { piece in
            let (duration, next): (TimeInterval, Double) = switch piece.reveal {
            case .pen(let length): (min(max(0.2 + Double(length) / 1100, 0.25), 1.1), 0.75)
            case .wipe: (0.35, 0.6)
            case .write(let n): (min(max(0.3 + 0.028 * Double(n), 0.35), 1.4), 0.7)
            case .fade: (0.3, 0)
            case .pop: (0, 0)
            }
            defer { start += duration * next }
            return Timing(start: start, duration: duration)
        }
    }
}

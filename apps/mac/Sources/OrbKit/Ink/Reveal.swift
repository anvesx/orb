import CoreGraphics
import Foundation

/// A cubic-bezier timing curve from (0, 0) to (1, 1), the same curve Core Animation runs, so a frozen frame shows
/// what the live layer would.
public struct Easing: Equatable, Sendable {
    public var c1: CGPoint
    public var c2: CGPoint

    public init(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
        (c1, c2) = (CGPoint(x: x1, y: y1), CGPoint(x: x2, y: y2))
    }

    /// A short press, a long glide, a soft landing (section 5.5).
    public static let pen = Easing(0.3, 0.1, 0.4, 1.0)
    public static let wipe = Easing(0.42, 0, 0.58, 1)
    public static let linear = Easing(0, 0, 1, 1)

    /// The curve's value at time fraction `x`.
    public func callAsFunction(_ x: CGFloat) -> CGFloat {
        guard x > 0 else { return 0 }
        guard x < 1 else { return 1 }
        var (low, high, t) = (CGFloat(0), CGFloat(1), x)
        for _ in 0..<40 {
            let value = Self.bezier(t, c1.x, c2.x)
            if abs(value - x) < 1e-7 { break }
            if value < x { low = t } else { high = t }
            t = (low + high) / 2
        }
        return Self.bezier(t, c1.y, c2.y)
    }

    private static func bezier(_ t: CGFloat, _ p1: CGFloat, _ p2: CGFloat) -> CGFloat {
        let u = 1 - t
        return 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t
    }
}

extension InkPiece.Reveal {
    public var easing: Easing {
        switch self {
        case .pen: .pen
        case .wipe, .write: .wipe
        case .fade, .pop: .linear
        }
    }
}

extension Timing {
    /// How far through its reveal a piece is at `time`, eased: 0 before it starts, 1 once it is done.
    public func progress(at time: TimeInterval, easing: Easing) -> CGFloat {
        guard time > start else { return 0 }
        guard duration > 0, time < start + duration else { return 1 }
        return easing(CGFloat((time - start) / duration))
    }

    /// Erasing undraws backwards, last drawn first, 0.35 s each, staggered by min(0.04, 0.4 / n) s (section 5.5).
    public static func erasing(_ plan: InkPlan) -> [Timing] {
        let n = plan.pieces.count
        let stagger = min(0.04, 0.4 / Double(max(n, 1)))
        return plan.pieces.indices.map { Timing(start: Double(n - 1 - $0) * stagger, duration: 0.35) }
    }
}

extension InkPiece {
    /// What a still frame shows of this piece `progress` of the way through its reveal: a pen stroke as far as the
    /// pen has gone, a wipe cut at its leading edge, a fill at partial opacity.
    public func revealed(_ progress: CGFloat) -> (outline: CGPath, opacity: CGFloat) {
        let p = min(max(progress, 0), 1)
        guard p < 1 else { return (outline, 1) }
        switch reveal {
        case .pen:
            guard let size = brush.size, let profile = brush.profile else { return (outline, p) }
            return (Stroke.outline(centreline, size: size, profile: profile, upTo: p), 1)
        case .wipe:
            let b = outline.boundingBoxOfPath
            let shown = CGRect(x: b.minX - 1, y: b.minY - 1, width: (b.width + 1) * p, height: b.height + 2)
            return (outline.intersection(CGPath(rect: shown, transform: nil)), 1)
        case .write:
            return (outline.intersection(Self.slantedWipe(over: outline.boundingBoxOfPath, p)), 1)
        case .fade: return (outline, p)
        case .pop: return (outline, p > 0 ? 1 : 0)
        }
    }

    /// The slant of a written wipe's leading edge from upright, its top ahead of its foot like a hand moving right.
    public static let writeSlant: CGFloat = 10 * .pi / 180

    /// The part of `bounds` a slanted edge has passed `progress` of the way across.
    static func slantedWipe(over bounds: CGRect, _ progress: CGFloat) -> CGPath {
        let across = CGPoint(x: cos(writeSlant), y: -sin(writeSlant))
        let along = across.perpendicular
        let start = CGPoint(x: bounds.minX, y: bounds.maxY).dot(across)
        let end = CGPoint(x: bounds.maxX, y: bounds.minY).dot(across)
        let edge = across * (start + (end - start) * progress)
        let far = (bounds.width + bounds.height) * 2 + 10
        let shown = CGMutablePath()
        shown.addLines(between: [edge + along * far, edge - along * far,
                                 edge - along * far - across * far, edge + along * far - across * far])
        shown.closeSubpath()
        return shown
    }

    /// The widest the pen gets along this piece, for a reveal mask that must cover the whole stroke.
    public var maxWidth: CGFloat {
        guard let size = brush.size, let profile = brush.profile else { return 0 }
        return Stroke.widths(centreline, size: size, profile: profile).max() ?? 0
    }
}

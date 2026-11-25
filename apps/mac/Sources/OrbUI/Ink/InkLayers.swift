import OrbKit
import QuartzCore

/// An ink plan as a layer tree (drawing-engine.md section 6): one filled shape layer per piece under `under`, `ink`
/// and `words`. Built drawn; `reveal` animates it in on the media clock, `freeze` poses it at a moment for a still
/// frame, `erase` undraws it backwards. Nothing here decides shape, colour or time.
@MainActor
public final class InkLayers {
    public let root = CALayer()
    public let plan: InkPlan
    public let timings: [Timing]
    /// When the last piece is down, in seconds after the reveal begins.
    public var duration: TimeInterval { timings.map { $0.start + $0.duration }.max() ?? 0 }

    private let scale: CGFloat
    private var shapes: [CAShapeLayer] = []

    public init(_ plan: InkPlan, timings: [Timing], scale: CGFloat) {
        precondition(plan.pieces.count == timings.count, "one timing per piece")
        self.plan = plan
        self.timings = timings
        self.scale = scale
        Self.quietly { build() }
    }

    /// Animates every piece in, piece `i` from `begin + timings[i].start`, all declared up front; settles when done.
    public func reveal(begin: CFTimeInterval) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in MainActor.assumeIsolated { self?.settle() } }
        root.shouldRasterize = false
        for (i, piece) in plan.pieces.enumerated() {
            let timing = timings[i]
            animate(shapes[i], piece, from: 0, to: 1, at: begin + timing.start, for: timing.duration,
                    easing: piece.reveal.easing)
        }
        CATransaction.commit()
    }

    /// Undraws every piece, last drawn first, then removes the tree.
    public func erase(begin: CFTimeInterval, completion: (@MainActor () -> Void)? = nil) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [root] in
            MainActor.assumeIsolated {
                root.removeFromSuperlayer()
                completion?()
            }
        }
        root.shouldRasterize = false
        for (i, timing) in Timing.erasing(plan).enumerated() {
            animate(shapes[i], plan.pieces[i], from: 1, to: 0, at: begin + timing.start, for: timing.duration,
                    easing: .pen)
        }
        CATransaction.commit()
    }

    /// Poses the tree as it looks `time` seconds into the reveal, or into the erase when `erasing`, without masks or
    /// animations, so `CALayer.render(in:)` draws it.
    public func freeze(at time: TimeInterval, erasing: Bool = false) {
        let schedule = erasing ? Timing.erasing(plan) : timings
        Self.quietly {
            for (i, piece) in plan.pieces.enumerated() {
                let shape = shapes[i]
                let eased = schedule[i].progress(at: time, easing: erasing ? .pen : piece.reveal.easing)
                let (outline, opacity) = piece.revealed(erasing ? 1 - eased : eased)
                var shift = CGAffineTransform(translationX: -shape.frame.minX - root.frame.minX,
                                              y: -shape.frame.minY - root.frame.minY)
                shape.mask = nil
                shape.path = outline.copy(using: &shift)
                if shape.shadowOpacity > 0 { shape.shadowPath = shape.path }
                shape.opacity = Float(opacity)
            }
        }
    }

    /// Masks off, the tree rasterized at the screen's scale: a drawn mark costs one bitmap.
    public func settle() {
        Self.quietly {
            for shape in shapes { shape.mask = nil }
            root.rasterizationScale = scale
            root.shouldRasterize = true
        }
    }

    private func build() {
        let frames = plan.pieces.map { piece in
            piece.outline.boundingBoxOfPath.insetBy(dx: -margin(piece), dy: -margin(piece)).integral
        }
        let all = frames.reduce(CGRect.null) { $0.union($1) }
        root.frame = all.isNull ? .zero : all
        root.contentsScale = scale
        var groups: [InkPiece.Layer: CALayer] = [:]
        for layer in [InkPiece.Layer.under, .ink, .words] {
            let group = CALayer()
            group.frame = root.bounds
            group.contentsScale = scale
            root.addSublayer(group)
            groups[layer] = group
        }
        shapes = zip(plan.pieces, frames).map { piece, frame in
            let shape = CAShapeLayer()
            shape.frame = frame.offsetBy(dx: -all.minX, dy: -all.minY)
            shape.contentsScale = scale
            var shift = CGAffineTransform(translationX: -frame.minX, y: -frame.minY)
            shape.path = piece.outline.copy(using: &shift)
            shape.fillColor = piece.colour.cgColor
            shape.strokeColor = nil
            if let glow = piece.glow {
                shape.shadowPath = shape.path
                shape.shadowColor = piece.colour.cgColor.copy(alpha: 1)
                shape.shadowRadius = glow.blur
                shape.shadowOpacity = Float(glow.opacity)
                shape.shadowOffset = .zero
            }
            groups[piece.layer]?.addSublayer(shape)
            return shape
        }
    }

    /// Room around a piece's outline for its glow, and for a pen mask's round caps.
    private func margin(_ piece: InkPiece) -> CGFloat {
        2 + piece.maxWidth + (piece.glow.map { 2 * $0.blur } ?? 0)
    }

    private func animate(_ shape: CAShapeLayer, _ piece: InkPiece, from: CGFloat, to: CGFloat,
                         at begin: CFTimeInterval, for duration: TimeInterval, easing: Easing) {
        let timing = CAMediaTimingFunction(controlPoints: Float(easing.c1.x), Float(easing.c1.y),
                                           Float(easing.c2.x), Float(easing.c2.y))
        func basic(_ keyPath: String, _ a: Any, _ b: Any) -> CABasicAnimation {
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.fromValue = a
            animation.toValue = b
            animation.beginTime = begin
            animation.duration = max(duration, 0.001)
            animation.timingFunction = timing
            animation.fillMode = .backwards
            return animation
        }
        switch piece.reveal {
        case .pen:
            let mask = penMask(shape, piece)
            mask.strokeEnd = to
            mask.add(basic("strokeEnd", from, to), forKey: "pen")
        case .wipe, .write:
            let slant: CGFloat = if case .write = piece.reveal { InkPiece.writeSlant } else { 0 }
            let (mask, length) = wipeMask(shape, slant: slant)
            let soft = min(12 / max(length, 1), 0.3)
            let shown: [NSNumber] = [1, NSNumber(value: Double(1 + soft))]
            let hidden: [NSNumber] = [NSNumber(value: Double(-soft)), 0]
            mask.locations = to == 1 ? shown : hidden
            mask.add(basic("locations", from == 1 ? shown : hidden, to == 1 ? shown : hidden), forKey: "wipe")
        case .fade, .pop:
            shape.opacity = Float(to)
            shape.add(basic("opacity", from, to), forKey: "fade")
        }
    }

    /// The centreline stroked wide enough to uncover the whole outline and its glow, round-capped like the pen.
    private func penMask(_ shape: CAShapeLayer, _ piece: InkPiece) -> CAShapeLayer {
        let mask = CAShapeLayer()
        mask.frame = shape.bounds
        mask.contentsScale = scale
        let origin = CGPoint(x: shape.frame.minX + root.frame.minX, y: shape.frame.minY + root.frame.minY)
        let path = CGMutablePath()
        path.addLines(between: piece.centreline.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) })
        mask.path = path
        mask.fillColor = nil
        mask.strokeColor = CGColor(gray: 0, alpha: 1)
        mask.lineWidth = 2 * piece.maxWidth + 2 + (piece.glow.map { 2 * $0.blur } ?? 0)
        mask.lineCap = .round
        mask.lineJoin = .round
        shape.mask = mask
        return mask
    }

    /// A gradient whose edges lean `slant` from upright, top ahead, spanning the bounds from the top-left corner to
    /// the bottom-right; returns it with that span in points.
    private func wipeMask(_ shape: CAShapeLayer, slant: CGFloat) -> (CAGradientLayer, CGFloat) {
        let mask = CAGradientLayer()
        let size = shape.bounds.size
        mask.frame = shape.bounds
        mask.contentsScale = scale
        mask.colors = [CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 0)]
        let length = size.width * cos(slant) + size.height * sin(slant)
        let start = CGPoint(x: 0, y: slant == 0 ? size.height / 2 : size.height)
        let end = CGPoint(x: start.x + length * cos(slant), y: start.y - length * sin(slant))
        mask.startPoint = CGPoint(x: start.x / max(size.width, 1), y: start.y / max(size.height, 1))
        mask.endPoint = CGPoint(x: end.x / max(size.width, 1), y: end.y / max(size.height, 1))
        shape.mask = mask
        return (mask, length)
    }

    private static func quietly(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }
}

extension InkColour {
    public var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
}

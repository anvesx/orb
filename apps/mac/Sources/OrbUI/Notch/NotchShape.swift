import SwiftUI

/// The notch's outline: the top edge on the screen's edge, the top corners flaring out in concave shoulders, the
/// bottom corners round. The body is `rect` less a shoulder on each side.
public struct NotchShape: Shape {
    public var bottom: CGFloat
    public var shoulder: CGFloat

    public init(bottom: CGFloat, shoulder: CGFloat) {
        self.bottom = bottom
        self.shoulder = shoulder
    }

    public var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(bottom, shoulder) }
        set { (bottom, shoulder) = (newValue.first, newValue.second) }
    }

    public func path(in rect: CGRect) -> Path {
        let s = min(shoulder, rect.width / 4), w = rect.width, h = rect.height
        let r = min(bottom, (w - 2 * s) / 2, h - s)
        var p = Path()
        p.move(to: CGPoint(x: 0, y: 0))
        p.addQuadCurve(to: CGPoint(x: s, y: s), control: CGPoint(x: s, y: 0))
        p.addLine(to: CGPoint(x: s, y: h - r))
        p.addQuadCurve(to: CGPoint(x: s + r, y: h), control: CGPoint(x: s, y: h))
        p.addLine(to: CGPoint(x: w - s - r, y: h))
        p.addQuadCurve(to: CGPoint(x: w - s, y: h - r), control: CGPoint(x: w - s, y: h))
        p.addLine(to: CGPoint(x: w - s, y: s))
        p.addQuadCurve(to: CGPoint(x: w, y: 0), control: CGPoint(x: w - s, y: 0))
        p.closeSubpath()
        return p
    }
}

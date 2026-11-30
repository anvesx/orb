import CoreGraphics
import Foundation

/// A pen stroke as a filled, variable-width outline around its centreline (drawing-engine.md section 5.2).
public enum Stroke {
    /// How pressure lands and lifts. A ramp is `min(share × length, sizes × pen size)` long.
    public struct Profile: Equatable, Sendable {
        public var landing: CGFloat
        public var lifting: CGFloat
        public var startShare: CGFloat
        public var startSizes: CGFloat
        public var endShare: CGFloat
        public var endSizes: CGFloat
        public var swell: CGFloat

        public static let pen = Profile(landing: 0.35, lifting: 0.25, startShare: 0.2, startSizes: 4,
                                        endShare: 0.35, endSizes: 7, swell: 0.06)
        public static let felt = Profile(landing: 0.35, lifting: 0.25, startShare: 0.12, startSizes: 2.5,
                                         endShare: 0.2, endSizes: 4, swell: 0.06)
    }

    /// The full width at each point: pressure eases out from `landing`, eases in to `lifting`, with a faint swell.
    public static func widths(_ points: [CGPoint], size: CGFloat, profile: Profile) -> [CGFloat] {
        let s = arcLengths(points)
        return s.map { width(at: $0, total: s.last ?? 0, size: size, profile: profile) }
    }

    /// The filled outline of the first `upTo` of the stroke's length; widths follow the whole stroke, so a stroke
    /// part way drawn has a full-width tip, as a pen still on the page does.
    public static func outline(_ points: [CGPoint], size: CGFloat, profile: Profile, upTo fraction: CGFloat = 1)
        -> CGPath {
        let (p, s) = distinct(points)
        guard let total = s.last, fraction > 0, !p.isEmpty else { return CGMutablePath() }
        let cut = min(fraction, 1) * total
        var kept = p.indices.filter { s[$0] < cut || $0 == 0 }.map { p[$0] }
        var lengths = kept.indices.map { s[$0] }
        if cut > (lengths.last ?? 0) {
            kept.append(Centreline.point(at: cut, p, s))
            lengths.append(cut)
        }
        let w = lengths.map { width(at: $0, total: total, size: size, profile: profile) }
        return smoothed(polygon(kept, w))
    }

    static func width(at s: CGFloat, total: CGFloat, size: CGFloat, profile: Profile) -> CGFloat {
        let startRamp = min(profile.startShare * total, profile.startSizes * size)
        let endRamp = min(profile.endShare * total, profile.endSizes * size)
        var pressure: CGFloat = 1
        if startRamp > 0, s < startRamp {
            let t = s / startRamp
            pressure = min(pressure, profile.landing + (1 - profile.landing) * (1 - (1 - t) * (1 - t)))
        }
        if endRamp > 0, s > total - endRamp {
            let t = (s - (total - endRamp)) / endRamp
            pressure = min(pressure, 1 - (1 - profile.lifting) * t * t * t)
        }
        let swell = 1 - profile.swell + profile.swell * sin(s / 7)
        return size * pressure * swell
    }

    private static func distinct(_ points: [CGPoint]) -> ([CGPoint], [CGFloat]) {
        var kept: [CGPoint] = []
        for p in points where kept.last.map({ (p - $0).length > 1e-6 }) ?? true { kept.append(p) }
        return (kept, arcLengths(kept))
    }

    /// Left side forward, end cap, right side backward, start cap. A turn sharper than 90° gets a fan on its outer
    /// side, so corners stay round rather than mitred.
    private static func polygon(_ p: [CGPoint], _ w: [CGFloat]) -> [CGPoint] {
        let n = p.count
        if n == 1 { return fan(around: p[0], from: CGPoint(x: 1, y: 0), turning: 2 * .pi, radius: w[0] / 2, count: 12) }
        var left: [CGPoint] = [], right: [CGPoint] = []
        for i in 0..<n {
            let half = w[i] / 2
            let incoming = (p[i] - p[max(i - 1, 0)]).unit, outgoing = (p[min(i + 1, n - 1)] - p[i]).unit
            var tangent = (incoming + outgoing).unit
            if tangent == .zero { tangent = i == 0 ? outgoing : incoming }
            let normal = tangent.perpendicular
            if i > 0, i < n - 1, incoming.dot(outgoing) < 0 {
                let turn = atan2(incoming.cross(outgoing), incoming.dot(outgoing))
                if turn > 0 {
                    left.append(p[i] + normal * half)
                    right += fan(around: p[i], from: incoming.perpendicular * -1, turning: turn, radius: half, count: 6)
                } else {
                    left += fan(around: p[i], from: incoming.perpendicular, turning: turn, radius: half, count: 6)
                    right.append(p[i] - normal * half)
                }
            } else {
                left.append(p[i] + normal * half)
                right.append(p[i] - normal * half)
            }
        }
        let endNormal = (p[n - 1] - p[n - 2]).unit.perpendicular
        let startNormal = (p[1] - p[0]).unit.perpendicular
        let endCap = fan(around: p[n - 1], from: endNormal, turning: -.pi, radius: w[n - 1] / 2, count: 8)
        let startCap = fan(around: p[0], from: startNormal * -1, turning: -.pi, radius: w[0] / 2, count: 8)
        return left + endCap.dropFirst().dropLast() + right.reversed() + startCap.dropFirst().dropLast()
    }

    private static func fan(around c: CGPoint, from direction: CGPoint, turning angle: CGFloat, radius: CGFloat,
                            count: Int) -> [CGPoint] {
        (0..<count).map { k in c + direction.rotated(by: angle * CGFloat(k) / CGFloat(count - 1)) * radius }
    }

    /// Quadratic curves through the midpoints of consecutive points, so the outline has no facets.
    private static func smoothed(_ q: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        let m = q.count
        guard m > 2 else { return path }
        path.move(to: (q[m - 1] + q[0]) * 0.5)
        for i in 0..<m { path.addQuadCurve(to: (q[i] + q[(i + 1) % m]) * 0.5, control: q[i]) }
        path.closeSubpath()
        return path
    }
}

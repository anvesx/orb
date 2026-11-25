import CoreGraphics

extension CGPoint {
    static func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
    static func * (a: CGPoint, k: CGFloat) -> CGPoint { CGPoint(x: a.x * k, y: a.y * k) }

    var length: CGFloat { hypot(x, y) }
    var unit: CGPoint { let l = length; return l > 0 ? CGPoint(x: x / l, y: y / l) : .zero }
    /// The left normal.
    var perpendicular: CGPoint { CGPoint(x: -y, y: x) }

    func dot(_ b: CGPoint) -> CGFloat { x * b.x + y * b.y }
    func cross(_ b: CGPoint) -> CGFloat { x * b.y - y * b.x }
    func rotated(by angle: CGFloat) -> CGPoint {
        let (c, s) = (cos(angle), sin(angle))
        return CGPoint(x: x * c - y * s, y: x * s + y * c)
    }
}

/// Cumulative arc length at each point.
func arcLengths(_ points: [CGPoint]) -> [CGFloat] {
    var total: CGFloat = 0
    return points.indices.map { i in
        if i > 0 { total += (points[i] - points[i - 1]).length }
        return total
    }
}

extension Seeded {
    mutating func between(_ low: CGFloat, _ high: CGFloat) -> CGFloat { low + unit() * (high - low) }
    mutating func side() -> CGFloat { unit() < 0.5 ? -1 : 1 }
}

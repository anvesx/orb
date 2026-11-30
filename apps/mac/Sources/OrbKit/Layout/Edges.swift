import CoreGraphics

/// Arrows between placed nodes (drawing-engine.md section 7.3): a curve from centre to centre, cut where it leaves
/// one border and meets the other, stopped short of both. A pair joined both ways bows apart; an arrow round a ring
/// bows outward; an arrow that would cross a third node bends round it.
enum Edges {
    static let shortOfStart: CGFloat = 5
    static let shortOfEnd: CGFloat = 6
    static let pairBend: CGFloat = 0.15
    static let ringBend: CGFloat = 0.12

    static func route(_ edges: [DiagramSpec.Edge], between nodes: [Placed.Node], ring: CGPoint?, scale s: CGFloat)
        -> [Placed.Edge] {
        let byID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        let ids = Set(edges.map(\.id))
        return edges.compactMap { edge in
            guard let a = byID[edge.from], let b = byID[edge.to] else { return nil }
            var base: CGFloat = ids.contains("\(edge.to)>\(edge.from)") ? pairBend : 0
            if let ring, base == 0 {
                let (p, q) = (a.frame.centre, b.frame.centre)
                let outward = (p + q) * 0.5 - ring
                base = ringBend * ((q - p).perpendicular.dot(outward) >= 0 ? 1 : -1)
            }
            let others = nodes.filter { $0.id != a.id && $0.id != b.id }.map { $0.frame.insetBy(dx: -3 * s, dy: -3 * s) }
            var bends: [CGFloat] = [base]
            for k in 1...5 {
                let step = 0.1 * CGFloat(k)
                bends += [base + step, base - step].filter { abs($0) <= 0.5 + 1e-6 }
            }
            let shafts = bends.lazy.map { shaft(from: a, to: b, bend: $0) }
            let clear = shafts.first { line in !line.contains { p in others.contains { $0.contains(p) } } }
            return Placed.Edge(from: edge.from, to: edge.to, shaft: clear ?? shaft(from: a, to: b, bend: base), label: nil)
        }
    }

    /// The quadratic from `a`'s centre to `b`'s through a midpoint `bend` × length to the left, as the part outside
    /// both outlines, trimmed at both ends, about every 2 pt.
    static func shaft(from a: Placed.Node, to b: Placed.Node, bend: CGFloat) -> [CGPoint] {
        let (p, q) = (a.frame.centre, b.frame.centre)
        let middle = (p + q) * 0.5 + (q - p).perpendicular * bend
        let control = middle * 2 - (p + q) * 0.5
        func at(_ t: CGFloat) -> CGPoint { p * ((1 - t) * (1 - t)) + control * (2 * (1 - t) * t) + q * (t * t) }
        let (from, to) = (a.outline, b.outline)
        let exit = edge(0, 1) { !from.contains(at($0)) }
        let entry = edge(1, 0) { !to.contains(at($0)) }
        guard exit < entry else { return [] }
        let samples = max(8, Int((q - p).length))
        let dense = (0...samples).map { at(exit + (entry - exit) * CGFloat($0) / CGFloat(samples)) }
        let s = arcLengths(dense)
        let total = s.last ?? 0
        guard total > shortOfStart + shortOfEnd + 2 else { return [] }
        let count = max(2, Int(((total - shortOfStart - shortOfEnd) / Centreline.spacing).rounded(.up)))
        return (0...count).map { k in
            Centreline.point(at: shortOfStart + (total - shortOfStart - shortOfEnd) * CGFloat(k) / CGFloat(count), dense, s)
        }
    }

    /// The first parameter from `start` towards `end` where `outside` holds, refined by bisection.
    private static func edge(_ start: CGFloat, _ end: CGFloat, _ outside: (CGFloat) -> Bool) -> CGFloat {
        let steps = 200
        var previous = start
        for k in 1...steps {
            let t = start + (end - start) * CGFloat(k) / CGFloat(steps)
            if outside(t) {
                var (inside, out) = (previous, t)
                for _ in 0..<20 {
                    let mid = (inside + out) / 2
                    if outside(mid) { out = mid } else { inside = mid }
                }
                return out
            }
            previous = t
        }
        return end
    }
}

import CoreGraphics

/// Where an arrow's label goes (drawing-engine.md section 7.4): beside the arrow's middle, 8 pt off it, above a
/// level arrow and right of an upright one; else the nearest of rings of candidates round that spot (vertical moves
/// cost 1.5×) that touches no node, no other label and no arrow, and stays in the room.
enum Labels {
    static let offset: CGFloat = 8
    static let rings: [CGFloat] = [10, 20, 32]

    static func place(_ placed: inout Placed, measure: DiagramLayout.Measure) {
        let s = placed.scale
        let style = Lettering(size: Lettering.detail.size * s)
        let wrap = 120 * s
        let room = placed.bounds.union(placed.frame)
        let nodes = placed.nodes.map(\.frame)
        let arrows = placed.edges.map(\.shaft)
        var taken: [CGRect] = []
        for (i, edge) in placed.spec.edges.enumerated() where !edge.label.isEmpty && i < placed.edges.count {
            let shaft = placed.edges[i].shaft
            guard shaft.count > 1 else { continue }
            let size = measure(edge.label, style, wrap)
            let s = arcLengths(shaft)
            let middle = Centreline.point(at: (s.last ?? 0) / 2, shaft, s)
            let tangent = (Centreline.point(at: (s.last ?? 0) / 2 + 2, shaft, s) - middle).unit
            var normal = tangent.perpendicular
            if abs(normal.y) > 0.35 ? normal.y < 0 : normal.x < 0 { normal = normal * -1 }
            func spot(_ side: CGFloat) -> CGPoint {
                let reach = abs(normal.x) * size.width / 2 + abs(normal.y) * size.height / 2
                return middle + normal * (side * (offset * placed.scale + reach))
            }
            var candidates: [(centre: CGPoint, cost: CGFloat)] = []
            for (side, penalty) in [(CGFloat(1), CGFloat(0)), (-1, 6)] {
                let base = spot(side)
                candidates.append((base, penalty))
                for r in rings {
                    for k in 0..<8 {
                        let angle = CGFloat(k) * .pi / 4
                        let d = CGPoint(x: cos(angle), y: sin(angle)) * (r * placed.scale)
                        candidates.append((base + d, penalty + hypot(d.x, 1.5 * d.y)))
                    }
                }
            }
            candidates.sort { $0.cost < $1.cost }
            func frame(_ c: CGPoint) -> CGRect {
                CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height)
            }
            func fits(_ r: CGRect) -> Bool {
                let near = r.insetBy(dx: -2, dy: -2)
                return room.contains(r) && !nodes.contains { $0.intersects(near) } && !taken.contains { $0.intersects(near) }
                    && !arrows.contains { $0.contains(where: near.contains) }
            }
            let chosen = candidates.lazy.map { frame($0.centre) }.first(where: fits) ?? frame(candidates[0].centre)
            taken.append(chosen)
            placed.edges[i].label = Placed.Words(text: edge.label, style: style, frame: chosen, wrap: wrap)
        }
    }
}

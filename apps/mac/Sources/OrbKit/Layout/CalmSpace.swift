import CoreGraphics

/// Where a card goes on the screen (drawing-engine.md section 7.1): the calmest place of its size, near what it is
/// about, clear of what it must not cover. The paper is opaque, so this only decides what the card hides.
public enum CalmSpace {
    /// Mean busyness under which a place counts as calm.
    public static let calmEnough: CGFloat = 0.35
    /// How hard the topic pulls, per screen diagonal of distance.
    public static let pull: CGFloat = 0.15
    /// Sizes tried, largest first, before settling for the least busy place at full size.
    public static let scales: [CGFloat] = [1, 0.85, 0.7]

    /// A rect of `size` (or of a smaller scale of it) on the tile grid that overlaps nothing in `avoid` (live
    /// marks, orb's windows, the pointer's circle, the menu bar, the Dock), costing its mean busyness plus `pull`
    /// times its distance from `near`. Nil when it fits nowhere at any scale.
    public static func find(_ size: CGSize, in grid: BusyGrid, avoid: [CGRect] = [], near: CGPoint? = nil) -> CGRect? {
        let sums = SummedArea(grid)
        let diagonal = hypot(grid.bounds.width, grid.bounds.height)
        func best(at scale: CGFloat) -> (calm: CGRect?, any: CGRect?) {
            let w = size.width * scale, h = size.height * scale
            let (cw, ch) = (Int((w / grid.tile).rounded(.up)), Int((h / grid.tile).rounded(.up)))
            guard cw <= grid.columns, ch <= grid.rows else { return (nil, nil) }
            var calm: (rect: CGRect, cost: CGFloat)?, any: (rect: CGRect, cost: CGFloat)?
            for r in 0...(grid.rows - ch) {
                for c in 0...(grid.columns - cw) {
                    let span = CGRect(x: grid.origin.x + CGFloat(c) * grid.tile, y: grid.origin.y + CGFloat(r) * grid.tile,
                                      width: CGFloat(cw) * grid.tile, height: CGFloat(ch) * grid.tile)
                    let rect = CGRect(x: span.midX - w / 2, y: span.midY - h / 2, width: w, height: h)
                    if avoid.contains(where: { $0.intersects(rect) }) { continue }
                    let busy = sums.mean(columns: c..<(c + cw), rows: r..<(r + ch))
                    let away = near.map { hypot(rect.midX - $0.x, rect.midY - $0.y) / diagonal } ?? 0
                    let cost = busy + pull * away
                    if any.map({ cost < $0.cost }) ?? true { any = (rect, cost) }
                    if busy <= calmEnough, calm.map({ cost < $0.cost }) ?? true { calm = (rect, cost) }
                }
            }
            return (calm?.rect, any?.rect)
        }
        var leastBusy: CGRect?
        for scale in scales {
            let place = best(at: scale)
            if let calm = place.calm { return calm }
            leastBusy = leastBusy ?? place.any
        }
        return leastBusy
    }
}

/// Sums of busyness over any block of tiles in constant time.
private struct SummedArea {
    let columns: Int
    var table: [CGFloat]

    init(_ grid: BusyGrid) {
        columns = grid.columns
        table = [CGFloat](repeating: 0, count: (grid.columns + 1) * (grid.rows + 1))
        for r in 0..<grid.rows {
            for c in 0..<grid.columns {
                table[(r + 1) * (columns + 1) + c + 1] = grid[c, r] + table[r * (columns + 1) + c + 1]
                    + table[(r + 1) * (columns + 1) + c] - table[r * (columns + 1) + c]
            }
        }
    }

    func mean(columns cs: Range<Int>, rows rs: Range<Int>) -> CGFloat {
        let w = columns + 1
        let sum = table[rs.upperBound * w + cs.upperBound] - table[rs.lowerBound * w + cs.upperBound]
            - table[rs.upperBound * w + cs.lowerBound] + table[rs.lowerBound * w + cs.lowerBound]
        return sum / CGFloat(cs.count * rs.count)
    }
}

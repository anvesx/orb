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
    /// A card keeps this far from the screen's edges, and further from the top, where the menu bar is.
    public static let margin: CGFloat = 24
    public static let menuBar: CGFloat = 40

    /// The part of a display a card may use: its frame less the margins and the menu bar (y is up).
    public static func inner(_ display: CGRect) -> CGRect {
        CGRect(x: display.minX + margin, y: display.minY + margin, width: display.width - 2 * margin,
               height: display.height - margin - max(margin, menuBar))
    }

    /// A rect of `size` (or of a smaller scale of it) on the tile grid that overlaps nothing in `avoid` (live
    /// marks, orb's windows, the pointer's circle, the menu bar, the Dock), costing its mean busyness plus `pull`
    /// times its distance from `near`. Nil when it fits nowhere at any scale.
    public static func find(_ size: CGSize, in grid: BusyGrid, avoid: [CGRect] = [], near: CGPoint? = nil) -> CGRect? {
        let sums = SummedArea(grid)
        let diagonal = hypot(grid.bounds.width, grid.bounds.height)
        let room = inner(grid.bounds).insetBy(dx: -0.5, dy: -0.5)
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
                    if !room.contains(rect) || avoid.contains(where: { $0.intersects(rect) }) { continue }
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

/// The screen as a card's placement sees it: how busy each tile is, and what the paper must not cover.
public struct ScreenRoom: Equatable, Sendable {
    public var displayID: UInt32
    public var frameID: UInt64
    /// Over the display's frame, in global points.
    public var grid: BusyGrid
    /// orb's windows, the menu bar, the Dock.
    public var avoid: [CGRect]
    public var pointer: CGPoint

    public init(displayID: UInt32, frameID: UInt64, grid: BusyGrid, avoid: [CGRect], pointer: CGPoint) {
        (self.displayID, self.frameID, self.grid, self.avoid, self.pointer) = (displayID, frameID, grid, avoid, pointer)
    }
}

extension CalmSpace {
    /// Around the pointer, a circle this wide stays clear.
    public static let pointerClear: CGFloat = 120

    public struct Placement: Equatable, Sendable {
        public var paper: CGRect
        public var busyness: CGFloat
        public var scale: CGFloat
        /// No calm place was free: the least busy one, or the middle of the screen.
        public var fallback: Bool
    }

    /// The paper before the spec is known (section 7.1): 360 × 240 for 3 beats, 60 more on the long side per beat.
    public static func paper(beats: Int) -> CGSize {
        CGSize(width: 360 + 60 * CGFloat(max(beats - 3, 0)), height: 240)
    }

    /// The paper of a card of `size` on `display`: a normal one as above, a large one two thirds of the room a card
    /// may use, a full one all of it.
    public static func paper(beats: Int, size: Card.Size, on display: CGRect) -> CGSize {
        let normal = paper(beats: beats), room = inner(display).size
        switch size {
        case .normal: return normal
        case .large: return CGSize(width: max(normal.width, room.width * 2 / 3), height: max(normal.height, room.height * 2 / 3))
        case .full: return room
        }
    }

    /// Where a card of `beats` goes in `room`, clear of `marks` and the pointer, near `topic` (else the pointer). A
    /// full card takes the whole room a card may use: it is what the person asked to see.
    public static func place(beats: Int, size cardSize: Card.Size = .normal, in room: ScreenRoom, marks: [CGRect] = [],
                             topic: CGPoint? = nil) -> Placement {
        if cardSize == .full {
            let paper = inner(room.grid.bounds)
            return Placement(paper: paper, busyness: room.grid.busyness(of: paper), scale: 1, fallback: false)
        }
        let size = paper(beats: beats, size: cardSize, on: room.grid.bounds)
        let pointer = CGRect(x: room.pointer.x - pointerClear / 2, y: room.pointer.y - pointerClear / 2,
                             width: pointerClear, height: pointerClear)
        let bounds = room.grid.bounds
        guard let rect = find(size, in: room.grid, avoid: room.avoid + marks + [pointer], near: topic ?? room.pointer) else {
            let small = CGSize(width: size.width * scales.last!, height: size.height * scales.last!)
            let middle = CGRect(x: bounds.midX - small.width / 2, y: bounds.midY - small.height / 2, width: small.width,
                                height: small.height)
            return Placement(paper: middle, busyness: room.grid.busyness(of: middle), scale: scales.last!, fallback: true)
        }
        let busy = room.grid.busyness(of: rect)
        return Placement(paper: rect, busyness: busy, scale: rect.width / size.width, fallback: busy > calmEnough)
    }
}

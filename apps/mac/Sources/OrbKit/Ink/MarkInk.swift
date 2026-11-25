import CoreGraphics

/// The ink for a mark over the screen (drawing-engine.md section 4.2), seeded by the mark's id so it redraws the same.
public enum MarkInk {
    /// `rects` are the target's lines in reading order, y up.
    public static func plan(_ mark: Mark, around rects: [CGRect], id: PartID, ink: InkColour, ground: Ground)
        -> InkPlan {
        var rng = Seeded(Seeds.of(id))
        let all = rects.reduce(CGRect.null) { $0.union($1) }
        func pen(_ centreline: [CGPoint]) -> InkPiece {
            InkPiece(part: id, outline: Stroke.outline(centreline, size: Brush.pen.size!, profile: .pen),
                     centreline: centreline, brush: .pen, colour: ink, layer: .ink,
                     reveal: .pen(length: arcLengths(centreline).last ?? 0), glow: .mark)
        }
        let pieces: [InkPiece] = switch mark {
        case .underline:
            rects.map { r in
                pen(Centreline.line(from: CGPoint(x: r.minX - 2, y: r.minY - 2),
                                    to: CGPoint(x: r.maxX + 2, y: r.minY - 2), side: -1, &rng))
            }
        case .box: [pen(Centreline.box(around: all.insetBy(dx: -6, dy: -4), &rng))]
        case .circle: [pen(Centreline.loop(around: all, &rng))]
        case .marker:
            rects.flatMap { r in
                [band(over: r, share: 0.9, lift: 1, id: id, ground: ground),
                 band(over: r, share: 0.7, lift: -1, id: id, ground: ground)]
            }
        }
        return InkPlan(pieces: pieces)
    }

    /// A flat-ended highlighter band whose top rises 1 pt and bottom sags 2 pt at the middle. Two of them, offset,
    /// make the edges look dragged; each is light enough that where they overlap the ink is the brush's alpha, so
    /// the words under it stay readable.
    static func band(over line: CGRect, share: CGFloat, lift: CGFloat, id: PartID, ground: Ground) -> InkPiece {
        let height = Brush.highlighterHeight(forLine: line.height) * share
        let (left, right, middle) = (line.minX - 3, line.maxX + 3, line.midY + lift)
        let centreline = Centreline.densified([CGPoint(x: left, y: middle), CGPoint(x: right, y: middle)])
        func edge(_ offset: CGFloat, _ hump: CGFloat) -> [CGPoint] {
            centreline.map { p in
                CGPoint(x: p.x, y: p.y + offset + hump * sin(.pi * (p.x - left) / (right - left)))
            }
        }
        let outline = CGMutablePath()
        outline.addLines(between: edge(height / 2, 1) + edge(-height / 2, -2).reversed())
        outline.closeSubpath()
        return InkPiece(part: id, outline: outline, centreline: centreline, brush: .highlighter,
                        colour: .highlighter(on: ground).halved, layer: .under, reveal: .wipe(width: right - left), glow: nil)
    }
}

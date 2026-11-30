import CoreGraphics

/// The ink for a card (drawing-engine.md section 4.5): the paper and title, then each beat's parts in order, every
/// piece keyed `card/part` ("c1/title", "c1/cache", "c1/cache>db") so a beat reveals its own. Node outlines and
/// arrows are felt pen, tones are the outline's colour and a wash under it, words are handwriting.
public enum CardInk {
    public struct Palette: Equatable, Sendable {
        public var ink: InkColour
        public var paper: InkColour
        public var accent: InkColour
        public var good: InkColour
        public var warn: InkColour

        public init(ink: InkColour, paper: InkColour, accent: InkColour, good: InkColour, warn: InkColour) {
            (self.ink, self.paper, self.accent, self.good, self.warn) = (ink, paper, accent, good, warn)
        }

        public static let standard = Palette(ink: InkColour(hex: 0x1E2330), paper: InkColour(hex: 0xFCFAF5),
                                             accent: InkColour(hex: 0xE0592A), good: InkColour(hex: 0x2E9A5A),
                                             warn: InkColour(hex: 0xC93C3C))

        /// The standard palette with the accent's paper shade.
        public static func with(_ accent: Accent) -> Palette {
            var p = standard
            p.accent = InkColour(hex: accent.onPaper)
            return p
        }

        func colour(_ tone: DiagramSpec.Tone) -> InkColour {
            switch tone {
            case .plain: ink
            case .accent: accent
            case .good: good
            case .warn: warn
            }
        }
    }

    public static let paperRadius: CGFloat = 14

    public static func plan(_ card: CardLayout, card id: String, palette: Palette = .standard) -> InkPlan {
        let diagram = card.diagram
        let nodes = Dictionary(uniqueKeysWithValues: diagram.nodes.map { ($0.id, $0) })
        let edges = Dictionary(uniqueKeysWithValues: diagram.edges.map { ($0.id, $0) })
        var pieces = paper(card.paper, title: card.title, id: id, palette: palette)
        var drawn = Set<String>()
        let order = diagram.spec.beats.flatMap(\.reveals) + diagram.spec.parts
        for part in order where drawn.insert(part).inserted {
            if let node = nodes[part] { pieces += self.node(node, id: "\(id)/\(part)", palette: palette) }
            if let edge = edges[part] { pieces += arrow(edge, id: "\(id)/\(part)", scale: diagram.scale, palette: palette) }
        }
        return InkPlan(pieces: pieces)
    }

    // MARK: - Paper and title

    /// The paper and title alone: what goes down the moment `explain` arrives, before the diagram is known.
    public static func pending(_ title: String, paper: CGRect, card id: String, palette: Palette = .standard) -> InkPlan {
        let words = DiagramLayout.title(title, on: paper, measure: { Text.measure($0, $1, maxWidth: $2) })
        return InkPlan(pieces: self.paper(paper, title: words, id: id, palette: palette))
    }

    static func paper(_ rect: CGRect, title: Placed.Words, id: String, palette: Palette) -> [InkPiece] {
        let part = "\(id)/title"
        var rng = Seeded(Seeds.of(id, "title"))
        let sheet = CGPath(roundedRect: rect, cornerWidth: paperRadius, cornerHeight: paperRadius, transform: nil)
        let paper = palette.paper  // opaque: calm space chose what it hides, and a dark page's text showed through 0.96
        var rim = palette.ink
        rim.alpha = 0.14
        let edge = sheet.copy(strokingWithWidth: 1, lineCap: .round, lineJoin: .round, miterLimit: 4)
        let t = title.frame
        let underline = Centreline.line(from: CGPoint(x: t.minX - 2, y: t.minY + 1),
                                        to: CGPoint(x: min(t.maxX + 8, rect.maxX - paperRadius), y: t.minY + 1),
                                        overshoot: 3, side: -1, &rng)
        return [
            InkPiece(part: part, outline: sheet, centreline: [], brush: .paper, colour: paper, layer: .under,
                     reveal: .fade, glow: nil),
            InkPiece(part: part, outline: edge, centreline: [], brush: .paper, colour: rim, layer: .under,
                     reveal: .fade, glow: nil),
        ] + words(title, id: part, colour: palette.ink, centred: false) + [felt(underline, part, palette.accent)]
    }

    // MARK: - Nodes

    static func node(_ node: Placed.Node, id: PartID, palette: Palette) -> [InkPiece] {
        var rng = Seeded(Seeds.of(id, "outline"))
        let colour = palette.colour(node.tone)
        let outline = outlines(node.shape, node.frame, &rng).map { felt($0, id, colour) }
        var pieces = outline
        if node.tone != .plain {
            var washRng = Seeded(Seeds.of(id, "wash"))
            pieces += wash(node.shape, node.frame, colour, id: id, &washRng)
        }
        pieces += words(node.label, id: id, colour: palette.ink, centred: true)
        if let detail = node.detail {
            var soft = palette.ink
            soft.alpha = 0.72
            pieces += words(detail, id: id, colour: soft, centred: true)
        }
        return pieces
    }

    /// The pen's paths for a shape: one loop that runs on past its start, plus a drum's lid and a note's fold.
    static func outlines(_ shape: DiagramSpec.Shape, _ frame: CGRect, _ rng: inout Seeded) -> [[CGPoint]] {
        switch shape {
        case .drum:
            let lid = DiagramSpec.Shape.lid(width: frame.width)
            let top = CGRect(x: frame.minX, y: frame.maxY - 2 * lid, width: frame.width, height: 2 * lid)
            let bottom = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 2 * lid)
            let body = Centreline.densified([CGPoint(x: frame.minX, y: top.midY), CGPoint(x: frame.minX, y: bottom.midY)])
                + arc(in: bottom, from: .pi, to: 2 * .pi)
                + Centreline.densified([CGPoint(x: frame.maxX, y: bottom.midY), CGPoint(x: frame.maxX, y: top.midY)])
            return [hand(perimeter(.ellipse, top), around: top.centre, wobble: 0.6, &rng),
                    hand(body, around: frame.centre, wobble: 1, closed: false, &rng)]
        case .note:
            let fold = DiagramSpec.Shape.fold(frame)
            let corner = [CGPoint(x: frame.maxX - fold, y: frame.maxY), CGPoint(x: frame.maxX - fold, y: frame.maxY - fold),
                          CGPoint(x: frame.maxX, y: frame.maxY - fold)]
            return [hand(perimeter(.note, frame), around: frame.centre, wobble: 1.2, &rng),
                    hand(Centreline.densified(corner), around: frame.centre, wobble: 0.4, closed: false, &rng)]
        default:
            return [hand(perimeter(shape, frame), around: frame.centre, wobble: 1.2, &rng)]
        }
    }

    /// The shape's border as a closed loop about every 2 pt, from its upper left, clockwise.
    static func perimeter(_ shape: DiagramSpec.Shape, _ f: CGRect) -> [CGPoint] {
        let points: [CGPoint]
        switch shape {
        case .drum:
            let lid = DiagramSpec.Shape.lid(width: f.width)
            let top = CGRect(x: f.minX, y: f.maxY - 2 * lid, width: f.width, height: 2 * lid)
            let bottom = CGRect(x: f.minX, y: f.minY, width: f.width, height: 2 * lid)
            points = arc(in: top, from: .pi, to: 0)
                + Centreline.densified([CGPoint(x: f.maxX, y: top.midY), CGPoint(x: f.maxX, y: bottom.midY)])
                + arc(in: bottom, from: 0, to: -.pi)
                + Centreline.densified([CGPoint(x: f.minX, y: bottom.midY), CGPoint(x: f.minX, y: top.midY)])
        case .box:
            points = Centreline.densified([CGPoint(x: f.minX, y: f.maxY), CGPoint(x: f.maxX, y: f.maxY),
                                           CGPoint(x: f.maxX, y: f.minY), CGPoint(x: f.minX, y: f.minY),
                                           CGPoint(x: f.minX, y: f.maxY)])
        case .note:
            let fold = DiagramSpec.Shape.fold(f)
            points = Centreline.densified([CGPoint(x: f.minX, y: f.maxY), CGPoint(x: f.maxX - fold, y: f.maxY),
                                           CGPoint(x: f.maxX, y: f.maxY - fold), CGPoint(x: f.maxX, y: f.minY),
                                           CGPoint(x: f.minX, y: f.minY), CGPoint(x: f.minX, y: f.maxY)])
        case .pill:
            let r = min(f.width, f.height) / 2
            points = Centreline.densified([CGPoint(x: f.minX + r, y: f.maxY), CGPoint(x: f.maxX - r, y: f.maxY)])
                + arc(in: CGRect(x: f.maxX - 2 * r, y: f.minY, width: 2 * r, height: 2 * r), from: .pi / 2, to: -.pi / 2)
                + Centreline.densified([CGPoint(x: f.maxX - r, y: f.minY), CGPoint(x: f.minX + r, y: f.minY)])
                + arc(in: CGRect(x: f.minX, y: f.minY, width: 2 * r, height: 2 * r), from: 3 * .pi / 2, to: .pi / 2)
        case .ellipse:
            points = arc(in: f, from: 0.75 * .pi, to: 0.75 * .pi - 2 * .pi)
        case .diamond:
            points = Centreline.densified([CGPoint(x: f.minX, y: f.midY), CGPoint(x: f.midX, y: f.maxY),
                                           CGPoint(x: f.maxX, y: f.midY), CGPoint(x: f.midX, y: f.minY),
                                           CGPoint(x: f.minX, y: f.midY)])
        }
        return points.count > 1 && (points[0] - points[points.count - 1]).length < 0.5 ? Array(points.dropLast()) : points
    }

    /// Points along the ellipse in `rect` from angle `a` to `b`, about every 2 pt.
    static func arc(in rect: CGRect, from a: CGFloat, to b: CGFloat) -> [CGPoint] {
        let approx = abs(b - a) * (rect.width + rect.height) / 4
        let count = max(8, Int(approx / Centreline.spacing))
        return (0...count).map { k in
            let angle = a + (b - a) * CGFloat(k) / CGFloat(count)
            return CGPoint(x: rect.midX + rect.width / 2 * cos(angle), y: rect.midY + rect.height / 2 * sin(angle))
        }
    }

    /// A path as a hand draws it: bent by a slow, smooth sway (so straight sides bow and corners stay corners),
    /// a closed one drifting outward so it ends just outside its start and runs on past it a little.
    static func hand(_ points: [CGPoint], around centre: CGPoint, wobble: CGFloat, closed: Bool = true,
                     _ rng: inout Seeded) -> [CGPoint] {
        guard points.count > 1 else { return points }
        let (fx, fy) = (rng.between(0.025, 0.05), rng.between(0.025, 0.05))
        let (px, py) = (rng.between(0, 2 * .pi), rng.between(0, 2 * .pi))
        let amount = wobble * rng.between(0.7, 1.1)
        func sway(_ p: CGPoint, drift: CGFloat) -> CGPoint {
            let out = (p - centre).unit * drift
            return p + CGPoint(x: amount * sin(p.y * fx + px), y: amount * sin(p.x * fy + py)) + out
        }
        let n = CGFloat(points.count)
        var drawn = points.enumerated().map { i, p in sway(p, drift: closed ? 1.4 * CGFloat(i) / n : 0) }
        if closed {
            let run = min(10, arcLengths(points).last! * 0.04)
            let s = arcLengths(points)
            drawn += points.indices.filter { s[$0] > 0 && s[$0] <= run }.map { sway(points[$0], drift: 1.4 + 0.3 * s[$0] / run) }
        }
        return drawn
    }

    /// Two glazes of the tone, the shape redrawn looser, the second shifted and turned a little, over a pooled rim.
    static func wash(_ shape: DiagramSpec.Shape, _ frame: CGRect, _ colour: InkColour, id: PartID,
                     _ rng: inout Seeded) -> [InkPiece] {
        let loop = hand(perimeter(shape, frame), around: frame.centre, wobble: 0.6, closed: false, &rng)
        let fill = CGMutablePath()
        fill.addLines(between: loop)
        fill.closeSubpath()
        var turn = CGAffineTransform(translationX: frame.midX + 1, y: frame.midY - 1)
            .rotated(by: 1.5 * .pi / 180).translatedBy(x: -frame.midX, y: -frame.midY)
        let second = fill.copy(using: &turn) ?? fill
        let rim = Stroke.outline(loop + [loop[0]], size: 1.2, profile: .felt)
        func glaze(_ path: CGPath, _ alpha: CGFloat) -> InkPiece {
            var c = colour
            c.alpha = alpha
            return InkPiece(part: id, outline: path, centreline: [], brush: .wash, colour: c, layer: .under,
                            reveal: .fade, glow: nil)
        }
        return [glaze(fill, 0.14), glaze(second, 0.08), glaze(rim, 0.3)]
    }

    // MARK: - Arrows and words

    static func arrow(_ edge: Placed.Edge, id: PartID, scale: CGFloat, palette: Palette) -> [InkPiece] {
        guard let tip = edge.shaft.last, edge.shaft.count > 1 else { return [] }
        let s = arcLengths(edge.shaft)
        let back = (Centreline.point(at: max((s.last ?? 0) - 8, 0), edge.shaft, s) - tip).unit
        let length = max(9, 10 * scale)
        let head = Centreline.densified([tip + back.rotated(by: 0.45) * length, tip])
            + Centreline.densified([tip, tip + back.rotated(by: -0.45) * length]).dropFirst()
        var pieces = [felt(edge.shaft, id, palette.ink), felt(head, id, palette.ink)]
        if let label = edge.label { pieces += words(label, id: id, colour: palette.ink, centred: true) }
        return pieces
    }

    static func felt(_ centreline: [CGPoint], _ part: PartID, _ colour: InkColour) -> InkPiece {
        InkPiece(part: part, outline: Stroke.outline(centreline, size: Brush.felt.size!, profile: .felt),
                 centreline: centreline, brush: .felt, colour: colour, layer: .ink,
                 reveal: .pen(length: arcLengths(centreline).last ?? 0), glow: nil)
    }

    /// Each line of a block as its own piece, centred in the block or flush left.
    static func words(_ block: Placed.Words, id: PartID, colour: InkColour, centred: Bool) -> [InkPiece] {
        let lines = Text.lines(block.text, block.style, maxWidth: block.wrap)
        return lines.enumerated().flatMap { i, line -> [InkPiece] in
            let width = Text.measure(line, block.style).width
            let x = centred ? block.frame.midX - width / 2 : block.frame.minX
            let top = CGPoint(x: x, y: block.frame.maxY - CGFloat(i) * block.style.lineHeight)
            return Text.ink(line, block.style, at: top, id: id, colour: colour).pieces
        }
    }
}

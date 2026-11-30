import CoreGraphics

/// The ink for a mark over the screen (drawing-engine.md section 4.2), seeded by the mark's id so it redraws the same.
public enum MarkInk {
    /// `rects` are the target's lines in reading order, y up; `to` is `connect`'s second target. The note is written
    /// beside the mark, clear of its targets, its own ink and `avoiding`, inside `within` (the screen).
    public static func plan(_ mark: Mark, around rects: [CGRect], to: [CGRect] = [], note: String = "", id: PartID,
                            palette: Palette, within: CGRect = .infinite, avoiding: [CGRect] = []) -> InkPlan {
        var rng = Seeded(Seeds.of(id))
        let all = union(rects)
        let screen = within.isInfinite ? all.insetBy(dx: -2000, dy: -2000) : within
        func pen(_ centreline: [CGPoint]) -> InkPiece {
            InkPiece(part: id, outline: Stroke.outline(centreline, size: Brush.pen.size!, profile: .pen),
                     centreline: centreline, brush: .pen, colour: palette.stroke, layer: .ink,
                     reveal: .pen(length: arcLengths(centreline).last ?? 0), glow: .mark)
        }
        func arrow(_ a: CGPoint, _ b: CGPoint, bend: CGFloat, side: CGFloat? = nil) -> [InkPiece] {
            let randomSide = rng.side()
            let arrow = Centreline.arrow(from: a, to: b, bend: bend, side: side ?? randomSide, penSize: Brush.pen.size!)
            return [pen(arrow.shaft), pen(arrow.head)]
        }
        var noteNear: CGRect?
        var words = palette.words
        var pieces: [InkPiece]
        switch mark {
        case .underline:
            pieces = rects.map { r in
                pen(Centreline.line(from: CGPoint(x: r.minX - 2, y: r.minY - 2),
                                    to: CGPoint(x: r.maxX + 2, y: r.minY - 2), side: -1, &rng))
            }
        case .box:
            pieces = [pen(box(around: rects, &rng))]
        case .circle:
            pieces = [pen(Centreline.loop(around: all, &rng))]
        case .marker:
            pieces = rects.flatMap { r in
                [band(over: r, share: 0.9, lift: 1, id: id, colour: palette.highlighter),
                 band(over: r, share: 0.7, lift: -1, id: id, colour: palette.highlighter)]
            }
        case .strike:
            pieces = rects.map { r in
                let y = r.minY + r.height * 0.42
                return pen(Centreline.line(from: CGPoint(x: r.minX - 3, y: y), to: CGPoint(x: r.maxX + 3, y: y),
                                           overshoot: 2, bow: 0.4, &rng))
            }
        case .connect where !to.isEmpty:
            let (a, b, outward) = link(all, union(to))
            let start = a + CGPoint(x: rng.next(1.5), y: rng.next(1.5))
            let normal = (b - start).unit.perpendicular
            let margin = min(all.minX, union(to).minX) - 18
            let clear = outward.x < 0 ? ((start.x + b.x) / 2 - margin) / max(abs(normal.x), 0.3) : 0
            let bend = max(0.18, min(0.6, clear / max((b - start).length, 1))) * rng.between(0.9, 1.1)
            pieces = arrow(start, b, bend: bend, side: normal.dot(outward) > 0 ? 1 : -1)
            let shaft = pieces[0].centreline
            noteNear = CGRect(origin: shaft[shaft.count / 2], size: .zero)
        case .arrow, .connect:
            let start = tail(to: all, within: screen, avoiding: avoiding, &rng)
            pieces = arrow(start, aim(at: all, from: start), bend: 0.12)
            noteNear = CGRect(origin: start, size: .zero)
        case .number:
            let digit = note.isEmpty ? "1" : String(note.prefix(2))
            let first = rects.first ?? all
            let ink = Text.ink(digit, Lettering(size: 16, weight: .bold), at: .zero, id: id, colour: words).pieces
            let glyphs = union(ink.map(\.outline.boundingBoxOfPath))
            let reach = 8 + 12 + glyphs.width / 2
            let x = first.minX - reach - 14 >= screen.minX ? first.minX - reach : first.maxX + reach
            let digitInk = ink.map { $0.moved(by: CGPoint(x: x, y: first.midY) - centre(glyphs)) }
            let digitBounds = union(digitInk.map(\.outline.boundingBoxOfPath))
            let loopWidth = max(4, digitBounds.width - 5)
            let loop = CGRect(x: digitBounds.midX - loopWidth / 2, y: digitBounds.midY - 3, width: loopWidth, height: 6)
            pieces = [pen(Centreline.loop(around: loop, &rng))] + digitInk
            return InkPlan(pieces: pieces)
        case .check, .cross:
            let last = rects.last ?? all
            let side = min(max(last.height * 1.1, 14), 26) * (mark == .check ? 1 : 0.8)
            let cell = CGRect(x: last.maxX + 7, y: last.midY - side / 2, width: side, height: side)
            pieces = mark == .check ? [pen(Centreline.check(in: cell, &rng))] : Centreline.cross(in: cell, &rng).map(pen)
            noteNear = union(pieces.map(\.outline.boundingBoxOfPath))
        case .frame:
            let shape = Centreline.roundedRect(all.insetBy(dx: -8, dy: -3.5), radius: 8)
            let dashes = CGMutablePath()
            for dash in Centreline.dashes(shape, on: 8, off: 5) where dash.count > 1 {
                dashes.addPath(Stroke.outline(dash, size: Brush.pen.size!, profile: .felt))
            }
            pieces = [fill(shape, brush: .wash, colour: palette.stroke.with(alpha: 0.12), id: id),
                      InkPiece(part: id, outline: dashes, centreline: shape, brush: .pen, colour: palette.stroke,
                               layer: .ink, reveal: .pen(length: arcLengths(shape).last ?? 0), glow: .mark)]
        case .spotlight:
            let hole = Centreline.roundedRect(all.insetBy(dx: -10, dy: -10), radius: 12)
            let plate = CGMutablePath()
            plate.addLines(between: [CGPoint(x: screen.minX, y: screen.minY), CGPoint(x: screen.maxX, y: screen.minY),
                                     CGPoint(x: screen.maxX, y: screen.maxY), CGPoint(x: screen.minX, y: screen.maxY)])
            plate.closeSubpath()
            plate.addLines(between: hole)
            plate.closeSubpath()
            pieces = [InkPiece(part: id, outline: plate, centreline: [], brush: .plate,
                               colour: InkColour(hex: 0x000000, alpha: 0.5), layer: .under, reveal: .fade, glow: nil)]
            noteNear = all.insetBy(dx: -10, dy: -10)
            words = Contrast.ink(palette.base, on: palette.luma * plateShade, for: .words)
        }
        guard !note.isEmpty else { return InkPlan(pieces: pieces) }
        let drawn = pieces.filter { $0.layer != .under || $0.brush == .wash }.map(\.outline.boundingBoxOfPath)
        let near = noteNear ?? union(drawn + [all])
        let obstacles = rects + to + avoiding + drawn.map { $0.insetBy(dx: -2, dy: -2) }
        return InkPlan(pieces: pieces + written(note, near: near, clear: obstacles, within: screen, id: id, colour: words))
    }

    /// What the plate's half-alpha black leaves of the luma under it (sRGB halved, in linear light).
    static let plateShade: CGFloat = 0.22

    /// A single short line gets a tight box whose sides fall in the gaps between words and bow away from them; a
    /// block or a picture gets room.
    static func box(around rects: [CGRect], _ rng: inout Seeded) -> [CGPoint] {
        let all = union(rects)
        guard rects.count == 1, all.height < 30 else {
            return Centreline.box(around: all.insetBy(dx: -6, dy: -4), &rng)
        }
        let (across, up) = (min(max(all.height * 0.1, 1.5), 3), max(3, all.height * 0.25))
        return Centreline.box(around: all.insetBy(dx: -across, dy: -up), rounding: min(6, all.height * 0.35), side: 1,
                              &rng)
    }

    /// Where an arrow starts: off to one side of the target, the first side (upper left first, as a hand reaches in)
    /// whose start is on the screen and clear of what is already drawn.
    static func tail(to target: CGRect, within screen: CGRect, avoiding: [CGRect], _ rng: inout Seeded) -> CGPoint {
        let sides: [(CGFloat, CGFloat)] = [(-1, 1), (-1, -1), (-1, 0), (1, 1), (1, -1), (1, 0), (0, 1), (0, -1)]
        let jitter = CGPoint(x: rng.next(8), y: rng.next(8))
        let starts = sides.map { dx, dy in
            CGPoint(x: dx < 0 ? target.minX - 64 : dx > 0 ? target.maxX + 64 : target.midX,
                    y: dy > 0 ? target.maxY + 44 : dy < 0 ? target.minY - 44 : target.midY) + jitter
        }
        let onScreen = starts.filter { screen.insetBy(dx: 12, dy: 12).contains($0) }
        let clear = onScreen.first { start in
            let zone = CGRect(origin: start, size: .zero).insetBy(dx: -20, dy: -20)
            return !avoiding.contains { $0.intersects(zone) } && !zone.intersects(target)
        }
        return clear ?? onScreen.first ?? starts[0]
    }

    /// Where `connect` runs between two targets, and which way it bows. Targets one above the other are joined
    /// from their left ends with the curve out in the margin, so it does not cross the lines between them; targets
    /// side by side are joined end to end with the curve rising over the line.
    static func link(_ a: CGRect, _ b: CGRect) -> (CGPoint, CGPoint, outward: CGPoint) {
        let (from, to) = (centre(a), centre(b))
        guard abs(to.y - from.y) > abs(to.x - from.x), a.height < 30, b.height < 30 else {
            return (aim(at: a, from: to), aim(at: b, from: from), CGPoint(x: 0, y: 1))
        }
        return (CGPoint(x: a.minX - 4, y: a.midY), CGPoint(x: b.minX - 4, y: b.midY + b.height * 0.15),
                CGPoint(x: -1, y: 0))
    }

    /// Where an arrow from `tail` stops: just off the end of a line of text, which sits in the gap between words
    /// (above or below it is the next line's words), or just off the edge of anything taller.
    static func aim(at target: CGRect, from tail: CGPoint) -> CGPoint {
        guard target.height < 30, tail.x < target.minX || tail.x > target.maxX else {
            return edge(of: target.insetBy(dx: -6, dy: -6), toward: tail)
        }
        let y = target.midY + target.height * 0.15
        return CGPoint(x: tail.x < target.minX ? target.minX - 4 : target.maxX + 4, y: y)
    }

    /// The note in ink at the nearest spot around `near` (8 directions, rings further out; vertical moves count
    /// 1.5×) that is on the screen and clear of `clear`; if none is, the one that covers least.
    static func written(_ note: String, near: CGRect, clear: [CGRect], within screen: CGRect, id: PartID,
                        colour: InkColour) -> [InkPiece] {
        let size = Text.measure(note, .note, maxWidth: 220)
        var spots: [(rect: CGRect, cost: CGFloat)] = []
        for gap: CGFloat in [6, 22, 44, 72] {
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (-1, 1), (1, -1), (-1, -1)] as [(CGFloat, CGFloat)] {
                let x = dx > 0 ? near.maxX + gap : dx < 0 ? near.minX - gap - size.width : near.minX
                let y = dy > 0 ? near.maxY + gap : dy < 0 ? near.minY - gap - size.height : near.midY - size.height / 2
                let rect = CGRect(origin: CGPoint(x: x, y: y), size: size)
                let covered = clear.reduce(CGFloat(0)) { sum, r in
                    let overlap = r.intersection(rect)
                    return sum + (overlap.isNull ? 0 : max(overlap.width * overlap.height, 1))
                }
                let away = CGPoint(x: rect.midX - near.midX, y: (rect.midY - near.midY) * 1.5).length
                let off = screen.contains(rect) ? 0 : CGFloat(1e9)
                spots.append((rect, off + (covered > 0 ? 1e6 + covered : 0) + away))
            }
        }
        let spot = spots.min { $0.cost < $1.cost }!.rect
        return Text.ink(note, .note, at: CGPoint(x: spot.minX, y: spot.maxY), maxWidth: 220, id: id, colour: colour)
            .pieces
    }

    /// A flat-ended highlighter band whose top rises 1 pt and bottom sags 2 pt at the middle. Two of them, offset,
    /// make the edges look dragged; each is light enough that where they overlap the ink is the brush's alpha, so
    /// the words under it stay readable.
    static func band(over line: CGRect, share: CGFloat, lift: CGFloat, id: PartID, colour: InkColour) -> InkPiece {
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
                        colour: colour.halved, layer: .under, reveal: .wipe(width: right - left), glow: nil)
    }

    static func fill(_ shape: [CGPoint], brush: Brush, colour: InkColour, id: PartID) -> InkPiece {
        let outline = CGMutablePath()
        outline.addLines(between: shape)
        outline.closeSubpath()
        return InkPiece(part: id, outline: outline, centreline: shape, brush: brush, colour: colour, layer: .under,
                        reveal: .fade, glow: nil)
    }

    /// Where the ray from `rect`'s centre towards `point` leaves it.
    static func edge(of rect: CGRect, toward point: CGPoint) -> CGPoint {
        let c = centre(rect), d = point - c
        let tx = d.x == 0 ? CGFloat.infinity : rect.width / 2 / abs(d.x)
        let ty = d.y == 0 ? CGFloat.infinity : rect.height / 2 / abs(d.y)
        return c + d * min(tx, ty, 1)
    }

    static func union(_ rects: [CGRect]) -> CGRect { rects.reduce(CGRect.null) { $0.union($1) } }
    static func centre(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }
}

extension InkPiece {
    func moved(by offset: CGPoint) -> InkPiece {
        var piece = self
        var shift = CGAffineTransform(translationX: offset.x, y: offset.y)
        piece.outline = outline.copy(using: &shift) ?? outline
        piece.centreline = centreline.map { $0 + offset }
        return piece
    }
}

extension InkColour {
    func with(alpha: CGFloat) -> InkColour {
        var colour = self
        colour.alpha = alpha
        return colour
    }
}

import CoreGraphics
import Foundation

/// The path a pen takes for each shape, in points with y up, sampled about every 2 pt (drawing-engine.md section 5.1).
enum Centreline {
    static let spacing: CGFloat = 2

    struct Arrow: Equatable {
        var shaft: [CGPoint]
        var head: [CGPoint]  // barb, tip, barb
    }

    /// A line as a hand draws it: bowed once, ends a little off along the line, often stopping late. `side` fixes
    /// which way it bows (+1 to the left of a → b), so an underline can sag away from the words instead of into them.
    static func line(from a: CGPoint, to b: CGPoint, overshoot: CGFloat = 4, side: CGFloat? = nil, bow: CGFloat = 1,
                     _ rng: inout Seeded) -> [CGPoint] {
        let d = (b - a).unit
        let start = a + d * rng.next(1)
        let end = b + d * (rng.next(1) + rng.unit() * overshoot)
        return bowed(from: start, to: end, damping: (b - a).length, side: side, bow: bow, &rng)
    }

    /// A sine hump to one side, peaking at the middle. Short segments bow less, so small marks do not look broken.
    /// `damping` is the length the caller asked for, before its ends were jittered.
    static func bowed(from a: CGPoint, to b: CGPoint, damping: CGFloat? = nil, side: CGFloat? = nil, bow: CGFloat = 1,
                      _ rng: inout Seeded) -> [CGPoint] {
        let length = (b - a).length
        let asked = damping ?? length
        let randomSide = rng.side()
        var amount = min(max(length * 0.03, 1.5), 6) * rng.between(0.6, 1) * (side ?? randomSide) * bow
        if asked < 12 { amount = 0 } else if asked < 40 { amount *= 0.5 }
        let normal = (b - a).unit.perpendicular
        let count = max(1, Int((length / spacing).rounded(.up)))
        return (0...count).map { k in
            let t = CGFloat(k) / CGFloat(count)
            return a + (b - a) * t + normal * (amount * sin(.pi * t))
        }
    }

    /// A loop of 1.06 turns from the upper left, wobbling a little, drifting out so its end passes outside its start.
    /// Each loop is a little rounder or flatter and tilted its own way; a wide target gets at most 12 pt of extra
    /// width, so a loop round a long line does not run off into the margins.
    static func loop(around rect: CGRect, _ rng: inout Seeded) -> [CGPoint] {
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        let rx = (rect.width / 2 + min(rect.width / 2 * 0.15, 12) + 8) * rng.between(0.97, 1.04)
        let ry = (rect.height / 2 * 1.15 + 8) * rng.between(0.97, 1.06)
        let tilt = rng.next(0.07) * min(1, 2 * ry / rx)
        let start = rng.between(.pi / 2, .pi)
        let sweep = 1.06 * 2 * CGFloat.pi
        let (phase2, phase3) = (rng.between(0, 2 * .pi), rng.between(0, 2 * .pi))
        let perimeter = CGFloat.pi * (3 * (rx + ry) - sqrt((3 * rx + ry) * (rx + 3 * ry))) * 1.06
        let count = max(28, Int(perimeter / 6))
        return (0...count).map { k in
            let t = CGFloat(k) / CGFloat(count)
            let angle = start + sweep * t
            let wobble = 1 + 0.018 * sin(2 * angle + phase2) + 0.012 * sin(3 * angle + phase3)
            let r = wobble * (1 + 0.02 * t)
            return centre + CGPoint(x: rx * r * cos(angle), y: ry * r * sin(angle)).rotated(by: tilt)
        }
    }

    /// Four bowed edges clockwise from the top left as one path, corners rounded, running on past its start. `side`
    /// +1 bows every edge outward, away from what the box holds.
    static func box(around rect: CGRect, rounding: CGFloat = 2, side: CGFloat? = nil, _ rng: inout Seeded) -> [CGPoint] {
        let corners = [CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY),
                       CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.minX, y: rect.minY)]
        var points: [CGPoint] = []
        for i in 0..<4 {
            let (a, b) = (corners[i], corners[(i + 1) % 4])
            let d = (b - a).unit
            points += bowed(from: a + d * rounding, to: b - d * rounding, side: side, &rng)
            let next = corners[(i + 2) % 4]
            points += corner(at: b, from: b - d * rounding, to: b + (next - b).unit * rounding)
        }
        let top = (corners[1] - corners[0]).unit
        let run = min(6, rect.width * 0.06)
        let from = corners[0] + top * rounding
        let steps = max(1, Int((run / spacing).rounded(.up)))
        points += (0...steps).map { k in from + top * (run * CGFloat(k) / CGFloat(steps)) }
        return points
    }

    /// A curved shaft, then a barb-tip-barb head drawn after it.
    static func arrow(from a: CGPoint, to b: CGPoint, bend: CGFloat = 0.12, side: CGFloat = 1,
                      penSize: CGFloat) -> Arrow {
        let length = (b - a).length
        let middle = (a + b) * 0.5 + (b - a).unit.perpendicular * (bend * length * side)
        let control = middle * 2 - (a + b) * 0.5
        let count = max(2, Int((length / spacing).rounded(.up)))
        let shaft = (0...count).map { k -> CGPoint in
            let t = CGFloat(k) / CGFloat(count)
            return a * ((1 - t) * (1 - t)) + control * (2 * (1 - t) * t) + b * (t * t)
        }
        let back = (control - b).unit
        let headLength = max(10, 3.2 * penSize)
        let barbs = [b + back.rotated(by: 0.45) * headLength, b + back.rotated(by: -0.45) * headLength]
        let head = densified([barbs[0], b]) + densified([b, barbs[1]]).dropFirst()
        return Arrow(shaft: shaft, head: head)
    }

    /// A tick in `rect`: a short stroke down to a valley left of middle, then a long one up to the far corner.
    static func check(in rect: CGRect, _ rng: inout Seeded) -> [CGPoint] {
        let start = CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.45)
        let valley = CGPoint(x: rect.minX + rect.width * 0.35, y: rect.minY)
        let end = CGPoint(x: rect.maxX, y: rect.maxY)
        return bowed(from: start, to: valley, &rng) + bowed(from: valley, to: end, &rng).dropFirst()
    }

    static func cross(in rect: CGRect, _ rng: inout Seeded) -> [[CGPoint]] {
        [bowed(from: CGPoint(x: rect.minX, y: rect.maxY), to: CGPoint(x: rect.maxX, y: rect.minY), &rng),
         bowed(from: CGPoint(x: rect.maxX, y: rect.maxY), to: CGPoint(x: rect.minX, y: rect.minY), &rng)]
    }

    /// `points` cut into runs `on` long with `off` gaps, each run its own stroke.
    static func dashes(_ points: [CGPoint], on: CGFloat, off: CGFloat) -> [[CGPoint]] {
        let s = arcLengths(points)
        guard let total = s.last, total > 0 else { return [] }
        var runs: [[CGPoint]] = []
        var from: CGFloat = 0
        while from < total {
            let to = min(from + on, total)
            runs.append([point(at: from, points, s)] + points.indices.filter { s[$0] > from && s[$0] < to }.map { points[$0] }
                + [point(at: to, points, s)])
            from = to + off
        }
        return runs
    }

    static func point(at distance: CGFloat, _ points: [CGPoint], _ s: [CGFloat]) -> CGPoint {
        guard let i = s.firstIndex(where: { $0 >= distance }) else { return points[points.count - 1] }
        guard i > 0, s[i] > s[i - 1] else { return points[i] }
        let t = (distance - s[i - 1]) / (s[i] - s[i - 1])
        return points[i - 1] + (points[i] - points[i - 1]) * t
    }

    static func densified(_ corners: [CGPoint]) -> [CGPoint] {
        guard let first = corners.first else { return [] }
        var points = [first]
        for (a, b) in zip(corners, corners.dropFirst()) {
            let steps = max(1, Int(((b - a).length / spacing).rounded(.up)))
            points += (1...steps).map { a + (b - a) * (CGFloat($0) / CGFloat(steps)) }
        }
        return points
    }

    /// A rounded rect clockwise from the top left, unwobbled, sampled every 2 pt and closed.
    static func roundedRect(_ rect: CGRect, radius: CGFloat) -> [CGPoint] {
        let r = min(radius, rect.width / 2, rect.height / 2)
        let centres = [CGPoint(x: rect.maxX - r, y: rect.maxY - r), CGPoint(x: rect.maxX - r, y: rect.minY + r),
                       CGPoint(x: rect.minX + r, y: rect.minY + r), CGPoint(x: rect.minX + r, y: rect.maxY - r)]
        var corners: [CGPoint] = [CGPoint(x: rect.minX + r, y: rect.maxY)]
        for (i, c) in centres.enumerated() {
            let from = CGFloat.pi / 2 - CGFloat(i) * .pi / 2
            corners += (0...6).map { k in
                let a = from - CGFloat(k) / 6 * .pi / 2
                return c + CGPoint(x: cos(a), y: sin(a)) * r
            }
        }
        return densified(corners + [corners[0]])
    }

    private static func corner(at c: CGPoint, from a: CGPoint, to b: CGPoint) -> [CGPoint] {
        [0.25, 0.5, 0.75].map { (t: CGFloat) in a * ((1 - t) * (1 - t)) + c * (2 * (1 - t) * t) + b * (t * t) }
    }
}

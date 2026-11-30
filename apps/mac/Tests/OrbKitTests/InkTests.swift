import CoreGraphics
import Foundation
import Testing
@testable import OrbKit

func arcLength(_ points: [CGPoint]) -> CGFloat {
    zip(points, points.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
}

func isClosed(_ path: CGPath) -> Bool {
    var last: CGPathElementType?
    path.applyWithBlock { last = $0.pointee.type }
    return last == .closeSubpath
}

/// How much of a grid over the path's bounds the path fills, in square points.
func filledArea(_ path: CGPath, step: CGFloat = 0.5) -> CGFloat {
    let b = path.boundingBoxOfPath
    var hits = 0
    for x in stride(from: b.minX, through: b.maxX, by: step) {
        for y in stride(from: b.minY, through: b.maxY, by: step) where path.contains(CGPoint(x: x, y: y)) { hits += 1 }
    }
    return CGFloat(hits) * step * step
}

/// Signed turns of a path around `centre`.
func turns(_ points: [CGPoint], around centre: CGPoint) -> Double {
    var total = 0.0
    for (p, q) in zip(points, points.dropFirst()) {
        var d = atan2(Double(q.y - centre.y), Double(q.x - centre.x)) - atan2(Double(p.y - centre.y), Double(p.x - centre.x))
        if d > .pi { d -= 2 * .pi } else if d < -.pi { d += 2 * .pi }
        total += d
    }
    return total / (2 * .pi)
}

/// Whether a pen loop goes all the way round the middle of each side of `rect` (a hand's loop may cut its corners).
func surrounds(_ loop: [CGPoint], _ rect: CGRect) -> Bool {
    [CGPoint(x: rect.midX, y: rect.midY), CGPoint(x: rect.minX + 1, y: rect.midY), CGPoint(x: rect.maxX - 1, y: rect.midY),
     CGPoint(x: rect.midX, y: rect.minY + 1), CGPoint(x: rect.midX, y: rect.maxY - 1)]
        .allSatisfy { abs(turns(loop, around: $0)) >= 1 }
}

@Suite struct SeedsTests {
    @Test func seedsAreFNV1aSoAMarkLooksTheSameAfterARestart() {
        #expect(Seeds.of("") == 0xcbf2_9ce4_8422_2325)
        #expect(Seeds.of("a") == 0xaf63_dc4c_8601_ec8c)
        #expect(Seeds.of("c1", "cache") == Seeds.of("c1/cache"))
        #expect(Seeds.of("m1") != Seeds.of("m2"))
    }
}

@Suite struct CentrelineTests {
    @Test func aShortLineIsStraightAndALongOneBowsBy3PercentUpTo6Points() {
        for seed in UInt64(0)..<20 {
            var rng = Seeded(seed)
            let short = Centreline.line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 10, y: 0), &rng)
            #expect(short.allSatisfy { abs($0.y) < 1e-9 })
            let long = Centreline.line(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 400, y: 0), &rng)
            let bow = long.map { abs($0.y) }.max()!
            #expect(bow >= 0.6 * 6 - 0.01 && bow <= 6.01)
        }
    }

    @Test func aMediumLineBowsHalfAsMuch() {
        for seed in UInt64(0)..<20 {
            var rng = Seeded(seed)
            let line = Centreline.line(from: .zero, to: CGPoint(x: 30, y: 0), &rng)
            #expect(line.map { abs($0.y) }.max()! <= 1.5 * 0.5 + 0.01)
        }
    }

    @Test func aLineStopsLateButNeverStartsEarlyByMoreThanAPoint() {
        for seed in UInt64(0)..<40 {
            var rng = Seeded(seed)
            let line = Centreline.line(from: CGPoint(x: 100, y: 50), to: CGPoint(x: 300, y: 50), &rng)
            #expect(abs(line.first!.x - 100) <= 1.0001)
            #expect(line.last!.x >= 299 && line.last!.x <= 305.0001)
        }
    }

    @Test func aLineIsSampledAboutEveryTwoPoints() {
        var rng = Seeded(1)
        let line = Centreline.line(from: .zero, to: CGPoint(x: 200, y: 0), &rng)
        let gaps = zip(line, line.dropFirst()).map { hypot($1.x - $0.x, $1.y - $0.y) }
        #expect(gaps.allSatisfy { $0 > 0.5 && $0 <= 2.2 })
    }

    @Test func aLoopTurnsAlittleMoreThanOnceFromTheUpperLeftAndStaysOpen() {
        let picture = CGRect(x: 600, y: 300, width: 120, height: 90)
        let centre = CGPoint(x: picture.midX, y: picture.midY)
        for seed in UInt64(0)..<30 {
            var rng = Seeded(seed)
            let loop = Centreline.loop(around: picture, &rng)
            let t = abs(turns(loop, around: centre))
            #expect(t >= 1.03 && t <= 1.09)
            #expect(loop.first!.x < centre.x && loop.first!.y > centre.y)
            #expect(hypot(loop.last!.x - loop.first!.x, loop.last!.y - loop.first!.y) > 1)
            #expect(surrounds(loop, picture))
            #expect(loop.count >= 28)
        }
    }

    @Test func aLoopPassesOutsideWhereItStarted() {
        let picture = CGRect(x: 0, y: 0, width: 200, height: 200)
        let centre = CGPoint(x: 100, y: 100)
        var rng = Seeded(9)
        let loop = Centreline.loop(around: picture, &rng)
        let startAngle = atan2(loop[0].y - centre.y, loop[0].x - centre.x)
        let secondPass = loop.suffix(loop.count / 8).min {
            abs(atan2($0.y - centre.y, $0.x - centre.x) - startAngle) < abs(atan2($1.y - centre.y, $1.x - centre.x) - startAngle)
        }!
        #expect(hypot(secondPass.x - centre.x, secondPass.y - centre.y) > hypot(loop[0].x - centre.x, loop[0].y - centre.y))
    }

    @Test func aBoxIsOneOpenPathThatRunsPastItsStart() {
        let r = CGRect(x: 100, y: 100, width: 200, height: 40)
        for seed in UInt64(0)..<20 {
            var rng = Seeded(seed)
            let box = Centreline.box(around: r, &rng)
            let bounds = box.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
            #expect(bounds.insetBy(dx: -6.5, dy: -6.5).contains(r.insetBy(dx: 0, dy: 0)))
            #expect(abs(box.first!.y - r.maxY) < 7 && abs(box.last!.y - r.maxY) < 7)
            #expect(box.last!.x > box.first!.x + 3)
            #expect(box.last!.x < box.first!.x + 6 + 6)
        }
    }

    @Test func anArrowHeadIsABarbTipBarbAtTheTargetWithASetLengthAndAngle() {
        let arrow = Centreline.arrow(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 300, y: 100), penSize: 3.2)
        #expect(arrow.shaft.first == CGPoint(x: 0, y: 0))
        #expect(hypot(arrow.shaft.last!.x - 300, arrow.shaft.last!.y - 100) < 1e-6)
        let tip = CGPoint(x: 300, y: 100)
        let barbs = [arrow.head.first!, arrow.head.last!]
        let ends = arrow.head.map { hypot($0.x - tip.x, $0.y - tip.y) }
        #expect(ends.min()! < 1e-6)
        let before = arrow.shaft[arrow.shaft.count - 3]
        let back = atan2(before.y - tip.y, before.x - tip.x)
        for barb in barbs {
            #expect(abs(hypot(barb.x - tip.x, barb.y - tip.y) - max(10, 3.2 * 3.2)) < 1e-6)
            var angle = atan2(barb.y - tip.y, barb.x - tip.x) - back
            if angle > .pi { angle -= 2 * .pi } else if angle < -.pi { angle += 2 * .pi }
            #expect(abs(abs(angle) - 0.45) < 0.08)
        }
    }

    @Test func anArrowBendsToOneSideByItsBend() {
        let straight = Centreline.arrow(from: .zero, to: CGPoint(x: 200, y: 0), bend: 0, penSize: 3.2)
        let bent = Centreline.arrow(from: .zero, to: CGPoint(x: 200, y: 0), bend: 0.18, penSize: 3.2)
        let other = Centreline.arrow(from: .zero, to: CGPoint(x: 200, y: 0), bend: 0.18, side: -1, penSize: 3.2)
        #expect(straight.shaft.allSatisfy { abs($0.y) < 1e-9 })
        #expect(abs(bent.shaft.map(\.y).max()! - 36) < 1.5)
        #expect(abs(other.shaft.map(\.y).min()! + 36) < 1.5)
    }

    @Test func aCheckIsOneStrokeDippingLeftOfMiddleAndACrossIsTwoThatMeet() {
        let r = CGRect(x: 0, y: 0, width: 40, height: 40)
        var rng = Seeded(3)
        let check = Centreline.check(in: r, &rng)
        let lowest = check.min { $0.y < $1.y }!
        #expect(lowest.x < r.midX && check.last!.y > check.first!.y)
        let cross = Centreline.cross(in: r, &rng)
        #expect(cross.count == 2)
        #expect(cross.allSatisfy { stroke in stroke.contains { hypot($0.x - r.midX, $0.y - r.midY) < 4 } })
    }

    @Test func dashesCutAPathIntoOnAndOffRuns() {
        let line = stride(from: 0.0, through: 100.0, by: 2.0).map { CGPoint(x: $0, y: 0) }
        let dashes = Centreline.dashes(line, on: 8, off: 5)
        #expect(dashes.count == 8)
        for dash in dashes.dropLast() { #expect(abs(arcLength(dash) - 8) < 1e-6) }
        for (a, b) in zip(dashes, dashes.dropFirst()) { #expect(abs(b.first!.x - a.last!.x - 5) < 1e-6) }
    }
}

@Suite struct StrokeTests {
    let line = stride(from: 0.0, through: 200.0, by: 2.0).map { CGPoint(x: $0, y: 100) }

    @Test func aPenLandsThinSwellsAndLiftsWithALongerTail() {
        let w = Stroke.widths(line, size: 3.2, profile: .pen)
        let middle = w[w.count / 2]
        #expect(w.first! < 0.4 * middle && w.last! < 0.4 * middle)
        #expect(w.max()! <= 3.2 + 1e-9 && middle > 0.85 * 3.2)
        let full = 0.9 * w.max()!
        let landing = w.firstIndex { $0 >= full }!
        let lifting = w.count - 1 - w.lastIndex { $0 >= full }!
        #expect(lifting > landing)
    }

    @Test func feltHasShorterRampsThanPen() {
        let pen = Stroke.widths(line, size: 3.2, profile: .pen).map { $0 / 3.2 }
        let felt = Stroke.widths(line, size: 3.2, profile: .felt).map { $0 / 3.2 }
        #expect(felt[3] > pen[3] && felt[felt.count - 4] > pen[pen.count - 4])
    }

    @Test func anOutlineIsClosedFiniteFilledAndCoversItsCentreline() {
        var rng = Seeded(5)
        let shapes = [line, Centreline.loop(around: CGRect(x: 0, y: 0, width: 80, height: 50), &rng),
                      Centreline.check(in: CGRect(x: 0, y: 0, width: 30, height: 30), &rng),
                      Centreline.box(around: CGRect(x: 0, y: 0, width: 120, height: 30), &rng)]
        for points in shapes {
            let outline = Stroke.outline(points, size: 3.2, profile: .pen)
            let b = outline.boundingBoxOfPath
            #expect(isClosed(outline))
            #expect(b.minX.isFinite && b.maxX.isFinite && b.minY.isFinite && b.maxY.isFinite)
            #expect(filledArea(outline) > 0)
            #expect(points.allSatisfy { outline.contains($0) })
        }
    }

    @Test func anOutlineIsNoWiderThanThePen() {
        let outline = Stroke.outline(line, size: 3.2, profile: .pen)
        let b = outline.boundingBoxOfPath
        #expect(b.height <= 3.2 + 0.01 && b.height > 2.5)
        #expect(b.minX >= -2 && b.maxX <= 202)
    }

    @Test func aSharpTurnStaysRound() {
        let v = stride(from: 0.0, through: 40.0, by: 2.0).map { CGPoint(x: $0, y: 40 - $0) }
            + stride(from: 2.0, through: 40.0, by: 2.0).map { CGPoint(x: 40 - $0, y: $0) }
        let outline = Stroke.outline(v, size: 6, profile: .pen)
        let tip = CGPoint(x: 40, y: 0)
        #expect(outline.contains(CGPoint(x: tip.x + 2, y: tip.y)))
    }

    @Test func theSameCentrelineGivesTheSameOutline() {
        var a = Seeded(11), b = Seeded(11), c = Seeded(12)
        let rect = CGRect(x: 0, y: 0, width: 100, height: 60)
        let one = Stroke.outline(Centreline.loop(around: rect, &a), size: 3.2, profile: .pen)
        let two = Stroke.outline(Centreline.loop(around: rect, &b), size: 3.2, profile: .pen)
        let three = Stroke.outline(Centreline.loop(around: rect, &c), size: 3.2, profile: .pen)
        #expect(one == two && one != three)
    }

    @Test func aPrefixGrowsWithTheFractionAndEndsAsTheWholeStroke() {
        var rng = Seeded(2)
        let loop = Centreline.loop(around: CGRect(x: 0, y: 0, width: 120, height: 80), &rng)
        #expect(Stroke.outline(loop, size: 3.2, profile: .pen, upTo: 0).isEmpty)
        var previous = CGFloat(0)
        for f in stride(from: 0.1, through: 1.0, by: 0.1) {
            let area = filledArea(Stroke.outline(loop, size: 3.2, profile: .pen, upTo: f), step: 1)
            #expect(area > previous)
            previous = area
        }
        #expect(Stroke.outline(loop, size: 3.2, profile: .pen, upTo: 1) == Stroke.outline(loop, size: 3.2, profile: .pen))
    }

    @Test func aPrefixCoversThePenUpToItsTipAndNothingPastIt() {
        let half = Stroke.outline(line, size: 3.2, profile: .pen, upTo: 0.5)
        #expect(line.filter { $0.x < 99 }.allSatisfy { half.contains($0) })
        #expect(line.filter { $0.x > 103 }.allSatisfy { !half.contains($0) })
    }
}

import CoreGraphics
import Foundation
import Testing
@testable import OrbKit

@Suite struct MarkInkTests {
    let ink = InkColour(hex: 0x4F7BFF)
    let word = CGRect(x: 100, y: 500, width: 240, height: 18)
    var lines: [CGRect] { [word, word.offsetBy(dx: 0, dy: -22)] }

    func plan(_ mark: Mark, _ rects: [CGRect], id: String = "m1", ground: Ground = .light) -> InkPlan {
        MarkInk.plan(mark, around: rects, id: id, ink: ink, ground: ground)
    }

    func bounds(_ points: [CGPoint]) -> CGRect {
        points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    @Test func anUnderlineIsOnePenStrokeUnderEachLineInReadingOrder() {
        let p = plan(.underline, lines)
        #expect(p.pieces.count == 2)
        for (piece, line) in zip(p.pieces, lines) {
            #expect(piece.brush == .pen && piece.layer == .ink && piece.glow == .mark && piece.colour == ink)
            let b = bounds(piece.centreline)
            #expect(b.maxY <= line.minY - 2 + 6.01 && b.minY >= line.minY - 2 - 6.01 && b.maxY < line.midY)
            #expect(abs(piece.centreline.first!.x - (line.minX - 2)) <= 1.0001)
            #expect(piece.centreline.last!.x >= line.maxX + 1)
            #expect(piece.reveal == .pen(length: arcLength(piece.centreline)))
        }
    }

    @Test func aBoxIsOnePenStrokeAroundAllItsLines() {
        let p = plan(.box, lines)
        #expect(p.pieces.count == 1)
        let piece = p.pieces[0]
        #expect(piece.brush == .pen && piece.layer == .ink)
        let union = lines.reduce(CGRect.null) { $0.union($1) }
        #expect(piece.outline.boundingBoxOfPath.contains(union.insetBy(dx: -4, dy: -2)))
        #expect(union.insetBy(dx: -16, dy: -14).contains(piece.outline.boundingBoxOfPath))
    }

    @Test func aCircleIsOnePenLoopAroundItsTarget() {
        let picture = CGRect(x: 600, y: 300, width: 120, height: 90)
        let p = plan(.circle, [picture])
        #expect(p.pieces.count == 1 && p.pieces[0].brush == .pen)
        #expect(surrounds(p.pieces[0].centreline, picture))
        #expect(p.pieces[0].outline.boundingBoxOfPath.contains(picture))
    }

    @Test func aMarkerIsTwoFlatHighlighterBandsOverEachLineUnderTheInk() {
        let p = plan(.marker, lines)
        #expect(p.pieces.count == 4)
        for (k, piece) in p.pieces.enumerated() {
            let line = lines[k / 2]
            let b = piece.outline.boundingBoxOfPath
            #expect(piece.brush == .highlighter && piece.layer == .under && piece.glow == nil)
            #expect(abs(b.minX - (line.minX - 3)) < 1e-6 && abs(b.maxX - (line.maxX + 3)) < 1e-6)
            #expect(b.minY < line.midY && b.maxY > line.midY)
            #expect(b.height <= 0.95 * line.height + 3 + 1e-6)
            #expect(piece.reveal == .wipe(width: b.width))
        }
        #expect(p.pieces[0].outline.boundingBoxOfPath.height > p.pieces[1].outline.boundingBoxOfPath.height)
    }

    @Test func aMarkersTwoBandsComposeToTheBrushAlphaLighterOnADarkGround() {
        for (ground, hex, alpha) in [(Ground.light, UInt32(0xFFE066), 0.34), (.dark, 0xFFD84D, 0.26)] {
            let bands = plan(.marker, [word], ground: ground).pieces.map(\.colour)
            let expected = InkColour(hex: hex)
            #expect(bands.allSatisfy { ($0.red, $0.green, $0.blue) == (expected.red, expected.green, expected.blue) })
            let through = bands.reduce(1.0) { $0 * (1 - $1.alpha) }
            #expect(abs(1 - through - alpha) < 1e-9)
        }
    }

    @Test func anUnderlineSagsAwayFromItsWords() {
        for n in 0..<20 {
            let line = plan(.underline, [word], id: "m\(n)").pieces[0].centreline
            #expect(line.allSatisfy { $0.y <= word.minY - 2 + 1e-9 })
        }
    }

    @Test func theSameIdDrawsTheSameMarkAndAnotherIdDoesNot() {
        for mark in [Mark.underline, .box, .circle] {
            #expect(plan(mark, lines, id: "m3") == plan(mark, lines, id: "m3"))
            #expect(plan(mark, lines, id: "m3") != plan(mark, lines, id: "m4"))
        }
    }

    @Test func everyPieceBelongsToItsMark() {
        for mark in [Mark.underline, .box, .marker, .circle] {
            #expect(plan(mark, lines, id: "m7").pieces.allSatisfy { $0.part == "m7" })
        }
    }

    @Test func naturalTimingDrawsPiecesInOrderEachStartingAtThreeQuartersOfThePenBefore() {
        let p = plan(.underline, lines)
        let t = Timing.natural(p)
        #expect(t.count == 2)
        let length = arcLength(p.pieces[0].centreline)
        let first = min(max(0.2 + Double(length) / 1100, 0.25), 1.1)
        #expect(t[0] == Timing(start: 0, duration: first))
        #expect(abs(t[1].start - 0.75 * first) < 1e-9)
    }

    @Test func naturalTimingWipesABandIn035Seconds() {
        let t = Timing.natural(plan(.marker, [word]))
        #expect(t[0].duration == 0.35 && abs(t[1].start - 0.6 * 0.35) < 1e-9)
    }
}

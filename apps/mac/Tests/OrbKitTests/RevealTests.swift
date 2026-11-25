import CoreGraphics
import Foundation
import Testing
@testable import OrbKit

@Suite struct RevealTests {
    let ink = InkColour(hex: 0x4F7BFF)
    let word = CGRect(x: 100, y: 500, width: 240, height: 18)

    @Test func easingRunsFromZeroToOneAndOnlyForwards() {
        for easing in [Easing.pen, .wipe, .linear] {
            #expect(easing(0) == 0 && easing(1) == 1 && easing(-1) == 0 && easing(2) == 1)
            let values = stride(from: 0.0, through: 1.0, by: 0.01).map { easing(CGFloat($0)) }
            #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 + 1e-9 })
        }
        #expect(abs(Easing.linear(0.37) - 0.37) < 1e-6)
        #expect(Easing.pen(0.5) > 0.6, "the pen glides: most of the stroke is down by half time")
    }

    @Test func progressIsZeroBeforeAPieceStartsAndOneOnceItIsDone() {
        let timing = Timing(start: 1, duration: 0.5)
        #expect(timing.progress(at: 0.5, easing: .linear) == 0)
        #expect(abs(timing.progress(at: 1.25, easing: .linear) - 0.5) < 1e-6)
        #expect(timing.progress(at: 2, easing: .pen) == 1)
        #expect(Timing(start: 1, duration: 0).progress(at: 1.01, easing: .pen) == 1)
    }

    @Test func erasingUndrawsLastDrawnFirstStaggered() {
        let plan = MarkInk.plan(.marker, around: [word, word.offsetBy(dx: 0, dy: -22)], id: "m1", palette: Contrast.palette(ink, on: 0.95))
        let erase = Timing.erasing(plan)
        #expect(erase.count == 4 && erase.allSatisfy { $0.duration == 0.35 })
        #expect(erase.map(\.start) == [0.12, 0.08, 0.04, 0].map { $0 })
        let many = InkPlan(pieces: Array(repeating: plan.pieces[0], count: 20))
        #expect(abs(Timing.erasing(many)[0].start - 19 * 0.02) < 1e-9)
    }

    @Test func aPenPieceIsRevealedAlongItsLength() {
        let piece = MarkInk.plan(.underline, around: [word], id: "m1", palette: Contrast.palette(ink, on: 0.95)).pieces[0]
        let half = piece.revealed(0.5)
        #expect(half.opacity == 1)
        #expect(half.outline.boundingBoxOfPath.maxX < word.midX + 20)
        #expect(half.outline.boundingBoxOfPath.minX < word.minX)
        #expect(piece.revealed(0).outline.isEmpty)
        #expect(piece.revealed(1).outline == piece.outline)
    }

    @Test func aWipeIsCutAtItsLeadingEdge() {
        let band = MarkInk.plan(.marker, around: [word], id: "m1", palette: Contrast.palette(ink, on: 0.95)).pieces[0]
        let full = band.outline.boundingBoxOfPath
        let shown = band.revealed(0.25).outline.boundingBoxOfPath
        #expect(abs(shown.minX - full.minX) < 1e-6)
        #expect(abs(shown.maxX - (full.minX + full.width * 0.25)) < 1)
        #expect(band.revealed(0).outline.boundingBoxOfPath.width < 1e-6 || band.revealed(0).outline.isEmpty)
    }

    @Test func fillsFadeAndPopsAppearAtOnce() {
        var piece = MarkInk.plan(.box, around: [word], id: "m1", palette: Contrast.palette(ink, on: 0.95)).pieces[0]
        piece.reveal = .fade
        #expect(piece.revealed(0.4).opacity == 0.4 && piece.revealed(0.4).outline == piece.outline)
        piece.reveal = .pop
        #expect(piece.revealed(0).opacity == 0 && piece.revealed(0.01).opacity == 1)
    }

    @Test func aPenMaskCoversTheWidestPointOfTheStroke() {
        let piece = MarkInk.plan(.circle, around: [word], id: "m1", palette: Contrast.palette(ink, on: 0.95)).pieces[0]
        #expect(piece.maxWidth > 3.2 * 0.9 && piece.maxWidth <= 3.2 + 1e-9)
    }
}

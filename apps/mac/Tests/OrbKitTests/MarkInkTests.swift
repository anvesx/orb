import CoreGraphics
import Foundation
import Testing
@testable import OrbKit

@Suite struct MarkInkTests {
    let ink = InkColour(hex: 0x4F7BFF)
    let word = CGRect(x: 100, y: 500, width: 240, height: 18)
    let screen = CGRect(x: 0, y: 0, width: 1200, height: 800)
    var lines: [CGRect] { [word, word.offsetBy(dx: 0, dy: -22)] }

    init() throws { try Fonts.register(at: TextTests.fonts) }

    func plan(_ mark: Mark, _ rects: [CGRect], to: [CGRect] = [], note: String = "", id: String = "m1",
              luma: CGFloat = 0.95, avoiding: [CGRect] = []) -> InkPlan {
        MarkInk.plan(mark, around: rects, to: to, note: note, id: id, palette: Contrast.palette(ink, on: luma),
                     within: screen, avoiding: avoiding)
    }

    func bounds(_ points: [CGPoint]) -> CGRect {
        points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    func pens(_ p: InkPlan) -> [InkPiece] { p.pieces.filter { $0.brush == .pen } }
    func words(_ p: InkPlan) -> [InkPiece] { p.pieces.filter { $0.layer == .words } }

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

    @Test func aBoxRoundOneWordKeepsItsSidesInTheGapsBetweenWords() {
        let one = CGRect(x: 300, y: 400, width: 80, height: 17)
        for n in 0..<20 {
            let b = plan(.box, [one], id: "m\(n)").pieces[0].outline.boundingBoxOfPath
            #expect(b.minX >= one.minX - 4.6 && b.maxX <= one.maxX + 4.6 + 6, "seed \(n): \(b)")
            #expect(b.maxY >= one.maxY + 2 && b.minY <= one.minY - 2)
            let sides = plan(.box, [one], id: "m\(n)").pieces[0].centreline.filter { $0.y > one.minY && $0.y < one.maxY }
            #expect(sides.allSatisfy { $0.x <= one.minX - 0.5 || $0.x >= one.maxX + 0.5 }, "seed \(n)")
        }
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

    @Test func aMarkersTwoBandsComposeToThePalettesHighlighter() {
        for luma: CGFloat in [0.95, 0.02] {
            let colour = Contrast.palette(ink, on: luma).highlighter
            let bands = plan(.marker, [word], luma: luma).pieces.map(\.colour)
            #expect(bands.allSatisfy { ($0.red, $0.green, $0.blue) == (colour.red, colour.green, colour.blue) })
            let through = bands.reduce(1.0) { $0 * (1 - $1.alpha) }
            #expect(abs(1 - through - colour.alpha) < 1e-9)
        }
    }

    @Test func aStrikeIsOnePenStrokeThroughTheMiddleOfEachLine() {
        let p = plan(.strike, lines)
        #expect(p.pieces.count == 2)
        for (piece, line) in zip(p.pieces, lines) {
            #expect(piece.brush == .pen)
            let b = bounds(piece.centreline)
            #expect(b.minY > line.minY + line.height * 0.2 && b.maxY < line.maxY - line.height * 0.2)
            #expect(b.minX <= line.minX + 1 && b.maxX >= line.maxX - 1)
        }
    }

    @Test func anArrowComesFromOutsideAndStopsJustShortOfItsTarget() {
        let target = CGRect(x: 500, y: 400, width: 80, height: 18)
        let p = plan(.arrow, [target])
        #expect(pens(p).count == 2)
        let (shaft, head) = (p.pieces[0].centreline, p.pieces[1].centreline)
        let tip = head[head.count / 2]
        #expect(!target.contains(tip) && target.insetBy(dx: -12, dy: -12).contains(tip))
        #expect(!target.insetBy(dx: -30, dy: -30).contains(shaft[0]) && screen.contains(shaft[0]))
    }

    @Test func anArrowLeavesFromASideClearOfOtherMarks() {
        let target = CGRect(x: 500, y: 400, width: 80, height: 18)
        let free = plan(.arrow, [target]).pieces[0].centreline[0]
        let blocked = plan(.arrow, [target], avoiding: [CGRect(origin: free, size: .zero).insetBy(dx: -30, dy: -30)])
        #expect((blocked.pieces[0].centreline[0] - free).length > 30)
    }

    @Test func aConnectRunsFromItsTargetToItsSecondTarget() {
        let a = CGRect(x: 100, y: 600, width: 60, height: 18), b = CGRect(x: 700, y: 200, width: 90, height: 18)
        let p = plan(.connect, [a], to: [b])
        #expect(pens(p).count == 2)
        let (shaft, head) = (p.pieces[0].centreline, p.pieces[1].centreline)
        #expect(a.insetBy(dx: -12, dy: -12).contains(shaft[0]) && !a.contains(shaft[0]))
        let tip = head[head.count / 2]
        #expect(b.insetBy(dx: -12, dy: -12).contains(tip) && !b.contains(tip))
    }

    @Test func aNumberIsALoopBeforeItsTargetWithTheDigitWrittenInside() {
        let p = plan(.number, [word], note: "2")
        let loop = pens(p)
        #expect(loop.count == 1 && loop[0].outline.boundingBoxOfPath.maxX < word.minX)
        let digit = words(p)
        #expect(digit.count == 1 && loop[0].outline.boundingBoxOfPath.contains(digit[0].outline.boundingBoxOfPath))
        #expect(digit[0].reveal == .write(characters: 1))
    }

    @Test func aCheckAndACrossSitAtTheTrailingEdgeOfTheLastLine() {
        for (mark, strokes) in [(Mark.check, 1), (.cross, 2)] {
            let p = plan(mark, lines)
            #expect(pens(p).count == strokes)
            let b = p.pieces.map(\.outline.boundingBoxOfPath).reduce(CGRect.null) { $0.union($1) }
            #expect(b.minX > lines[1].maxX && b.minX < lines[1].maxX + 14)
            #expect(b.midY > lines[1].minY - 4 && b.midY < lines[1].maxY + 4 && b.height <= 32)
        }
    }

    @Test func aFrameIsADashedOutlineAroundTheAreaOverAFaintWash() {
        let area = CGRect(x: 200, y: 200, width: 300, height: 180)
        let p = plan(.frame, [area])
        let wash = p.pieces.filter { $0.brush == .wash }
        #expect(wash.count == 1 && wash[0].layer == .under && wash[0].reveal == .fade && wash[0].colour.alpha < 0.2)
        let dashes = pens(p)
        #expect(dashes.count == 1)
        let b = dashes[0].outline.boundingBoxOfPath
        #expect(b.contains(area) && area.insetBy(dx: -12, dy: -8).contains(b))
        #expect(!dashes[0].outline.contains(CGPoint(x: area.midX, y: area.midY)))
        var subpaths = 0
        dashes[0].outline.applyWithBlock { if $0.pointee.type == .moveToPoint { subpaths += 1 } }
        #expect(subpaths > 20)
    }

    @Test func aSpotlightDimsTheScreenExceptAPaddedHoleOverItsTarget() {
        let target = CGRect(x: 400, y: 300, width: 200, height: 100)
        let p = plan(.spotlight, [target])
        #expect(p.pieces.count == 1)
        let plate = p.pieces[0]
        #expect(plate.brush == .plate && plate.layer == .under && plate.reveal == .fade && plate.glow == nil)
        #expect(abs(plate.colour.alpha - 0.5) < 1e-9)
        #expect(plate.outline.contains(CGPoint(x: 50, y: 50)) && plate.outline.contains(CGPoint(x: 1150, y: 750)))
        #expect(!plate.outline.contains(CGPoint(x: target.midX, y: target.midY)))
        #expect(!plate.outline.contains(CGPoint(x: target.minX - 6, y: target.midY)))
    }

    @Test func aNoteIsWrittenBesideItsMarkClearOfTheTargetAndOtherMarks() {
        let other = CGRect(x: 360, y: 490, width: 200, height: 40)
        for mark in Mark.allCases where mark != .number {
            let p = plan(mark, [word], to: mark == .connect ? [CGRect(x: 800, y: 200, width: 60, height: 18)] : [],
                         note: "the cache", avoiding: [other])
            let note = words(p)
            #expect(note.count == 1, "\(mark)")
            guard let b = note.first?.outline.boundingBoxOfPath else { continue }
            #expect(!b.intersects(word) && !b.intersects(other) && screen.contains(b), "\(mark): \(b)")
            let words = Contrast.ink(ink, on: mark == .spotlight ? 0.95 * MarkInk.plateShade : 0.95, for: .words)
            #expect(note[0].brush == .hand && note[0].colour == words, "\(mark)")
            let ink = pens(p).map(\.outline.boundingBoxOfPath).reduce(CGRect.null) { $0.union($1) }
            #expect(ink.isNull || b.insetBy(dx: -60, dy: -60).intersects(ink), "\(mark): the note stays near its mark \(b) \(ink)")
        }
    }

    @Test func aMarkWithoutANoteWritesNothing() {
        for mark in Mark.allCases where mark != .number {
            #expect(words(plan(mark, [word], to: [CGRect(x: 800, y: 200, width: 60, height: 18)])).isEmpty)
        }
    }

    @Test func theSameIdDrawsTheSameMarkAndAnotherIdDoesNot() {
        for mark in Mark.allCases where ![.marker, .frame, .spotlight].contains(mark) {
            let to = [CGRect(x: 800, y: 200, width: 60, height: 18)]
            #expect(plan(mark, lines, to: to, id: "m3") == plan(mark, lines, to: to, id: "m3"), "\(mark)")
            #expect(plan(mark, lines, to: to, id: "m3") != plan(mark, lines, to: to, id: "m4"), "\(mark)")
        }
    }

    @Test func everyPieceBelongsToItsMark() {
        for mark in Mark.allCases {
            let p = plan(mark, lines, to: [CGRect(x: 800, y: 200, width: 60, height: 18)], note: "why", id: "m7")
            #expect(!p.pieces.isEmpty && p.pieces.allSatisfy { $0.part == "m7" }, "\(mark)")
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

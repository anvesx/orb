import CoreGraphics
import Testing
@testable import OrbKit

@Suite struct CalmSpaceTests {
    /// A 1200 × 720 pt screen, 50 × 30 tiles, calm except where `busy` says.
    func grid(_ busy: (Int, Int) -> CGFloat = { _, _ in 0 }) -> BusyGrid {
        let (columns, rows) = (50, 30)
        var values: [CGFloat] = []
        for row in 0..<rows { for column in 0..<columns { values.append(busy(column, row)) } }
        return BusyGrid(columns: columns, rows: rows, busyness: values)
    }

    let card = CGSize(width: 360, height: 240)

    @Test func aFlatFrameIsCalmAndEdgesAreBusy() {
        let flat = [Float](repeating: 0.5, count: 96 * 64)
        let calm = BusyGrid.measuring(luma: flat, width: 96, height: 64, bounds: CGRect(x: 0, y: 0, width: 384, height: 256))
        #expect(calm.columns == 16 && calm.rows == 10)
        #expect(calm.busyness.allSatisfy { $0 == 0 })

        var striped = flat
        for y in 0..<64 { for x in 0..<48 where x % 2 == 0 { striped[y * 96 + x] = 0 } }
        let half = BusyGrid.measuring(luma: striped, width: 96, height: 64, bounds: CGRect(x: 0, y: 0, width: 384, height: 256))
        #expect(half[2, 5] > 0.8)
        #expect(half[13, 5] == 0)
    }

    @Test func textAddsHalfToItsTiles() {
        let g = grid().addingText([CGRect(x: 30, y: 30, width: 10, height: 10)])
        #expect(g[1, 1] == 0.5)
        #expect(g[3, 3] == 0)
        #expect(g.addingText([CGRect(x: 30, y: 30, width: 10, height: 10)])[1, 1] == 1)
    }

    @Test func picksTheCalmSide() {
        let g = grid { column, _ in column < 25 ? 0.9 : 0 }
        let rect = try! #require(CalmSpace.find(card, in: g))
        #expect(rect.size == card)
        #expect(rect.minX >= 600)
        #expect(g.bounds.contains(rect))
    }

    @Test func staysOutOfWhatItMustAvoid() {
        let g = grid()
        let pointer = CGRect(x: 0, y: 0, width: 1200, height: 500)
        let rect = try! #require(CalmSpace.find(card, in: g, avoid: [pointer]))
        #expect(!rect.intersects(pointer))
    }

    @Test func prefersTheCalmPlaceNearTheTopic() {
        let g = grid { column, _ in (20..<30).contains(column) ? 1 : 0 }
        let left = try! #require(CalmSpace.find(card, in: g, near: CGPoint(x: 100, y: 360)))
        let right = try! #require(CalmSpace.find(card, in: g, near: CGPoint(x: 1100, y: 360)))
        #expect(left.maxX <= 480)
        #expect(right.minX >= 720)
        #expect(abs(left.midY - 360) < 30)
    }

    @Test func shrinksBeforeCoveringBusyThings() {
        let g = grid { column, row in (8..<18).contains(column) && (9..<16).contains(row) ? 0 : 1 }
        let rect = try! #require(CalmSpace.find(card, in: g))
        #expect(abs(rect.width - card.width * 0.7) < 0.001)
        #expect(g.busyness(of: rect) <= CalmSpace.calmEnough)
    }

    @Test func coversTheLeastBusyWhenNothingIsCalm() {
        let g = grid { column, _ in column < 25 ? 0.9 : 0.6 }
        let rect = try! #require(CalmSpace.find(card, in: g))
        #expect(rect.size == card)
        #expect(rect.minX >= 600)
    }

    /// 2026-11-29: cards were placed at x = 0, and a card that then grew went off the screen.
    @Test func keepsAMarginFromTheScreenEdges() {
        let g = grid { column, _ in column < 16 ? 0 : 1 }  // calm only along the left edge
        let rect = try! #require(CalmSpace.find(card, in: g))
        #expect(rect.minX >= CalmSpace.margin)
        #expect(CalmSpace.inner(g.bounds).contains(rect))
    }

    @Test func aLargeCardAsksForMoreRoomAndAFullOneForTheWholeScreen() {
        let screen = grid().bounds
        let normal = CalmSpace.paper(beats: 3, size: .normal, on: screen)
        let large = CalmSpace.paper(beats: 3, size: .large, on: screen)
        #expect(normal == CGSize(width: 360, height: 240))
        #expect(large.width > normal.width * 1.5 && large.height > normal.height * 1.5)
        #expect(CalmSpace.paper(beats: 3, size: .full, on: screen) == CalmSpace.inner(screen).size)

        let room = ScreenRoom(displayID: 1, frameID: 1, grid: grid(), avoid: [], pointer: CGPoint(x: 600, y: 360))
        let full = CalmSpace.place(beats: 3, size: .full, in: room)
        #expect(full.paper == CalmSpace.inner(screen) && !full.fallback)
    }

    @Test func nothingWhenTheCardCannotFitAnywhere() {
        let g = grid()
        #expect(CalmSpace.find(CGSize(width: 2000, height: 300), in: g) == nil)
        #expect(CalmSpace.find(card, in: g, avoid: [g.bounds]) == nil)
    }
}

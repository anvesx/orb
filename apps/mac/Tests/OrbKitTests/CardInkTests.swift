import CoreGraphics
import Foundation
import Testing
@testable import OrbKit

@Suite struct CardInkTests {
    init() throws { try Fonts.register(at: TextTests.fonts) }

    let spec = DiagramSpec(
        layout: .row,
        nodes: [.init(id: "req", label: "Request"), .init(id: "cache", label: "Cache", tone: .accent, detail: "hit: answer now"),
                .init(id: "db", label: "Database", shape: .drum)],
        edges: [.init(from: "req", to: "cache"), .init(from: "cache", to: "db", label: "miss")],
        beats: [.init(reveals: ["req"]), .init(reveals: ["cache", "req>cache"]), .init(reveals: ["db", "cache>db"])])

    func layout(_ spec: DiagramSpec? = nil) -> CardLayout {
        DiagramLayout.card(title: "How a cache read works", spec: spec ?? self.spec, measure: Text.measure,
                           paper: CGRect(x: 100, y: 100, width: 420, height: 240))
    }

    func plan(_ card: String = "c1", _ spec: DiagramSpec? = nil) -> InkPlan {
        CardInk.plan(layout(spec), card: card)
    }

    func pieces(_ plan: InkPlan, _ part: String) -> [InkPiece] { plan.pieces.filter { $0.part == part } }

    @Test func everyPartHasInkUnderItsCardID() {
        let plan = plan()
        let parts = Set(plan.pieces.map(\.part))
        #expect(parts == Set(["c1/title"] + spec.parts.map { "c1/\($0)" }))
    }

    @Test func thePaperGoesDownFirstWithTheTitle() {
        let first = plan().pieces[0]
        #expect(first.part == "c1/title" && first.brush == .paper && first.layer == .under)
        #expect(pieces(plan(), "c1/title").contains { $0.layer == .words })
        // the paper hides what is under it: at 0.96 a dark page's text showed through (2026-11-29)
        #expect(first.colour.alpha == 1)
    }

    @Test func partsComeInBeatOrder() {
        let order = plan().pieces.map(\.part)
        func first(_ part: String) -> Int { order.firstIndex(of: "c1/\(part)")! }
        #expect(first("req") < first("cache"))
        #expect(first("req>cache") < first("db"))
        #expect(first("db") < first("cache>db"))
    }

    @Test func aNodeIsAnOutlineInFeltWithItsWordsOnTop() {
        let cache = pieces(plan(), "c1/cache")
        #expect(cache.contains { $0.brush == .felt && $0.layer == .ink })
        #expect(cache.filter { $0.layer == .words }.count >= 2)
        #expect(cache.contains { $0.brush == .wash && $0.layer == .under })
        #expect(!pieces(plan(), "c1/req").contains { $0.brush == .wash })
    }

    @Test func anEdgeIsAShaftAndAHeadEndingAtItsTarget() {
        let card = layout()
        let ink = CardInk.plan(card, card: "c1")
        let arrow = pieces(ink, "c1/cache>db").filter { $0.brush == .felt }
        #expect(arrow.count == 2)
        let db = card.diagram.nodes.first { $0.id == "db" }!
        let tip = arrow[1].centreline[arrow[1].centreline.count / 2]
        #expect(abs(tip.x - db.frame.minX) < 12)
        #expect(pieces(ink, "c1/cache>db").contains { $0.layer == .words })
    }

    @Test func everyShapeDraws() {
        let nodes = DiagramSpec.Shape.allCases.enumerated().map { i, shape in
            DiagramSpec.Node(id: "s\(i)", label: shape.rawValue, shape: shape, tone: DiagramSpec.Tone.allCases[i % 4])
        }
        let spec = DiagramSpec(layout: .grid, nodes: nodes, edges: [],
                               beats: [.init(reveals: nodes.map(\.id))])
        let ink = plan("c2", spec)
        for node in nodes {
            let outline = pieces(ink, "c2/\(node.id)").filter { $0.brush == .felt }
            #expect(!outline.isEmpty, "\(node.shape)")
            #expect(outline.allSatisfy { !$0.outline.boundingBoxOfPath.isEmpty })
        }
    }

    @Test func theSameCardDrawsTheSameAndAnotherCardDrawsItsOwnHand() {
        #expect(plan("c1") == plan("c1"))
        #expect(plan("c1").pieces[3].outline != plan("c9").pieces[3].outline)
    }
}

import CoreGraphics
import Testing
@testable import OrbKit

/// Half an em per character, 1.5 em lines, wrapped by width: the layout must not depend on a font being installed.
func fakeMeasure(_ text: String, _ style: Lettering, _ maxWidth: CGFloat) -> CGSize {
    let width = CGFloat(text.count) * style.size * 0.5
    let lines = maxWidth.isFinite ? max(1, (width / maxWidth).rounded(.up)) : 1
    return CGSize(width: min(width, maxWidth), height: lines * style.size * 1.5)
}

/// A spec of `n` nodes in `layout`, with edges a template of that kind would have, every shape and tone.
func synthetic(_ layout: DiagramSpec.Layout, _ n: Int, labelled: Bool = true) -> DiagramSpec {
    let words = ["Request", "Cache", "Database", "Queue", "Worker", "Index", "Search", "Auth", "Billing",
                 "Email", "Logs", "Metrics"]
    let nodes = (0..<n).map { i in
        DiagramSpec.Node(id: "n\(i)", label: words[i], shape: DiagramSpec.Shape.allCases[i % 6],
                         tone: DiagramSpec.Tone.allCases[i % 4], detail: i % 3 == 1 ? "kept for a day" : "")
    }
    var edges: [DiagramSpec.Edge] = []
    switch layout {
    case .row, .column: edges = (1..<n).map { .init(from: "n\($0 - 1)", to: "n\($0)", label: labelled && $0 % 2 == 1 ? "miss" : "") }
    case .cycle: edges = (0..<n).map { .init(from: "n\($0)", to: "n\(($0 + 1) % n)") }
    case .hub: edges = (1..<n).map { .init(from: "n0", to: "n\($0)", label: labelled && $0 == 1 ? "reads" : "") }
    case .tree: edges = (1..<n).map { .init(from: "n\(($0 - 1) / 2)", to: "n\($0)") }
    case .grid: edges = n > 3 ? [.init(from: "n0", to: "n1"), .init(from: "n1", to: "n3")] : []
    }
    let parts = nodes.map(\.id) + edges.map(\.id)
    return DiagramSpec(layout: layout, nodes: nodes, edges: Array(edges.prefix(16)),
                       beats: [.init(reveals: Array(parts.prefix(parts.count / 2))),
                               .init(reveals: Array(parts.dropFirst(parts.count / 2)))])
}

@Suite struct LayoutTests {
    let wide = CGRect(x: 100, y: 100, width: 640, height: 400)
    let tall = CGRect(x: 100, y: 100, width: 460, height: 700)

    func place(_ spec: DiagramSpec, in bounds: CGRect? = nil) -> Placed {
        DiagramLayout.place(spec, measure: fakeMeasure, in: bounds ?? wide)
    }

    func node(_ placed: Placed, _ id: String) -> Placed.Node { placed.nodes.first { $0.id == id }! }

    @Test(arguments: DiagramSpec.Layout.allCases)
    func everyTemplateLaysOutCleanly(layout: DiagramSpec.Layout) {
        for n in [3, 6, 12] {
            let placed = place(synthetic(layout, n), in: CGRect(x: 0, y: 0, width: 720, height: 480))
            #expect(placed.problems.isEmpty, "\(layout) with \(n): \(placed.problems)")
            #expect(placed.nodes.count == n)
            #expect(placed.scale >= DiagramLayout.smallest && placed.scale <= DiagramLayout.largest)
        }
    }

    @Test func aRowRunsLeftToRightInOneLine() {
        let placed = place(synthetic(.row, 3))
        let xs = (0..<3).map { node(placed, "n\($0)").frame.midX }
        #expect(xs == xs.sorted())
        #expect(Set((0..<3).map { node(placed, "n\($0)").frame.midY.rounded() }).count == 1)
    }

    @Test func aRowInATallRectBecomesAColumn() {
        let placed = place(synthetic(.row, 4), in: tall)
        #expect(placed.layout == .column)
        let ys = (0..<4).map { node(placed, "n\($0)").frame.midY }
        #expect(ys == ys.sorted(by: >))
    }

    @Test func aLongRowWrapsInsteadOfShrinkingPastLegible() {
        let placed = place(synthetic(.row, 12))
        #expect(Set(placed.nodes.map { $0.frame.midY.rounded() }).count > 1)
        #expect(placed.problems.isEmpty)
    }

    @Test func aCycleStartsAtTheTopAndRunsClockwise() {
        let placed = place(synthetic(.cycle, 5))
        let top = placed.nodes.max { $0.frame.midY < $1.frame.midY }!
        #expect(top.id == "n0")
        #expect(node(placed, "n1").frame.midX > top.frame.midX)
        #expect(node(placed, "n4").frame.midX < top.frame.midX)
    }

    @Test func theHubIsTheBusiestNodeInTheMiddle() {
        var spec = synthetic(.hub, 6)
        spec.nodes.swapAt(0, 3)
        let placed = place(spec)
        let centre = CGPoint(x: placed.frame.midX, y: placed.frame.midY)
        let hub = node(placed, "n0").frame
        #expect(hub.contains(centre) || hypot(hub.midX - centre.x, hub.midY - centre.y) < 30)
    }

    @Test func aTreeHangsDownInATallRectAndRunsRightInAWideOne() {
        let spec = synthetic(.tree, 7)
        let down = place(spec, in: tall)
        #expect(node(down, "n0").frame.midY > node(down, "n1").frame.midY)
        #expect(node(down, "n1").frame.midY > node(down, "n3").frame.midY)
        let across = place(spec, in: wide)
        #expect(node(across, "n0").frame.midX < node(across, "n1").frame.midX)
        #expect(node(across, "n1").frame.midX < node(across, "n3").frame.midX)
    }

    @Test func aTreeSurvivesACycle() {
        var spec = synthetic(.tree, 4)
        spec.edges.append(.init(from: "n3", to: "n0"))
        let placed = place(spec)
        #expect(placed.problems.isEmpty, "\(placed.problems)")
    }

    @Test func edgesStopShortOfBothNodes() {
        let placed = place(synthetic(.row, 3))
        for edge in placed.edges {
            let (from, to) = (node(placed, edge.from), node(placed, edge.to))
            let (start, end) = (edge.shaft.first!, edge.shaft.last!)
            #expect(!from.outline.contains(start) && !to.outline.contains(end))
            #expect(distance(start, to: from.frame) < 12)
            #expect(distance(end, to: to.frame) < 12)
            #expect(distance(end, to: to.frame) > 2)
        }
    }

    @Test func edgesBothWaysBowApart() {
        var spec = synthetic(.row, 2, labelled: false)
        spec.edges.append(.init(from: "n1", to: "n0"))
        let placed = place(spec)
        let middles = placed.edges.map { $0.shaft[$0.shaft.count / 2].y }
        #expect(abs(middles[0] - middles[1]) > 10)
    }

    @Test func anEdgeBendsAroundANodeInItsWay() {
        let spec = DiagramSpec(layout: .row, nodes: ["a", "b", "c"].map { .init(id: $0, label: $0.uppercased()) },
                               edges: [.init(from: "a", to: "b"), .init(from: "b", to: "c"), .init(from: "a", to: "c")],
                               beats: [.init(reveals: ["a", "b", "c", "a>b", "b>c", "a>c"])])
        let placed = place(spec)
        let b = node(placed, "b")
        let around = placed.edges.first { $0.id == "a>c" }!
        #expect(!around.shaft.contains { b.frame.insetBy(dx: -2, dy: -2).contains($0) })
        #expect(placed.problems.isEmpty, "\(placed.problems)")
    }

    @Test func edgeLabelsKeepClearOfNodesAndArrows() {
        let placed = place(synthetic(.hub, 6))
        let label = try! #require(placed.edges.compactMap(\.label).first)
        #expect(!placed.nodes.contains { $0.frame.intersects(label.frame) })
        #expect(!placed.edges.contains { $0.shaft.contains(where: label.frame.contains) })
    }

    @Test func fitShrinksNoFurtherThanLegibleAndNeverBlowsUp() {
        let crowded = place(synthetic(.grid, 12), in: CGRect(x: 0, y: 0, width: 200, height: 150))
        #expect(crowded.scale == DiagramLayout.smallest)
        let roomy = place(synthetic(.row, 2), in: CGRect(x: 0, y: 0, width: 3000, height: 2000))
        #expect(roomy.scale == DiagramLayout.largest)
        #expect(node(roomy, "n0").label.style.size == Lettering.label.size * DiagramLayout.largest)
    }

    @Test func theAuditFindsWhatWentWrong() {
        var placed = place(synthetic(.row, 3))
        #expect(placed.problems.isEmpty)
        placed.nodes[1].frame = placed.nodes[0].frame.offsetBy(dx: 10, dy: 0)
        #expect(placed.problems.contains(.overlap("n0", "n1")))
        placed.nodes[1].frame.origin.x += 10_000
        #expect(placed.problems.contains(.outside("n1")))
    }

    @Test func aCardHugsItsDiagramUnderTheTitle() {
        let paper = CGRect(x: 200, y: 200, width: 360, height: 240)
        let card = DiagramLayout.card(title: "How a cache read works", spec: synthetic(.row, 3), measure: fakeMeasure,
                                      paper: paper)
        #expect(card.problems.isEmpty, "\(card.problems)")
        #expect(card.paper.contains(card.diagram.frame))
        #expect(card.paper.contains(card.title.frame))
        #expect(card.title.frame.minY > card.diagram.frame.maxY)
        #expect(abs(card.paper.midX - paper.midX) < 1 && abs(card.paper.midY - paper.midY) < 1)
    }

    @Test func aCardGrowsWhenItsDiagramWillNotFitLegibly() {
        let paper = CGRect(x: 0, y: 0, width: 360, height: 240)
        let card = DiagramLayout.card(title: "Twelve services", spec: synthetic(.grid, 12), measure: fakeMeasure, paper: paper)
        #expect(card.problems.isEmpty, "\(card.problems)")
        #expect(card.paper.width > paper.width || card.paper.height > paper.height)
    }

    /// 2026-11-29: a card at the left edge grew around its centre and its title went off the screen.
    @Test func aCardThatGrowsAtTheEdgeStaysOnTheScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1200, height: 720)
        let within = CalmSpace.inner(screen)
        for paper in [CGRect(x: 24, y: 300, width: 360, height: 240), CGRect(x: 816, y: 456, width: 360, height: 240)] {
            let card = DiagramLayout.card(title: "Twelve services", spec: synthetic(.grid, 12), measure: fakeMeasure,
                                          paper: paper, within: within)
            #expect(card.paper.width > paper.width || card.paper.height > paper.height)
            #expect(within.insetBy(dx: -0.5, dy: -0.5).contains(card.paper), "\(card.paper)")
            #expect(card.problems.isEmpty, "\(card.problems)")
        }
    }

    @Test func aBigCardDrawsItsDiagramBig() {
        let paper = CGRect(x: 24, y: 24, width: 1152, height: 656)
        let normal = DiagramLayout.card(title: "Tea", spec: synthetic(.row, 3), measure: fakeMeasure, paper: paper)
        let full = DiagramLayout.card(title: "Tea", spec: synthetic(.row, 3), measure: fakeMeasure, paper: paper,
                                      largest: Card.Size.full.largest)
        #expect(normal.diagram.scale <= DiagramLayout.largest)
        #expect(full.diagram.scale > 1.5)
        #expect(full.problems.isEmpty, "\(full.problems)")
    }

    /// 2026-11-30: a full card showed the whole screen while its diagram was written, then shrank to a 432 pt column
    /// of four steps: the paper hugged the diagram and a column stayed a column on a wide screen.
    @Test func aBigCardKeepsItsPaperAndItsDiagramFillsIt() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let room = CalmSpace.inner(screen)
        for size in [Card.Size.large, .full] {
            let paper = CGRect(origin: CGPoint(x: room.midX, y: room.midY), size: .zero)
                .insetBy(dx: -CalmSpace.paper(beats: 4, size: size, on: screen).width / 2,
                         dy: -CalmSpace.paper(beats: 4, size: size, on: screen).height / 2)
            let card = DiagramLayout.card(title: "Amazon Nova System Design Overview", spec: synthetic(.column, 4),
                                          measure: fakeMeasure, paper: paper, within: room, largest: size.largest,
                                          keep: true)
            #expect(card.paper == paper, "\(size): \(card.paper)")
            #expect(card.diagram.frame.width > paper.width * 0.6, "\(size): \(card.diagram.frame)")
            #expect(card.problems.isEmpty, "\(card.problems)")
        }
        let normal = DiagramLayout.card(title: "Tea", spec: synthetic(.column, 4), measure: fakeMeasure,
                                        paper: CGRect(x: 200, y: 200, width: 360, height: 240))
        #expect(normal.diagram.layout == .column)
    }

    func distance(_ p: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - p.x, 0, p.x - rect.maxX), dy = max(rect.minY - p.y, 0, p.y - rect.maxY)
        return hypot(dx, dy)
    }
}

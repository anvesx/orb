import CoreGraphics
import CoreText
import Foundation
import OrbKit
import OrbUI

/// `cards.png`: every template at 3, 6 and 12 nodes, then the contract's examples. `cards-film.png`: one card beat by
/// beat. `calm.png`: a card placed in the calm part of a busy fake screen, beside the busy grid it was placed by.
/// Returns how many layout problems the audit found; the gallery fails on any.
@MainActor
func cardsSheet() throws -> Int {
    var problems = 0
    func audit(_ name: String, _ card: CardLayout) {
        for problem in card.problems { print("audit \(name): \(problem)") }
        problems += card.problems.count
    }
    try templateCards(audit)
    try beatFilm(audit)
    try calmScreen(audit)
    try liveCard()
    return problems
}

private let cardGround = CGColor(srgbRed: 0.93, green: 0.93, blue: 0.94, alpha: 1)

/// The paper the app puts down before the spec arrives.
private func estimatedPaper(beats: Int, centre: CGPoint) -> CGRect {
    let size = CalmSpace.paper(beats: beats)
    return CGRect(x: centre.x - size.width / 2, y: centre.y - size.height / 2, width: size.width, height: size.height)
}

@MainActor
private func cardLayers(_ card: CardLayout, id: String) -> InkLayers {
    let plan = CardInk.plan(card, card: id)
    return InkLayers(plan, timings: Timing.natural(plan), scale: scale)
}

// MARK: - Templates

private struct Sample {
    var name: String
    var title: String
    var spec: DiagramSpec
    var beats: Int
}

private func sample(_ layout: DiagramSpec.Layout, _ n: Int) -> Sample {
    typealias N = DiagramSpec.Node
    typealias E = DiagramSpec.Edge
    let shapes = DiagramSpec.Shape.allCases, tones = DiagramSpec.Tone.allCases
    func nodes(_ labels: [String], details: [Int: String] = [:], shape: (Int) -> DiagramSpec.Shape = { shapes[$0 % 6] })
        -> [N] {
        labels.prefix(n).enumerated().map { i, label in
            N(id: "n\(i)", label: label, shape: shape(i), tone: i % 4 == 1 ? tones[(i / 4) % 3 + 1] : .plain,
              detail: details[i] ?? "")
        }
    }
    let title: String
    var list: [N]
    var edges: [E]
    switch layout {
    case .row:
        title = "Where a request goes"
        list = nodes(["Browser", "CDN edge", "Load balancer", "API server", "Cache", "Database", "Replica", "Queue",
                      "Worker", "Email", "Audit log", "Backup"], details: [1: "static files", 4: "hit: answer now"])
        edges = (1..<n).map { E(from: "n\($0 - 1)", to: "n\($0)", label: $0 == 2 ? "miss" : $0 == 5 ? "read" : "") }
    case .column:
        title = "From commit to production"
        list = nodes(["Write code", "Open PR", "CI tests", "Review", "Merge", "Deploy staging", "Smoke tests",
                      "Deploy prod", "Watch metrics", "Alert", "Roll back", "Postmortem"],
                     details: [2: "lint, unit, e2e"]) { [.pill, .box, .diamond][$0 % 3] }
        edges = (1..<n).map { E(from: "n\($0 - 1)", to: "n\($0)", label: $0 == 3 ? "green" : "") }
    case .grid:
        title = "The services"
        list = nodes(["Auth", "Billing", "Search", "Email", "Storage", "Analytics", "Payments", "Profiles", "Feeds",
                      "Chat", "Uploads", "Admin"], details: [0: "tokens, sessions"])
        edges = n > 3 ? [E(from: "n0", to: "n1"), E(from: "n1", to: "n4", label: "invoices")] : [E(from: "n0", to: "n1")]
    case .cycle:
        title = "The build loop"
        list = nodes(["Idea", "Sketch", "Prototype", "Test", "Feedback", "Refine", "Build", "Ship", "Measure",
                      "Learn", "Plan", "Repeat"]) { _ in .pill }
        edges = (0..<n).map { E(from: "n\($0)", to: "n\(($0 + 1) % n)", label: $0 == 0 && n > 3 ? "draw it" : "") }
    case .hub:
        title = "Everything talks to the bus"
        list = nodes(["Event bus", "Orders", "Payments", "Shipping", "Inventory", "Email", "Search", "Fraud check",
                      "Analytics", "Loyalty", "Support", "Reports"], details: [0: "Kafka, 3 brokers"]) {
            $0 == 0 ? .drum : [.box, .pill, .ellipse, .note][$0 % 4]
        }
        edges = (1..<n).map { E(from: "n0", to: "n\($0)", label: $0 == 1 ? "order placed" : "") }
    case .tree:
        title = "How the router decides"
        list = nodes(["Router", "/api", "/web", "/users", "/orders", "/assets", "/pages", "list", "detail", "create",
                      "cancel", "images"], details: [0: "longest prefix wins"]) { $0 == 0 ? .diamond : $0 < 3 ? .pill : .box }
        edges = (1..<n).map { E(from: "n\(($0 - 1) / 2)", to: "n\($0)", label: $0 == 1 ? "JSON" : "") }
    }
    list[0].tone = .accent
    let parts = list.map(\.id) + edges.map(\.id)
    let third = max(1, parts.count / 3)
    let beats = [Array(parts.prefix(third)), Array(parts.dropFirst(third).prefix(third)), Array(parts.dropFirst(2 * third))]
    let spec = DiagramSpec(layout: layout, nodes: list, edges: edges, beats: beats.map(DiagramSpec.Reveal.init))
    return Sample(name: "\(layout) \(n)", title: title, spec: spec, beats: 3)
}

private func examples() throws -> [Sample] {
    struct File: Decodable {
        struct Valid: Decodable { var name: String; var beats: Int; var spec: DiagramSpec }
        var valid: [Valid]
    }
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../../contracts/scene-examples.json").standardizedFileURL
    return try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).valid.map {
        Sample(name: $0.name, title: $0.name.prefix(1).uppercased() + $0.name.dropFirst(), spec: $0.spec, beats: $0.beats)
    }
}

@MainActor
private func templateCards(_ audit: (String, CardLayout) -> Void) throws {
    let counts = [3, 6, 12]
    var rows: [[Sample]] = DiagramSpec.Layout.allCases.map { layout in counts.map { sample(layout, $0) } }
    rows.append(try examples())
    let cards = rows.map { row in
        row.map { s in
            DiagramLayout.card(title: s.title, spec: s.spec, measure: Text.measure,
                               paper: estimatedPaper(beats: s.beats + s.spec.nodes.count / 3, centre: .zero))
        }
    }
    let gap: CGFloat = 28, left: CGFloat = 110, top: CGFloat = 20
    let columns = (0..<counts.count).map { c in cards.compactMap { $0.count > c ? $0[c].paper.width : nil }.max()! }
    let heights = cards.map { $0.map(\.paper.height).max()! }
    let sheet = Sheet(CGSize(width: left + columns.reduce(0, +) + gap * CGFloat(columns.count),
                             height: top + heights.reduce(0, +) + gap * CGFloat(heights.count)), background: cardGround)
    var y = sheet.size.height - top
    for (r, row) in rows.enumerated() {
        y -= heights[r] + gap
        sheet.label(r < DiagramSpec.Layout.allCases.count ? "\(DiagramSpec.Layout.allCases[r])" : "examples",
                    at: CGPoint(x: 16, y: y + heights[r] - 18), size: 15, bold: true)
        var x = left
        for (c, s) in row.enumerated() {
            let card = cards[r][c]
            audit(s.name, card)
            let cell = CGRect(x: x, y: y, width: columns[c], height: heights[r])
            let origin = CGPoint(x: cell.midX - card.paper.midX, y: cell.maxY - card.paper.maxY)
            let layers = cardLayers(card, id: "c\(r)\(c)")
            layers.freeze(at: layers.duration + 1)
            sheet.ink(layers, at: origin, clip: card.paper.insetBy(dx: -4, dy: -4))
            sheet.label("\(s.spec.nodes.count) nodes, \(card.diagram.layout), scale \(String(format: "%.2f", card.diagram.scale))",
                        at: CGPoint(x: cell.minX, y: cell.minY - 14), size: 10, colour: CGColor(gray: 0.45, alpha: 1))
            x += columns[c] + gap
        }
    }
    try sheet.write("cards.png")
}

// MARK: - Beats

/// One beat after another, as the pacer would start them with no speech: the title, then each beat's parts drawn
/// naturally, a short breath between beats.
private func beatTimings(_ plan: InkPlan, card: String, beats: [[PartID]]) -> (timings: [Timing], spans: [ClosedRange<Double>]) {
    var timings = [Timing](repeating: Timing(start: 0, duration: 0), count: plan.pieces.count)
    var clock: Double = 0
    var spans: [ClosedRange<Double>] = []
    for group in [["title"]] + beats {
        let wanted = Set(group.map { "\(card)/\($0)" })
        let indices = plan.pieces.indices.filter { wanted.contains(plan.pieces[$0].part) }
        var part = plan
        part.pieces = indices.map { plan.pieces[$0] }
        let natural = Timing.natural(part)
        let start = clock
        for (i, t) in zip(indices, natural) { timings[i] = Timing(start: start + t.start, duration: t.duration) }
        clock = start + (natural.map { $0.start + $0.duration }.max() ?? 0)
        spans.append(start...clock)
        clock += 0.4
    }
    return (timings, spans)
}

@MainActor
private func beatFilm(_ audit: (String, CardLayout) -> Void) throws {
    let s = try examples()[0]
    let card = DiagramLayout.card(title: "How a cache read works", spec: s.spec, measure: Text.measure,
                                  paper: estimatedPaper(beats: s.beats, centre: .zero))
    audit("film", card)
    let plan = CardInk.plan(card, card: "c1")
    let (timings, spans) = beatTimings(plan, card: "c1", beats: s.spec.beats.map(\.reveals))
    let shares: [Double] = [0.25, 0.5, 0.75, 1]
    let cell = card.paper.insetBy(dx: -10, dy: -10).size
    let gap: CGFloat = 14, left: CGFloat = 110, top: CGFloat = 30
    let sheet = Sheet(CGSize(width: left + CGFloat(shares.count) * (cell.width + gap),
                             height: top + CGFloat(spans.count) * (cell.height + gap + 16)), background: cardGround)
    for (b, span) in spans.enumerated() {
        let y = sheet.size.height - top - CGFloat(b + 1) * (cell.height + gap + 16)
        let name = b == 0 ? "paper, title" : "beat \(b): \(s.spec.beats[b - 1].reveals.joined(separator: ", "))"
        sheet.label(b == 0 ? "title" : "beat \(b)", at: CGPoint(x: 16, y: y + cell.height - 18), size: 15, bold: true)
        for (k, share) in shares.enumerated() {
            let time = span.lowerBound + (span.upperBound - span.lowerBound) * share
            let x = left + CGFloat(k) * (cell.width + gap)
            let layers = InkLayers(plan, timings: timings, scale: scale)
            layers.freeze(at: time)
            let origin = CGPoint(x: x + cell.width / 2 - card.paper.midX, y: y + cell.height / 2 - card.paper.midY)
            sheet.ink(layers, at: origin, clip: card.paper.insetBy(dx: -6, dy: -6))
            sheet.label(String(format: "%@  %.0f%%  %.2f s", k == 0 ? name : "", share * 100, time),
                        at: CGPoint(x: x, y: y - 12), size: 10, colour: CGColor(gray: 0.45, alpha: 1))
        }
    }
    try sheet.write("cards-film.png")
}

// MARK: - Calm space

/// A 1280 × 800 desktop: menu bar, a document on the left, an editor at the bottom right, a quiet wallpaper above
/// it, the Dock. The pointer sits over the editor; the card is about the document.
private struct FakeScreen {
    let size = CGSize(width: 1280, height: 800)
    let document = CGRect(x: 40, y: 120, width: 560, height: 600)
    let editor = CGRect(x: 640, y: 96, width: 600, height: 330)
    let pointer = CGPoint(x: 900, y: 300)
    let topic = CGPoint(x: 330, y: 560)

    var dock: CGRect { CGRect(x: 360, y: 6, width: 560, height: 64) }
    var menu: CGRect { CGRect(x: 0, y: size.height - 26, width: size.width, height: 26) }

    func draw(in ctx: CGContext) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let wall = CGGradient(colorsSpace: space, colors: [CGColor(srgbRed: 0.36, green: 0.47, blue: 0.62, alpha: 1),
                                                           CGColor(srgbRed: 0.62, green: 0.56, blue: 0.66, alpha: 1)] as CFArray,
                              locations: [0, 1])!
        ctx.drawLinearGradient(wall, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
        for (kind, frame) in [(Page.Kind.document, document), (.editor, editor)] {
            ctx.saveGState()
            ctx.translateBy(x: frame.minX, y: frame.minY)
            ctx.clip(to: CGRect(origin: .zero, size: frame.size))
            Page.make(kind, size: frame.size).draw(in: ctx)
            ctx.restoreGState()
        }
        ctx.setFillColor(CGColor(gray: 0.97, alpha: 0.92))
        ctx.fill(menu)
        let font = CTFontCreateUIFontForLanguage(.system, 13, nil)!
        var x: CGFloat = 16
        for word in ["", "Preview", "File", "Edit", "View", "Go", "Tools", "Window", "Help"] {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: word, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
            ]))
            ctx.textPosition = CGPoint(x: x, y: menu.minY + 8)
            CTLineDraw(line, ctx)
            x += CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) + 18
        }
        ctx.setFillColor(CGColor(gray: 1, alpha: 0.35))
        ctx.addPath(CGPath(roundedRect: dock, cornerWidth: 18, cornerHeight: 18, transform: nil))
        ctx.fillPath()
        for k in 0..<9 {
            let hue = CGFloat(k) / 9
            ctx.setFillColor(CGColor(srgbRed: 0.5 + 0.4 * sin(hue * 6), green: 0.5 + 0.4 * sin(hue * 6 + 2),
                                     blue: 0.5 + 0.4 * sin(hue * 6 + 4), alpha: 1))
            ctx.fill(CGRect(x: dock.minX + 14 + CGFloat(k) * 60, y: dock.minY + 8, width: 48, height: 48))
        }
    }

    /// The screen as the app's frame would give it: grayscale at a quarter of the point size, row 0 at the top.
    func luma() -> (values: [Float], width: Int, height: Int) {
        let (w, h) = (Int(size.width / 4), Int(size.height / 4))
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.scaleBy(x: 0.25, y: 0.25)
        draw(in: ctx)
        let pixels = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h)
        return ((0..<(w * h)).map { Float(pixels[$0]) / 255 }, w, h)
    }

    /// What OCR would report: each line of the document and the editor.
    var textLines: [CGRect] {
        [(Page.Kind.document, document), (.editor, editor)].flatMap { kind, frame in
            Page.make(kind, size: frame.size).lines.filter { !$0.text.isEmpty }.map { line in
                CGRect(x: frame.minX + line.baseline.x, y: frame.minY + line.baseline.y - 4,
                       width: min(CGFloat(line.text.count) * 7, frame.width - line.baseline.x), height: 16)
            }
        }
    }
}

@MainActor
private func calmScreen(_ audit: (String, CardLayout) -> Void) throws {
    let screen = FakeScreen()
    let (values, w, h) = screen.luma()
    let grid = BusyGrid.measuring(luma: values, width: w, height: h, bounds: CGRect(origin: .zero, size: screen.size))
        .addingText(screen.textLines)
    let pointer = CGRect(x: screen.pointer.x - 60, y: screen.pointer.y - 60, width: 120, height: 120)
    let s = sample(.row, 6)
    let estimate = estimatedPaper(beats: s.beats, centre: .zero).size
    let found = CalmSpace.find(estimate, in: grid, avoid: [pointer, screen.menu, screen.dock], near: screen.topic)
    guard let found else { print("audit calm: no place for the card"); return }
    let card = DiagramLayout.card(title: s.title, spec: s.spec, measure: Text.measure, paper: found)
    audit("calm", card)

    let gap: CGFloat = 24
    let sheet = Sheet(CGSize(width: screen.size.width * 2 + gap * 3, height: screen.size.height + gap * 2 + 20),
                      background: cardGround)
    let left = CGPoint(x: gap, y: gap), right = CGPoint(x: gap * 2 + screen.size.width, y: gap)
    for origin in [left, right] {
        sheet.ctx.saveGState()
        sheet.ctx.translateBy(x: origin.x, y: origin.y)
        sheet.ctx.clip(to: CGRect(origin: .zero, size: screen.size))
        screen.draw(in: sheet.ctx)
        sheet.ctx.restoreGState()
    }
    let layers = cardLayers(card, id: "calm")
    layers.freeze(at: layers.duration + 1)
    sheet.ink(layers, at: left, clip: CGRect(origin: .zero, size: screen.size))

    let ctx = sheet.ctx
    ctx.saveGState()
    ctx.translateBy(x: right.x, y: right.y)
    for r in 0..<grid.rows {
        for c in 0..<grid.columns {
            ctx.setFillColor(CGColor(srgbRed: 0.9, green: 0.15, blue: 0.1, alpha: 0.6 * grid[c, r]))
            ctx.fill(CGRect(x: CGFloat(c) * grid.tile, y: CGFloat(r) * grid.tile, width: grid.tile, height: grid.tile))
        }
    }
    ctx.setLineWidth(3)
    ctx.setStrokeColor(CGColor(srgbRed: 0.1, green: 0.6, blue: 0.3, alpha: 1))
    ctx.stroke(found)
    ctx.setStrokeColor(CGColor(srgbRed: 0.1, green: 0.3, blue: 0.9, alpha: 1))
    ctx.strokeEllipse(in: pointer)
    ctx.fillEllipse(in: CGRect(x: screen.topic.x - 6, y: screen.topic.y - 6, width: 12, height: 12))
    ctx.restoreGState()
    sheet.label("card placed (paper hugs the diagram)", at: CGPoint(x: left.x, y: sheet.size.height - 18), size: 13, bold: true)
    sheet.label(String(format: "busy grid, calm rect (green, busyness %.2f), pointer (blue ring), topic (blue dot)",
                       grid.busyness(of: found)),
                at: CGPoint(x: right.x, y: sheet.size.height - 18), size: 13, bold: true)
    try sheet.write("calm.png")
}

// MARK: - The app's card layers

/// `cards-live.png`: one card's layers as the app drives them: the paper and title alone, the first beat, all three,
/// then a revision that adds a node, moves the others and drops an arrow.
@MainActor
private func liveCard() throws {
    let spec = try examples()[0].spec
    var revised = spec
    let first = revised.nodes[0].id
    revised.nodes.insert(.init(id: "cdn", label: "CDN", tone: .good), at: 1)
    revised.edges = revised.edges.filter { $0.from != first } + [.init(from: first, to: "cdn"), .init(from: "cdn", to: revised.nodes[2].id)]
    revised.beats[0].reveals = revised.beats[0].reveals.filter { !$0.hasPrefix(first + ">") } + ["cdn", "\(first)>cdn", "cdn>\(revised.nodes[2].id)"]
    let display = CGRect(x: 2000, y: -300, width: 760, height: 420)
    let paper = estimatedPaper(beats: spec.beats.count, centre: CGPoint(x: display.midX, y: display.midY))
    var card = Card.pending(title: "How a cache read works", about: "a cached read",
                            cues: spec.beats.indices.map { "beat \($0)" })
    let layers = CardLayers(id: "c1", card: card, paper: paper, display: display, scale: scale)
    var stills: [(String, Card)] = [("pending: paper and title", card)]
    card = card.drawing(spec)
    card.revealed = 1
    stills.append(("spec laid out, beat 1", card))
    card.revealed = spec.beats.count
    stills.append(("all beats", card))
    var next = card.drawing(revised)
    next.revealed = next.beats.count
    stills.append(("revised: CDN added", next))
    let gap: CGFloat = 16
    let sheet = Sheet(CGSize(width: CGFloat(stills.count) * (display.width + gap) + gap, height: display.height + 50),
                      background: cardGround)
    for (k, (name, state)) in stills.enumerated() {
        layers.update(state, reveals: [])
        layers.still()
        let x = gap + CGFloat(k) * (display.width + gap)
        sheet.ctx.saveGState()
        sheet.ctx.translateBy(x: x - display.minX, y: 10 - display.minY)
        sheet.ctx.clip(to: display)
        layers.root.render(in: sheet.ctx)
        sheet.ctx.restoreGState()
        sheet.label(name, at: CGPoint(x: x, y: display.height + 24), size: 14, bold: true)
    }
    print("cards-live: \(layers.shapeCount) shape layers")
    try sheet.write("cards-live.png")
}

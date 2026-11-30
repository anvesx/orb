import CoreGraphics

/// Templates that place a diagram's nodes (drawing-engine.md section 7.2), then its arrows and their labels, fitted
/// to the room it has. Pure: words are sized by the `Measure` it is given (`Text.measure` in the app).
public enum DiagramLayout {
    /// The size of `text` in a style, wrapped at a width.
    public typealias Measure = (String, Lettering, CGFloat) -> CGSize

    public static let labelWidth: CGFloat = 160
    public static let padding = CGSize(width: 12, height: 8)
    /// Between nodes side by side.
    public static let gap: CGFloat = 28
    /// Between nodes an arrow joins.
    public static let rankGap: CGFloat = 44
    /// Node labels shrink to 13 pt and no further; past that the card grows.
    public static let smallest: CGFloat = 13 / 16
    public static let largest: CGFloat = 1.1

    enum Arrangement: Equatable {
        /// In order along lines that snake back, across (a row) or down (a column).
        case lines(across: Bool, count: Int)
        case grid(columns: Int)
        case cycle
        case hub
        case tree(across: Bool)

        var layout: DiagramSpec.Layout {
            switch self {
            case .lines(let across, _): across ? .row : .column
            case .grid: .grid
            case .cycle: .cycle
            case .hub: .hub
            case .tree: .tree
            }
        }
    }

    /// The first arrangement, in order of preference (the template asked for, the orientation of the room, fewest
    /// wraps, a line of at least three), that stays legible in `bounds`, else the one that fits largest; a short row
    /// or column stays one line and the card grows; scaled between `smallest` and `largest` and centred in `bounds`.
    /// With `fill` (a big card's paper, which stays) a row or column turns to the room and the largest fit wins.
    public static func place(_ spec: DiagramSpec, measure: Measure, in bounds: CGRect,
                             largest: CGFloat = DiagramLayout.largest, fill: Bool = false) -> Placed {
        let options = arrangements(spec, bounds, fill: fill)
        let aspect = bounds.width / max(bounds.height, 1)
        func fit(_ size: CGSize) -> CGFloat {
            min(largest, bounds.width / max(size.width, 1), bounds.height / max(size.height, 1))
        }
        let fits = options.map { fit(draft(spec, $0, scale: 1, aspect: aspect, measure).size) }
        let best = fits.indices.max { fits[$0] < fits[$1] } ?? 0
        let pick = fill ? best : options.indices.first { fits[$0] >= smallest } ?? best
        var scale = min(max(fits[pick], smallest), largest)
        var sketch = draft(spec, options[pick], scale: scale, aspect: aspect, measure)
        let again = fit(sketch.size)
        if again < 1, scale > smallest {
            scale = max(scale * again, smallest)
            sketch = draft(spec, options[pick], scale: scale, aspect: aspect, measure)
        }
        let shift = CGPoint(x: bounds.midX - sketch.extent.midX, y: bounds.midY - sketch.extent.midY)
        let nodes = sketch.nodes.map { $0.moved(by: shift) }
        let edges = Edges.route(spec.edges, between: nodes, ring: options[pick] == .cycle ? bounds.centre : nil,
                                scale: scale)
        var placed = Placed(spec: spec, layout: options[pick].layout, scale: scale, bounds: bounds, nodes: nodes,
                            edges: edges)
        Labels.place(&placed, measure: measure)
        return placed
    }

    static func arrangements(_ spec: DiagramSpec, _ bounds: CGRect, fill: Bool = false) -> [Arrangement] {
        let n = spec.nodes.count
        let wide = bounds.width >= bounds.height
        let counts = (1...min(n, 4)).filter { $0 == 1 || (n + $0 - 1) / $0 >= 3 }
        switch spec.layout {
        case .row, .column:
            let across = fill || spec.layout == .row ? wide : false
            if n <= 5 { return fill ? [.lines(across: across, count: 1), .lines(across: !across, count: 1)]
                                    : [.lines(across: across, count: 1)] }
            return counts.map { .lines(across: across, count: $0) } + counts.map { .lines(across: !across, count: $0) }
        case .grid:
            let c = Int(Double(n).squareRoot().rounded(.up))
            return [c, c + 1, c - 1].filter { $0 >= 1 && $0 <= n }.map { .grid(columns: $0) }
        case .cycle: return [.cycle]
        case .hub: return [.hub]
        case .tree: return [.tree(across: wide), .tree(across: !wide)]
        }
    }

    // MARK: - Drafts

    /// A node sized and placed around the origin, before the diagram is centred.
    struct Box {
        var id: String
        var shape: DiagramSpec.Shape
        var tone: DiagramSpec.Tone
        var size: CGSize
        var label: Placed.Words
        var detail: Placed.Words?

        /// The node centred on `centre`, its words centred in the shape's interior.
        func node(at centre: CGPoint) -> Placed.Node {
            let frame = CGRect(x: centre.x - size.width / 2, y: centre.y - size.height / 2, width: size.width,
                               height: size.height)
            let inside = shape.interior(of: frame)
            let height = label.frame.height + (detail?.frame.height ?? 0)
            var top = inside.midY + height / 2
            var label = label, detail = detail
            label.frame.origin = CGPoint(x: inside.midX - label.frame.width / 2, y: top - label.frame.height)
            top -= label.frame.height
            if let d = detail { detail!.frame.origin = CGPoint(x: inside.midX - d.frame.width / 2, y: top - d.frame.height) }
            return Placed.Node(id: id, shape: shape, tone: tone, frame: frame, label: label, detail: detail)
        }
    }

    struct Draft {
        var nodes: [Placed.Node]
        var extent: CGRect { nodes.reduce(CGRect.null) { $0.union($1.frame) } }
        var size: CGSize { extent.size }
    }

    static func boxes(_ spec: DiagramSpec, scale s: CGFloat, _ measure: Measure) -> [Box] {
        let wrap = labelWidth * s
        let labelStyle = Lettering(size: Lettering.label.size * s)
        let detailStyle = Lettering(size: Lettering.detail.size * s)
        return spec.nodes.map { node in
            let label = measure(node.label, labelStyle, wrap)
            let detail = node.detail.isEmpty ? nil : measure(node.detail, detailStyle, wrap)
            let words = CGSize(width: max(label.width, detail?.width ?? 0), height: label.height + (detail?.height ?? 0))
            let pad = CGSize(width: padding.width * s, height: padding.height * s)
            return Box(id: node.id, shape: node.shape, tone: node.tone, size: node.shape.frame(holding: words, pad: pad),
                       label: Placed.Words(text: node.label, style: labelStyle, frame: CGRect(origin: .zero, size: label),
                                           wrap: wrap),
                       detail: detail.map { Placed.Words(text: node.detail, style: detailStyle,
                                                         frame: CGRect(origin: .zero, size: $0), wrap: wrap) })
        }
    }

    static func draft(_ spec: DiagramSpec, _ arrangement: Arrangement, scale s: CGFloat, aspect: CGFloat,
                      _ measure: Measure) -> Draft {
        let boxes = boxes(spec, scale: s, measure)
        let index = Dictionary(uniqueKeysWithValues: spec.nodes.enumerated().map { ($1.id, $0) })
        let links = spec.edges.compactMap { e in index[e.from].flatMap { a in index[e.to].map { (a, $0, e.label) } } }
        func edgeLabelWidth(_ label: String) -> CGFloat {
            label.isEmpty ? 0 : measure(label, Lettering(size: Lettering.detail.size * s), 120 * s).width
        }
        let centres: [CGPoint] = switch arrangement {
        case .lines(let across, let count):
            Templates.lines(boxes.map(\.size), across: across, count: count, scale: s, links: links.map {
                ($0.0, $0.1, across ? edgeLabelWidth($0.2) : 0)
            })
        case .grid(let columns):
            Templates.grid(boxes.map(\.size), columns: columns, gap: (links.isEmpty ? gap : rankGap) * s)
        case .cycle:
            Templates.ring(boxes.map(\.size), around: nil, links: links.map { ($0.0, $0.1) }, aspect: aspect, scale: s)
        case .hub:
            Templates.hub(boxes.map(\.size), links: links.map { ($0.0, $0.1) }, aspect: aspect, scale: s)
        case .tree(let across):
            Templates.tree(boxes.map(\.size), links: links.map { ($0.0, $0.1) }, across: across, scale: s,
                           labelRoom: across ? links.map { edgeLabelWidth($0.2) }.max() ?? 0 : 0)
        }
        return Draft(nodes: zip(boxes, centres).map { $0.node(at: $1) })
    }

    // MARK: - Cards

    public static let paperPadding: CGFloat = 20
    /// Room under the title, before the diagram.
    static let titleGap: CGFloat = 14

    /// A card on `paper`: the title at the top left, the diagram under it, the paper shrunk or grown around both and
    /// kept centred where it was put (section 7.4), but inside `within` (the room a card may use on its display): a
    /// card at an edge that grew went off the screen. `largest` lets a big card draw its diagram big; `keep` keeps
    /// its paper (a large or full card is what the person asked to see), the diagram filling the room under the title.
    public static func card(title: String, spec: DiagramSpec, measure: Measure, paper: CGRect, within: CGRect? = nil,
                            largest: CGFloat = DiagramLayout.largest, keep: Bool = false) -> CardLayout {
        let inner = paper.insetBy(dx: paperPadding, dy: paperPadding)
        let titleSize = measure(title, Lettering.title, inner.width)
        let band = titleSize.height + titleGap
        let room = CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: max(inner.height - band, 40))
        let placed = place(spec, measure: measure, in: room, largest: largest, fill: keep)
        let content = placed.frame
        var width = max(content.width, titleSize.width) + 2 * paperPadding
        var height = content.height + band + 2 * paperPadding
        if keep { (width, height) = (max(width, paper.width), max(height, paper.height)) }
        var final = CGRect(x: paper.midX - width / 2, y: paper.midY - height / 2, width: width, height: height)
        if let within {
            final.origin.x = width >= within.width ? within.minX : min(max(final.minX, within.minX), within.maxX - width)
            final.origin.y = height >= within.height ? within.maxY - height : min(max(final.minY, within.minY), within.maxY - height)
        }
        let below = CGRect(x: final.minX + paperPadding, y: final.minY + paperPadding,
                           width: width - 2 * paperPadding, height: height - band - 2 * paperPadding)
        var diagram = placed.translated(by: CGPoint(x: below.midX - content.midX, y: below.midY - content.midY))
        diagram.bounds = below
        return CardLayout(paper: final, title: self.title(title, on: final, measure: measure), diagram: diagram)
    }

    /// The title at the paper's top left.
    public static func title(_ title: String, on paper: CGRect, measure: Measure) -> Placed.Words {
        let wrap = paper.width - 2 * paperPadding
        let size = measure(title, Lettering.title, wrap)
        return Placed.Words(text: title, style: .title, frame: CGRect(x: paper.minX + paperPadding,
                                                                      y: paper.maxY - paperPadding - size.height,
                                                                      width: size.width, height: size.height), wrap: wrap)
    }
}

extension Card {
    /// The card on the paper calm space chose; nil while the writer works.
    public func layout(on paper: CGRect, within: CGRect? = nil,
                       measure: DiagramLayout.Measure = { Text.measure($0, $1, maxWidth: $2) }) -> CardLayout? {
        spec.map { DiagramLayout.card(title: title, spec: $0, measure: measure, paper: paper, within: within,
                                      largest: size.largest, keep: size != .normal) }
    }
}

/// A card's paper, title and diagram, in screen points with y up.
public struct CardLayout: Equatable, Sendable {
    public var paper: CGRect
    public var title: Placed.Words
    public var diagram: Placed

    public var problems: [Placed.Problem] {
        diagram.problems + (paper.insetBy(dx: -0.5, dy: -0.5).contains(title.frame) ? [] : [.outside("title")])
    }
}

extension Placed.Node {
    func moved(by d: CGPoint) -> Placed.Node {
        var out = self
        out.frame = frame.offsetBy(dx: d.x, dy: d.y)
        out.label.frame = label.frame.offsetBy(dx: d.x, dy: d.y)
        out.detail?.frame = detail?.frame.offsetBy(dx: d.x, dy: d.y) ?? .zero
        return out
    }
}

extension CGRect {
    var centre: CGPoint { CGPoint(x: midX, y: midY) }
}

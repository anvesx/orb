import CoreGraphics

/// A diagram laid out in points, y up (drawing-engine.md section 7): where every node, arrow and word goes.
public struct Placed: Equatable, @unchecked Sendable {  // CGPath is immutable
    /// A block of handwriting: `frame` is what `text` measured, wrapped at `wrap`, in `style`.
    public struct Words: Equatable, Sendable {
        public var text: String
        public var style: Lettering
        public var frame: CGRect
        public var wrap: CGFloat
    }

    public struct Node: Equatable, Sendable {
        public var id: String
        public var shape: DiagramSpec.Shape
        public var tone: DiagramSpec.Tone
        public var frame: CGRect
        public var label: Words
        public var detail: Words?

        /// The shape's border, clean: arrows stop at it and the audit tests against it.
        public var outline: CGPath { shape.path(in: frame) }
    }

    public struct Edge: Equatable, Sendable {
        public var from: String
        public var to: String
        /// The arrow's line from just outside `from` to just short of `to`, about every 2 pt.
        public var shaft: [CGPoint]
        public var label: Words?

        public var id: PartID { "\(from)>\(to)" }
    }

    public enum Problem: Equatable, Sendable, CustomStringConvertible {
        case overlap(PartID, PartID)
        case crosses(edge: PartID, node: PartID)
        /// An edge label on a node, another label or an arrow.
        case crowded(PartID)
        case outside(PartID)
        /// Words that do not fit inside their node.
        case clipped(PartID)
        /// Two nodes so close that no arrow fits between them.
        case short(PartID)

        public var description: String {
            switch self {
            case .overlap(let a, let b): "\(a) overlaps \(b)"
            case .crosses(let edge, let node): "\(edge) runs through \(node)"
            case .crowded(let edge): "label of \(edge) sits on something"
            case .outside(let part): "\(part) is outside its bounds"
            case .clipped(let part): "words of \(part) do not fit"
            case .short(let edge): "\(edge) is too short to draw"
            }
        }
    }

    public var spec: DiagramSpec
    /// The template as drawn: a row in a tall rect is drawn as a column.
    public var layout: DiagramSpec.Layout
    /// Node and word sizes over the sizes at 1 (section 7.4).
    public var scale: CGFloat
    /// Where the diagram was asked to fit.
    public var bounds: CGRect
    public var nodes: [Node]
    public var edges: [Edge]

    /// Everything drawn: nodes, arrows and labels.
    public var frame: CGRect {
        var all = nodes.reduce(CGRect.null) { $0.union($1.frame) }
        for edge in edges {
            for p in edge.shaft { all = all.union(CGRect(origin: p, size: .zero)) }
            if let label = edge.label { all = all.union(label.frame) }
        }
        return all
    }

    /// Overlaps, words that spill, arrows through nodes and labels on things (section 7.4). The gallery fails on
    /// any; the app logs them.
    public var problems: [Problem] {
        var out: [Problem] = []
        let room = bounds.insetBy(dx: -0.5, dy: -0.5)
        for (i, a) in nodes.enumerated() {
            for b in nodes[(i + 1)...] where a.frame.intersects(b.frame) { out.append(.overlap(a.id, b.id)) }
            if !room.contains(a.frame) { out.append(.outside(a.id)) }
            let inside = a.frame.insetBy(dx: -0.5, dy: -0.5)
            if !inside.contains(a.label.frame) || !(a.detail.map { inside.contains($0.frame) } ?? true) {
                out.append(.clipped(a.id))
            }
        }
        let labels = edges.compactMap { edge in edge.label.map { (edge.id, $0.frame) } }
        for edge in edges {
            if arcLengths(edge.shaft).last ?? 0 < 8 { out.append(.short(edge.id)) }
            for node in nodes where node.id != edge.from && node.id != edge.to {
                if edge.shaft.contains(where: node.frame.contains) { out.append(.crosses(edge: edge.id, node: node.id)) }
            }
            guard let label = edge.label?.frame else { continue }
            if !room.contains(label) { out.append(.outside(edge.id)) }
            let onNode = nodes.contains { $0.frame.intersects(label) }
            let onLabel = labels.contains { $0.0 != edge.id && $0.1.intersects(label) }
            let onArrow = edges.contains { $0.shaft.contains(where: label.contains) }
            if onNode || onLabel || onArrow { out.append(.crowded(edge.id)) }
        }
        return out
    }

    func translated(by d: CGPoint) -> Placed {
        var out = self
        func move(_ words: inout Words) { words.frame = words.frame.offsetBy(dx: d.x, dy: d.y) }
        out.bounds = bounds.offsetBy(dx: d.x, dy: d.y)
        for i in out.nodes.indices {
            out.nodes[i].frame = out.nodes[i].frame.offsetBy(dx: d.x, dy: d.y)
            move(&out.nodes[i].label)
            if out.nodes[i].detail != nil { move(&out.nodes[i].detail!) }
        }
        for i in out.edges.indices {
            out.edges[i].shaft = out.edges[i].shaft.map { $0 + d }
            if out.edges[i].label != nil { move(&out.edges[i].label!) }
        }
        return out
    }
}

extension DiagramSpec.Shape {
    /// The frame that holds `words` (a label over its detail) with `pad` around them, inside this shape.
    func frame(holding words: CGSize, pad: CGSize) -> CGSize {
        let box = CGSize(width: words.width + 2 * pad.width, height: words.height + 2 * pad.height)
        switch self {
        case .box: return box
        case .note: return CGSize(width: box.width + pad.width, height: box.height)
        case .pill: return CGSize(width: box.width + box.height * 0.5, height: box.height)
        case .ellipse:
            return CGSize(width: max(box.width, (words.width + pad.width) * 1.42),
                          height: max(box.height, (words.height + pad.height) * 1.42))
        case .diamond:
            let share: CGFloat = 0.5
            return CGSize(width: (words.width + pad.width) / (1 - share), height: (words.height + pad.height) / share)
        case .drum:
            let lid = Self.lid(width: box.width)
            return CGSize(width: box.width, height: box.height + 3 * lid)
        }
    }

    /// Where the words sit inside a frame of this shape: centred, below a drum's lid.
    func interior(of frame: CGRect) -> CGRect {
        switch self {
        case .drum:
            let lid = Self.lid(width: frame.width)
            return CGRect(x: frame.minX, y: frame.minY + lid, width: frame.width, height: frame.height - 3 * lid)
        case .note:
            let fold = Self.fold(frame)
            return CGRect(x: frame.minX, y: frame.minY, width: frame.width - fold * 0.5, height: frame.height)
        default: return frame
        }
    }

    func path(in frame: CGRect) -> CGPath {
        switch self {
        case .box, .note: return CGPath(rect: frame, transform: nil)
        case .pill:
            let r = min(frame.height, frame.width) / 2
            return CGPath(roundedRect: frame, cornerWidth: r, cornerHeight: r, transform: nil)
        case .ellipse: return CGPath(ellipseIn: frame, transform: nil)
        case .diamond:
            let path = CGMutablePath()
            path.addLines(between: [CGPoint(x: frame.midX, y: frame.maxY), CGPoint(x: frame.maxX, y: frame.midY),
                                    CGPoint(x: frame.midX, y: frame.minY), CGPoint(x: frame.minX, y: frame.midY)])
            path.closeSubpath()
            return path
        case .drum:
            let lid = Self.lid(width: frame.width)
            let path = CGMutablePath()
            path.addRect(CGRect(x: frame.minX, y: frame.minY + lid, width: frame.width, height: frame.height - 2 * lid))
            path.addEllipse(in: CGRect(x: frame.minX, y: frame.maxY - 2 * lid, width: frame.width, height: 2 * lid))
            path.addEllipse(in: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 2 * lid))
            return path
        }
    }

    /// The half-height of a drum's elliptical lid.
    static func lid(width: CGFloat) -> CGFloat { min(max(width * 0.09, 5), 9) }

    /// The size of a note's folded corner.
    static func fold(_ frame: CGRect) -> CGFloat { min(14, frame.height * 0.35) }
}

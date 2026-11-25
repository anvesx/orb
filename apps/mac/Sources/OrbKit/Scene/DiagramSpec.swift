import Foundation

/// What the diagram writer returns (drawing-engine.md section 4.3). The same shape and the same limits as
/// `orb_agent/scene.py`; `contracts/scene-examples.json` runs through both.
public struct DiagramSpec: Codable, Equatable, Sendable {
    public enum Layout: String, Codable, Sendable, CaseIterable { case row, column, grid, cycle, hub, tree }
    public enum Shape: String, Codable, Sendable, CaseIterable { case box, pill, ellipse, diamond, drum, note }
    public enum Tone: String, Codable, Sendable, CaseIterable { case plain, accent, good, warn }

    public struct Node: Codable, Equatable, Sendable {
        public var id: String
        public var label: String
        public var shape: Shape
        public var tone: Tone
        public var detail: String

        public init(id: String, label: String, shape: Shape = .box, tone: Tone = .plain, detail: String = "") {
            (self.id, self.label, self.shape, self.tone, self.detail) = (id, label, shape, tone, detail)
        }
    }

    public struct Edge: Codable, Equatable, Sendable {
        public var from: String
        public var to: String
        public var label: String

        public var id: String { "\(from)>\(to)" }

        public init(from: String, to: String, label: String = "") {
            (self.from, self.to, self.label) = (from, to, label)
        }
    }

    public struct Reveal: Codable, Equatable, Sendable {
        public var reveals: [String]

        public init(reveals: [String]) { self.reveals = reveals }
    }

    public var layout: Layout
    public var nodes: [Node]
    public var edges: [Edge]
    public var beats: [Reveal]

    public init(layout: Layout, nodes: [Node], edges: [Edge], beats: [Reveal]) {
        (self.layout, self.nodes, self.edges, self.beats) = (layout, nodes, edges, beats)
    }

    public static let nodeRange = 2...12
    public static let maxEdges = 16
    public static let maxLabelWords = 4
    public static let maxLabelChars = 28
    public static let maxDetailWords = 8
    public static let maxID = 12

    public var parts: [String] { nodes.map(\.id) + edges.map(\.id) }
}

extension DiagramSpec {
    private static let idChars = Set("abcdefghijklmnopqrstuvwxyz0123456789_".unicodeScalars)

    private static func words(_ text: String) -> [String] {
        text.unicodeScalars.split(whereSeparator: { $0.properties.isWhitespace }).map { String(String.UnicodeScalarView($0)) }
    }

    private static func tooLong(_ label: String) -> Bool {
        words(label).count > maxLabelWords || label.unicodeScalars.count > maxLabelChars
    }

    private static func clamp(_ text: String, words count: Int, chars: Int? = nil) -> String {
        var out = words(text).prefix(count).joined(separator: " ")
        if let chars { out = String(String.UnicodeScalarView(out.unicodeScalars.prefix(chars))) }
        while let last = out.unicodeScalars.last, last.properties.isWhitespace { out.unicodeScalars.removeLast() }
        return out
    }

    /// What breaks the limits of section 4.3. Empty means the spec can be drawn as it is.
    public func problems(beats count: Int) -> [String] {
        var out: [String] = []
        if !Self.nodeRange.contains(nodes.count) { out.append("\(nodes.count) nodes, not 2 to 12") }
        if edges.count > Self.maxEdges { out.append("\(edges.count) edges, more than 16") }
        let ids = nodes.map(\.id)
        if Set(ids).count != ids.count { out.append("duplicate node ids") }
        for n in nodes {
            let scalars = n.id.unicodeScalars
            if scalars.isEmpty || scalars.count > Self.maxID || !scalars.allSatisfy(Self.idChars.contains) {
                out.append("node id \(n.id) is not 1 to 12 of a-z 0-9 _")
            }
            if Self.words(n.label).isEmpty { out.append("node \(n.id) has no label") }
            if Self.tooLong(n.label) { out.append("label of \(n.id) is too long") }
            if Self.words(n.detail).count > Self.maxDetailWords { out.append("detail of \(n.id) is too long") }
        }
        let known = Set(ids)
        let edgeIDs = edges.map(\.id)
        if Set(edgeIDs).count != edgeIDs.count { out.append("repeated edges") }
        for e in edges {
            if !known.contains(e.from) || !known.contains(e.to) { out.append("edge \(e.id) names a node that does not exist") }
            if e.from == e.to { out.append("edge \(e.id) goes from a node to itself") }
            if Self.tooLong(e.label) { out.append("label of edge \(e.id) is too long") }
        }
        if beats.count != count { out.append("\(beats.count) beats, not \(count)") }
        let wanted = Set(ids + edgeIDs)
        let seen = beats.flatMap(\.reveals)
        if Set(seen).count != seen.count { out.append("a part appears in more than one beat") }
        if !Set(seen).isSubset(of: wanted) { out.append("a beat reveals something that is not a part") }
        if !wanted.isSubset(of: Set(seen)) { out.append("a part is in no beat") }
        return out
    }

    private static func cleanID(_ raw: String) -> String {
        let mapped = raw.unicodeScalars.map { c -> Unicode.Scalar in
            let lower = ("A"..."Z").contains(c) ? Unicode.Scalar(c.value + 32)! : c
            return idChars.contains(lower) ? lower : "_"
        }
        return String(String.UnicodeScalarView(mapped.prefix(maxID)))
    }

    private static func unique(_ base: String, _ taken: Set<String>) -> String {
        if !base.isEmpty, !taken.contains(base) { return base }
        let stem = base.isEmpty ? "n" : base
        var k = 2
        while true {
            let suffix = String(k)
            let candidate = String(String.UnicodeScalarView(stem.unicodeScalars.prefix(maxID - suffix.count))) + suffix
            if !taken.contains(candidate) { return candidate }
            k += 1
        }
    }

    /// The spec forced inside its limits, or nil when fewer than 2 nodes are left. Ids are cleaned and made unique,
    /// labels and details cut, edges that dangle, loop or repeat dropped; beats keep only parts that exist, each in the
    /// first beat that names it, are padded or cut to `count`, and the parts no beat names join the last one.
    public func repaired(beats count: Int) -> DiagramSpec? {
        var fixedNodes: [Node] = []
        var partOf: [String: String] = [:]
        var taken = Set<String>()
        for raw in nodes.prefix(Self.nodeRange.upperBound) {
            let final = Self.unique(Self.cleanID(raw.id), taken)
            taken.insert(final)
            if partOf[raw.id] == nil { partOf[raw.id] = final }
            let label = Self.clamp(raw.label, words: Self.maxLabelWords, chars: Self.maxLabelChars)
            fixedNodes.append(Node(id: final, label: label.isEmpty ? final : label, shape: raw.shape, tone: raw.tone,
                                   detail: Self.clamp(raw.detail, words: Self.maxDetailWords)))
        }
        guard fixedNodes.count >= Self.nodeRange.lowerBound else { return nil }
        var fixedEdges: [Edge] = []
        var edgeIDs = Set<String>()
        for raw in edges {
            guard let a = partOf[raw.from], let b = partOf[raw.to], a != b else { continue }
            let edge = Edge(from: a, to: b, label: Self.clamp(raw.label, words: Self.maxLabelWords, chars: Self.maxLabelChars))
            if edgeIDs.contains(edge.id) || fixedEdges.count == Self.maxEdges { continue }
            edgeIDs.insert(edge.id)
            fixedEdges.append(edge)
            let key = "\(raw.from)>\(raw.to)"
            if partOf[key] == nil { partOf[key] = edge.id }
        }
        var out = [[String]](repeating: [], count: count)
        var seen = Set<String>()
        for (k, beat) in self.beats.prefix(count).enumerated() {
            for raw in beat.reveals {
                if let final = partOf[raw], !seen.contains(final) {
                    seen.insert(final)
                    out[k].append(final)
                }
            }
        }
        if count > 0 {
            out[count - 1] += (fixedNodes.map(\.id) + fixedEdges.map(\.id)).filter { !seen.contains($0) }
        }
        return DiagramSpec(layout: layout, nodes: fixedNodes, edges: fixedEdges, beats: out.map(Reveal.init))
    }
}

import CoreGraphics

/// Node centres for each template (drawing-engine.md section 7.2), given the nodes' sizes; y up, around the origin.
enum Templates {
    typealias Link = (from: Int, to: Int)

    /// In order along `count` lines that snake back, so the arrow from one line's end to the next line's start is
    /// short. Slots line up across lines; the gap after a slot widens for a labelled arrow across it.
    static func lines(_ sizes: [CGSize], across: Bool, count: Int, scale s: CGFloat,
                      links: [(from: Int, to: Int, labelWidth: CGFloat)]) -> [CGPoint] {
        let n = sizes.count
        let perLine = Int((Double(n) / Double(count)).rounded(.up))
        func slot(_ i: Int) -> (line: Int, at: Int) {
            let line = i / perLine, j = i % perLine
            return (line, line % 2 == 0 ? j : perLine - 1 - j)
        }
        let along = sizes.map { across ? $0.width : $0.height }
        let side = sizes.map { across ? $0.height : $0.width }
        let lineCount = (n + perLine - 1) / perLine
        var slotExtent = [CGFloat](repeating: 0, count: perLine)
        var lineExtent = [CGFloat](repeating: 0, count: lineCount)
        for i in 0..<n {
            let (line, at) = slot(i)
            slotExtent[at] = max(slotExtent[at], along[i])
            lineExtent[line] = max(lineExtent[line], side[i])
        }
        var gapAfter = [CGFloat](repeating: (links.isEmpty ? DiagramLayout.gap : DiagramLayout.rankGap) * s,
                                 count: perLine)
        for link in links where link.labelWidth > 0 {
            let (a, b) = (slot(link.from), slot(link.to))
            guard a.line == b.line, abs(a.at - b.at) == 1 else { continue }
            gapAfter[min(a.at, b.at)] = max(gapAfter[min(a.at, b.at)], link.labelWidth + 24 * s)
        }
        var slotCentre: [CGFloat] = [], cursor: CGFloat = 0
        for k in 0..<perLine {
            slotCentre.append(cursor + slotExtent[k] / 2)
            cursor += slotExtent[k] + gapAfter[k]
        }
        var lineCentre: [CGFloat] = []
        cursor = 0
        for k in 0..<lineCount {
            lineCentre.append(cursor + lineExtent[k] / 2)
            cursor += lineExtent[k] + DiagramLayout.rankGap * s
        }
        return (0..<n).map { i in
            let (line, at) = slot(i)
            return across ? CGPoint(x: slotCentre[at], y: -lineCentre[line])
                          : CGPoint(x: lineCentre[line], y: -slotCentre[at])
        }
    }

    /// Row-major, `columns` wide, each column as wide as its widest node.
    static func grid(_ sizes: [CGSize], columns: Int, gap: CGFloat) -> [CGPoint] {
        let rows = (sizes.count + columns - 1) / columns
        var widths = [CGFloat](repeating: 0, count: columns), heights = [CGFloat](repeating: 0, count: rows)
        for (i, size) in sizes.enumerated() {
            widths[i % columns] = max(widths[i % columns], size.width)
            heights[i / columns] = max(heights[i / columns], size.height)
        }
        func centres(_ extents: [CGFloat]) -> [CGFloat] {
            var cursor: CGFloat = 0
            return extents.map { e in defer { cursor += e + gap }; return cursor + e / 2 }
        }
        let (xs, ys) = (centres(widths), centres(heights))
        return sizes.indices.map { CGPoint(x: xs[$0 % columns], y: -ys[$0 / columns]) }
    }

    /// Nodes evenly along an ellipse, the first at the top, clockwise, pushed out until neighbours an arrow joins
    /// are a rank gap apart and the rest a gap apart, and clear of `hub` by a rank gap. Of the ellipses tried, the
    /// one that fills a room of `aspect` (width over height) best.
    static func ring(_ sizes: [CGSize], around hub: CGSize?, links: [Link], aspect: CGFloat, scale s: CGFloat)
        -> [CGPoint] {
        let n = sizes.count
        let joined = Set(links.flatMap { [[$0.from, $0.to], [$0.to, $0.from]] }.map { "\($0[0])-\($0[1])" })
        func at(_ radius: CGFloat, _ squash: CGFloat) -> [CGPoint] {
            let steps = 360
            let ellipse = (0...steps).map { k -> CGPoint in
                let angle = CGFloat.pi / 2 - 2 * .pi * CGFloat(k) / CGFloat(steps)
                return CGPoint(x: radius * cos(angle), y: radius * squash * sin(angle))
            }
            let lengths = arcLengths(ellipse)
            let total = lengths.last!
            var along = (0..<n).map { total * CGFloat($0) / CGFloat(n) }
            for _ in 0..<3 {
                let room = along.indices.map { i -> CGFloat in
                    let p = Centreline.point(at: along[i], ellipse, lengths)
                    let t = (Centreline.point(at: min(along[i] + 1, total), ellipse, lengths) - p).unit
                    let across: CGFloat = abs(t.x) * sizes[i].width
                    let down: CGFloat = abs(t.y) * sizes[i].height
                    return across + down + DiagramLayout.gap * s
                }
                let steps: [CGFloat] = room.indices.map { i in (room[i] + room[(i + 1) % n]) / 2 }
                let sum = steps.reduce(0, +)
                var cursor: CGFloat = 0
                along = steps.map { step in defer { cursor += step * total / sum }; return cursor }
            }
            return along.map { Centreline.point(at: $0, ellipse, lengths) }
        }
        func rect(_ c: CGPoint, _ size: CGSize, _ margin: CGFloat) -> CGRect {
            CGRect(x: c.x - size.width / 2 - margin, y: c.y - size.height / 2 - margin,
                   width: size.width + 2 * margin, height: size.height + 2 * margin)
        }
        func clear(_ centres: [CGPoint]) -> Bool {
            for i in 0..<n {
                if let hub, rect(centres[i], sizes[i], 0).intersects(rect(.zero, hub, DiagramLayout.rankGap * s)) {
                    return false
                }
                for j in (i + 1)..<max(n, i + 1) {
                    let margin = (joined.contains("\(i)-\(j)") ? DiagramLayout.rankGap : DiagramLayout.gap) * s / 2
                    if rect(centres[i], sizes[i], margin).intersects(rect(centres[j], sizes[j], margin)) { return false }
                }
            }
            return true
        }
        var best: (centres: [CGPoint], fit: CGFloat)?
        for squash in stride(from: CGFloat(0.5), through: 1.0, by: 0.1) {
            var (low, high): (CGFloat, CGFloat) = (0, 40)
            while high < 8000, !clear(at(high, squash)) { (low, high) = (high, high * 2) }
            for _ in 0..<12 {
                let mid = (low + high) / 2
                if clear(at(mid, squash)) { high = mid } else { low = mid }
            }
            let centres = at(high, squash)
            let extent = zip(centres, sizes).reduce(CGRect.null) { $0.union(rect($1.0, $1.1, 0)) }
            let fit = min(aspect / extent.width, 1 / extent.height)
            if best.map({ fit > $0.fit }) ?? true { best = (centres, fit) }
        }
        return best!.centres
    }

    /// The node with the most arrows in the middle, the rest on a ring around it in their order.
    static func hub(_ sizes: [CGSize], links: [Link], aspect: CGFloat, scale s: CGFloat) -> [CGPoint] {
        var degree = [Int](repeating: 0, count: sizes.count)
        for link in links { degree[link.from] += 1; degree[link.to] += 1 }
        let centre = degree.indices.max { degree[$0] < degree[$1] || (degree[$0] == degree[$1] && $0 > $1) } ?? 0
        let others = sizes.indices.filter { $0 != centre }
        let ringIndex = Dictionary(uniqueKeysWithValues: others.enumerated().map { ($1, $0) })
        let ringLinks = links.compactMap { l in ringIndex[l.from].flatMap { a in ringIndex[l.to].map { (a, $0) } } }
        let ring = ring(others.map { sizes[$0] }, around: sizes[centre], links: ringLinks, aspect: aspect, scale: s)
        var out = [CGPoint](repeating: .zero, count: sizes.count)
        for (k, i) in others.enumerated() { out[i] = ring[k] }
        return out
    }

    /// Ranks by longest path from the roots (a cycle broken where a depth-first walk meets its own path), in order
    /// of first appearance, then barycenter sweeps; each node centred over what it links to. `across` runs ranks
    /// left to right instead of top down.
    static func tree(_ sizes: [CGSize], links: [Link], across: Bool, scale s: CGFloat, labelRoom: CGFloat) -> [CGPoint] {
        let n = sizes.count
        let dag = acyclic(n, links)
        var rank = [Int](repeating: 0, count: n)
        for _ in 0..<n { for (a, b) in dag where rank[b] < rank[a] + 1 { rank[b] = rank[a] + 1 } }
        let ranks = (rank.max() ?? 0) + 1
        var order = (0..<ranks).map { r in (0..<n).filter { rank[$0] == r } }
        let parents = (0..<n).map { v in dag.filter { $0.1 == v }.map(\.0) }
        let children = (0..<n).map { v in dag.filter { $0.0 == v }.map(\.1) }
        for sweep in 0..<4 {
            let down = sweep % 2 == 0
            for r in down ? Array(1..<max(ranks, 1)) : Array((0..<max(ranks - 1, 0)).reversed()) {
                var position = [Int: Double]()
                for (k, v) in order[r + (down ? -1 : 1)].enumerated() { position[v] = Double(k) }
                let current = Dictionary(uniqueKeysWithValues: order[r].enumerated().map { ($1, Double($0)) })
                func key(_ v: Int) -> Double {
                    let near = (down ? parents[v] : children[v]).compactMap { position[$0] }
                    return near.isEmpty ? current[v]! : near.reduce(0, +) / Double(near.count)
                }
                let movable = order[r].indices.filter { !(down ? parents : children)[order[r][$0]].isEmpty }
                let sorted = movable.map { order[r][$0] }.enumerated()
                    .sorted { (key($0.1), $0.0) < (key($1.1), $1.0) }.map(\.1)
                for (slot, v) in zip(movable, sorted) { order[r][slot] = v }
            }
        }
        let crossSize = sizes.map { across ? $0.height : $0.width }
        let mainSize = sizes.map { across ? $0.width : $0.height }
        let sep = DiagramLayout.gap * s
        var cross = [CGFloat](repeating: 0, count: n)
        func pack(_ r: Int, wanting want: (Int) -> CGFloat?) {
            let vs = order[r]
            var xs: [CGFloat] = []
            for (k, v) in vs.enumerated() {
                var x: CGFloat = 0
                if let last = xs.last {
                    let next: CGFloat = last + crossSize[vs[k - 1]] / 2 + sep + crossSize[v] / 2
                    x = max(want(v) ?? next, next)
                } else {
                    x = want(v) ?? 0
                }
                xs.append(x)
            }
            let wanted = vs.compactMap(want)
            var drift = (xs.first! + xs.last!) / 2
            if !wanted.isEmpty {
                let offsets: [CGFloat] = zip(vs, xs).compactMap { v, x in want(v).map { x - $0 } }
                drift = offsets.reduce(0, +) / CGFloat(wanted.count)
            }
            for (v, x) in zip(vs, xs) { cross[v] = x - drift }
        }
        func mean(_ vs: [Int]) -> CGFloat? { vs.isEmpty ? nil : vs.map { cross[$0] }.reduce(0, +) / CGFloat(vs.count) }
        for r in 0..<ranks { pack(r) { _ in nil } }
        for _ in 0..<2 {
            for r in 1..<max(ranks, 1) { pack(r) { mean(parents[$0]) } }
            for r in (0..<max(ranks - 1, 0)).reversed() { pack(r) { mean(children[$0]) } }
        }
        let rankGap = max(DiagramLayout.rankGap * s, labelRoom + 24 * s)
        var main = [CGFloat](), cursor: CGFloat = 0
        for r in 0..<ranks {
            let extent = order[r].map { mainSize[$0] }.max() ?? 0
            main.append(cursor + extent / 2)
            cursor += extent + rankGap
        }
        return (0..<n).map { v in across ? CGPoint(x: main[rank[v]], y: -cross[v]) : CGPoint(x: cross[v], y: -main[rank[v]]) }
    }

    /// The links with each back edge of a depth-first walk reversed, duplicates dropped.
    static func acyclic(_ n: Int, _ links: [Link]) -> [(Int, Int)] {
        var next = [[Int]](repeating: [], count: n)
        for l in links where l.from != l.to { next[l.from].append(l.to) }
        var state = [Int](repeating: 0, count: n)
        var out: [(Int, Int)] = []
        func walk(_ v: Int) {
            state[v] = 1
            for w in next[v] {
                if state[w] == 1 { out.append((w, v)); continue }
                out.append((v, w))
                if state[w] == 0 { walk(w) }
            }
            state[v] = 2
        }
        for v in 0..<n where state[v] == 0 { walk(v) }
        var seen = Set<String>()
        return out.filter { seen.insert("\($0.0)-\($0.1)").inserted }
    }
}

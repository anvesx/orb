import CoreGraphics
import CoreText
import Foundation
import OrbKit

/// A synthetic screen to judge ink in context: a background and real set text, y up, in points.
struct Page {
    enum Kind: String, CaseIterable { case document, editor, photo }

    struct Line {
        var text: String
        var font: CTFont
        var colour: CGColor
        var baseline: CGPoint
        /// Runs of a different colour, as (substring, colour): an editor's syntax colouring.
        var tints: [(String, CGColor)] = []
    }

    var kind: Kind
    var size: CGSize
    var lines: [Line]

    var ground: Ground { kind == .document ? .light : .dark }

    func draw(in ctx: CGContext) {
        ctx.saveGState()
        switch kind {
        case .document: drawDocument(ctx)
        case .editor: drawEditor(ctx)
        case .photo: drawPhoto(ctx)
        }
        for line in lines { draw(line, in: ctx) }
        ctx.restoreGState()
    }

    /// The rects of `fragments`, each found on a line after the previous one's: a phrase that wraps is given as its
    /// pieces on consecutive lines, as accessibility reports text.
    func rects(of fragments: [String]) -> [CGRect] {
        var from = 0
        return fragments.compactMap { fragment in
            for i in from..<lines.count {
                guard let range = lines[i].text.range(of: fragment) else { continue }
                from = i + 1
                return rect(of: range, in: lines[i])
            }
            return nil
        }
    }

    private func rect(of range: Range<String.Index>, in line: Line) -> CGRect {
        let ctLine = typeset(line)
        let utf16 = line.text.utf16
        let start = utf16.distance(from: utf16.startIndex, to: range.lowerBound)
        let end = utf16.distance(from: utf16.startIndex, to: range.upperBound)
        let x0 = CTLineGetOffsetForStringIndex(ctLine, start, nil)
        let x1 = CTLineGetOffsetForStringIndex(ctLine, end, nil)
        let ascent = CTFontGetAscent(line.font), descent = CTFontGetDescent(line.font)
        return CGRect(x: line.baseline.x + x0, y: line.baseline.y - descent, width: x1 - x0, height: ascent + descent)
    }

    private func typeset(_ line: Line) -> CTLine {
        let text = NSMutableAttributedString(string: line.text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): line.font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): line.colour,
        ])
        for (run, colour) in line.tints {
            var search = line.text.startIndex..<line.text.endIndex
            while let found = line.text.range(of: run, range: search) {
                text.addAttribute(NSAttributedString.Key(kCTForegroundColorAttributeName as String), value: colour,
                                  range: NSRange(found, in: line.text))
                search = found.upperBound..<line.text.endIndex
            }
        }
        return CTLineCreateWithAttributedString(text)
    }

    private func draw(_ line: Line, in ctx: CGContext) {
        ctx.textPosition = line.baseline
        CTLineDraw(typeset(line), ctx)
    }

    private func drawDocument(_ ctx: CGContext) {
        ctx.setFillColor(CGColor(srgbRed: 0.985, green: 0.98, blue: 0.97, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.setFillColor(CGColor(srgbRed: 0.93, green: 0.92, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: size.height - 26, width: size.width, height: 26))
        for (i, x) in [14.0, 30, 46].enumerated() {
            let grey = [0.85, 0.82, 0.8][i]
            ctx.setFillColor(CGColor(gray: grey, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: x, y: size.height - 18, width: 10, height: 10))
        }
    }

    private func drawEditor(_ ctx: CGContext) {
        ctx.setFillColor(CGColor(srgbRed: 0.117, green: 0.122, blue: 0.141, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.setFillColor(CGColor(srgbRed: 0.098, green: 0.102, blue: 0.118, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 38, height: size.height))
        let gutter = CTFontCreateWithName("Menlo" as CFString, 11, nil)
        for (n, line) in lines.enumerated() {
            draw(Line(text: String(format: "%2d", n + 12), font: gutter,
                      colour: CGColor(srgbRed: 0.42, green: 0.43, blue: 0.47, alpha: 1),
                      baseline: CGPoint(x: 12, y: line.baseline.y)), in: ctx)
        }
    }

    /// A dusk landscape with blur and grain, busy enough that a mark must hold its own over it.
    private func drawPhoto(_ ctx: CGContext) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let sky = CGGradient(colorsSpace: space, colors: [
            CGColor(srgbRed: 0.98, green: 0.62, blue: 0.38, alpha: 1),
            CGColor(srgbRed: 0.55, green: 0.33, blue: 0.52, alpha: 1),
            CGColor(srgbRed: 0.13, green: 0.16, blue: 0.32, alpha: 1),
        ] as CFArray, locations: [0, 0.45, 1])!
        ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: size.height * 0.35), end: CGPoint(x: 0, y: size.height),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        var rng = Grain(state: Seeds.of("photo"))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0.88, blue: 0.7, alpha: 0.9))
        ctx.fillEllipse(in: CGRect(x: size.width * 0.68, y: size.height * 0.38, width: 70, height: 70))
        for layer in 0..<3 {
            let shade = 0.08 + 0.07 * CGFloat(layer)
            ctx.setFillColor(CGColor(srgbRed: shade, green: shade * 0.9, blue: shade * 1.4, alpha: 1))
            ctx.move(to: CGPoint(x: 0, y: 0))
            var x: CGFloat = 0
            let base = size.height * (0.42 - 0.12 * CGFloat(layer))
            while x <= size.width + 30 {
                ctx.addLine(to: CGPoint(x: x, y: base + rng.unit() * 40 + 10 * sin(x / 37)))
                x += 18 + rng.unit() * 24
            }
            ctx.addLine(to: CGPoint(x: size.width, y: 0))
            ctx.fillPath()
        }
        for _ in 0..<2400 {
            let p = CGPoint(x: rng.unit() * size.width, y: rng.unit() * size.height)
            ctx.setFillColor(CGColor(gray: rng.unit() < 0.5 ? 0 : 1, alpha: 0.05 + rng.unit() * 0.06))
            ctx.fill(CGRect(x: p.x, y: p.y, width: 1.2, height: 1.2))
        }
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.28))
        ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height * 0.34))
    }
}

extension Page {
    static func make(_ kind: Kind, size: CGSize) -> Page {
        let top = size.height
        switch kind {
        case .document:
            let ink = CGColor(srgbRed: 0.13, green: 0.13, blue: 0.15, alpha: 1)
            let body = CTFontCreateUIFontForLanguage(.system, 14, nil)!
            let heading = CTFontCreateWithName("Georgia-Bold" as CFString, 21, nil)
            let text = ["A cache keeps the answers it has already computed,",
                        "so the second request for the same key returns in",
                        "microseconds instead of a round trip to the database.",
                        "When the data changes, the entry is invalidated and the",
                        "next read pays the full price once. Choose the expiry by",
                        "how stale an answer may be, not by how much memory",
                        "you have: a short TTL hides most consistency bugs."]
            return Page(kind: kind, size: size, lines:
                [Line(text: "How the cache works", font: heading, colour: ink, baseline: CGPoint(x: 28, y: top - 62))]
                + text.enumerated().map { i, line in
                    Line(text: line, font: body, colour: ink,
                         baseline: CGPoint(x: 28, y: top - 96 - CGFloat(i) * 23))
                })
        case .editor:
            let mono = CTFontCreateWithName("Menlo" as CFString, 12.5, nil)
            let plain = CGColor(srgbRed: 0.83, green: 0.84, blue: 0.86, alpha: 1)
            let keyword = CGColor(srgbRed: 0.98, green: 0.45, blue: 0.62, alpha: 1)
            let string = CGColor(srgbRed: 0.6, green: 0.85, blue: 0.5, alpha: 1)
            let type = CGColor(srgbRed: 0.45, green: 0.78, blue: 0.95, alpha: 1)
            let comment = CGColor(srgbRed: 0.45, green: 0.48, blue: 0.53, alpha: 1)
            let code = ["// Answers from memory when it can, else asks the store.",
                        "func value(for key: String) async throws -> Data {",
                        "    if let hit = cache[key], hit.expires > .now {",
                        "        return hit.data",
                        "    }",
                        "    let data = try await store.fetch(key)",
                        "    cache[key] = Entry(data: data, expires: .now + ttl)",
                        "    return data",
                        "}",
                        "",
                        "let ttl: Duration = .seconds(30)"]
            let tints: [(String, CGColor)] = [("func ", keyword), ("async ", keyword), ("throws ", keyword),
                                               ("if let ", keyword), ("return ", keyword), ("let ", keyword),
                                               ("try await ", keyword), ("String", type), ("Data", type),
                                               ("Entry", type), ("Duration", type), ("\"", string)]
            return Page(kind: kind, size: size, lines: code.enumerated().map { i, line in
                Line(text: line, font: mono, colour: line.hasPrefix("//") ? comment : plain,
                     baseline: CGPoint(x: 52, y: top - 34 - CGFloat(i) * 20), tints: line.hasPrefix("//") ? [] : tints)
            })
        case .photo:
            let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.95)
            let title = CTFontCreateUIFontForLanguage(.emphasizedSystem, 26, nil)!
            let body = CTFontCreateUIFontForLanguage(.system, 15, nil)!
            return Page(kind: kind, size: size, lines: [
                Line(text: "Edge caching, explained", font: title, colour: white, baseline: CGPoint(x: 30, y: top - 70)),
                Line(text: "Requests stop at the nearest point of presence", font: body, colour: white,
                     baseline: CGPoint(x: 30, y: top - 104)),
                Line(text: "and only a miss travels to the origin. Hit rates", font: body, colour: white,
                     baseline: CGPoint(x: 30, y: top - 127)),
                Line(text: "above 90% are normal for static assets.", font: body, colour: white,
                     baseline: CGPoint(x: 30, y: top - 150)),
                Line(text: "Read the guide  →", font: CTFontCreateUIFontForLanguage(.emphasizedSystem, 14, nil)!,
                     colour: white, baseline: CGPoint(x: 30, y: top - 196)),
            ])
        }
    }
}

/// SplitMix64, for the photo's grain.
struct Grain {
    var state: UInt64

    mutating func unit() -> CGFloat {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return CGFloat(Double((z ^ (z >> 31)) >> 11) / Double(1 << 53))
    }
}

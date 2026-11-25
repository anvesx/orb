import CoreGraphics
import Foundation
import OrbKit
import OrbUI

/// What each style marks on each page, as fragments `Page.rects(of:)` finds, and the note it carries. `to` is
/// `connect`'s second target.
struct Shown {
    var mark: Mark
    var target: [String]
    var to: [String] = []
    var note: String = ""
}

let shownMarks: [Page.Kind: [Mark: [Shown]]] = [
    .document: [
        .underline: [Shown(mark: .underline, target: ["a short TTL hides most consistency bugs."], note: "the rule")],
        .box: [Shown(mark: .box, target: ["microseconds"], note: "fast"), Shown(mark: .box, target: ["a short TTL"])],
        .marker: [Shown(mark: .marker, target: ["When the data changes, the entry is invalidated and the",
                                                 "next read pays the full price once."], note: "the catch")],
        .circle: [Shown(mark: .circle, target: ["microseconds"], note: "vs ms"), Shown(mark: .circle, target: ["TTL"])],
        .strike: [Shown(mark: .strike, target: ["not by how much memory"], note: "not this")],
        .arrow: [Shown(mark: .arrow, target: ["round trip"], note: "the slow part")],
        .connect: [Shown(mark: .connect, target: ["microseconds"], to: ["a short TTL"], note: "trade-off")],
        .number: [Shown(mark: .number, target: ["A cache keeps the answers it has already computed,"], note: "1"),
                  Shown(mark: .number, target: ["When the data changes, the entry is invalidated and the"], note: "2"),
                  Shown(mark: .number, target: ["you have: a short TTL hides most consistency bugs."], note: "3")],
        .check: [Shown(mark: .check, target: ["returns in"]), Shown(mark: .check, target: ["a short TTL"], note: "yes")],
        .cross: [Shown(mark: .cross, target: ["how much memory"], note: "no")],
        .frame: [Shown(mark: .frame, target: ["When the data changes, the entry is invalidated and the",
                                              "next read pays the full price once. Choose the expiry by"], note: "invalidation")],
        .spotlight: [Shown(mark: .spotlight, target: ["How the cache works"], note: "start here")],
    ],
    .editor: [
        .underline: [Shown(mark: .underline, target: ["try await store.fetch(key)"], note: "the miss")],
        .box: [Shown(mark: .box, target: ["30"], note: "seconds"), Shown(mark: .box, target: ["ttl"])],
        .marker: [Shown(mark: .marker, target: ["if let hit = cache[key], hit.expires > .now {", "return hit.data"],
                        note: "the hit")],
        .circle: [Shown(mark: .circle, target: ["30"], note: "too long?"), Shown(mark: .circle, target: ["cache[key]"])],
        .strike: [Shown(mark: .strike, target: ["expires: .now + ttl"], note: "old")],
        .arrow: [Shown(mark: .arrow, target: ["store.fetch(key)"], note: "network")],
        .connect: [Shown(mark: .connect, target: ["ttl)"], to: ["30"], note: "same value")],
        .number: [Shown(mark: .number, target: ["if let"], note: "1"), Shown(mark: .number, target: ["let data"], note: "2"),
                  Shown(mark: .number, target: ["cache[key] = Entry"], note: "3")],
        .check: [Shown(mark: .check, target: ["return hit.data"], note: "hit")],
        .cross: [Shown(mark: .cross, target: ["let ttl: Duration = .seconds(30)"], note: "too long")],
        .frame: [Shown(mark: .frame, target: ["if let hit = cache[key], hit.expires > .now {", "return hit.data", "}"],
                       note: "fast path")],
        .spotlight: [Shown(mark: .spotlight, target: ["let data = try await store.fetch(key)"], note: "here")],
    ],
    .photo: [
        .underline: [Shown(mark: .underline, target: ["Edge caching"], note: "CDN")],
        .box: [Shown(mark: .box, target: ["90%"], note: "typical"), Shown(mark: .box, target: ["origin."])],
        .marker: [Shown(mark: .marker, target: ["Requests stop at the nearest point of presence"], note: "the idea")],
        .circle: [Shown(mark: .circle, target: ["90%"], note: "hit rate")],
        .strike: [Shown(mark: .strike, target: ["only a miss travels"], note: "mostly")],
        .arrow: [Shown(mark: .arrow, target: ["Read the guide"], note: "more")],
        .connect: [Shown(mark: .connect, target: ["Edge caching"], to: ["origin."], note: "far apart")],
        .number: [Shown(mark: .number, target: ["Requests stop at the nearest point of presence"], note: "1"),
                  Shown(mark: .number, target: ["above 90% are normal for static assets."], note: "2")],
        .check: [Shown(mark: .check, target: ["static assets."], note: "cache these")],
        .cross: [Shown(mark: .cross, target: ["Edge caching, explained"])],
        .frame: [Shown(mark: .frame, target: ["Requests stop at the nearest point of presence",
                                              "and only a miss travels to the origin. Hit rates"], note: "summary")],
        .spotlight: [Shown(mark: .spotlight, target: ["above 90% are normal for static assets."], note: "the number")],
    ],
]

/// The page as pixels, to sample the ring around a target as the app samples a frame.
struct PageBitmap {
    let ctx: CGContext
    let size: CGSize

    init(_ page: Page) {
        size = page.size
        ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                        bytesPerRow: Int(size.width) * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        page.draw(in: ctx)
    }

    func luma(around rects: [CGRect]) -> CGFloat {
        let bounds = rects.reduce(CGRect.null) { $0.union($1) }
        let pixels = ctx.data!.assumingMemoryBound(to: UInt8.self)
        let samples = Contrast.ring(around: bounds).compactMap { p -> (CGFloat, CGFloat, CGFloat)? in
            let (x, y) = (Int(p.x), Int(size.height - 1 - p.y))
            guard (0..<Int(size.width)).contains(x), (0..<Int(size.height)).contains(y) else { return nil }
            let rgba = pixels + (y * ctx.bytesPerRow + x * 4)
            return (CGFloat(rgba[0]) / 255, CGFloat(rgba[1]) / 255, CGFloat(rgba[2]) / 255)
        }
        return Contrast.meanLuma(samples) ?? 0.5
    }
}

@MainActor
func markLayers(_ shown: Shown, id: String, on page: Page, bitmap: PageBitmap, avoiding: [CGRect]) -> InkLayers {
    let rects = page.rects(of: shown.target), to = page.rects(of: shown.to)
    let palette = Contrast.palette(speak, on: bitmap.luma(around: rects + to))
    let plan = MarkInk.plan(shown.mark, around: rects, to: to, note: shown.note, id: id, palette: palette,
                            within: CGRect(origin: .zero, size: page.size).insetBy(dx: 4, dy: 4), avoiding: avoiding)
    return InkLayers(plan, timings: Timing.natural(plan), scale: scale)
}

/// `marks.png`: every style on the three grounds, each with a note written beside it; `marks-1.png` to `marks-4.png`
/// are the same rows three at a time, big enough to judge a stroke.
@MainActor
func marksSheet() throws {
    let rows = Mark.allCases
    try marksPage(rows, name: "marks.png")
    for k in 0..<4 { try marksPage(Array(rows[(k * 3)..<(k * 3 + 3)]), name: "marks-\(k + 1).png") }
}

@MainActor
func marksPage(_ rows: [Mark], name: String) throws {
    let cell = CGSize(width: 560, height: 290), gap: CGFloat = 18, left: CGFloat = 96, top: CGFloat = 44
    let kinds = Page.Kind.allCases
    let sheet = Sheet(CGSize(width: left + CGFloat(kinds.count) * (cell.width + gap),
                             height: top + CGFloat(rows.count) * (cell.height + gap)))
    for (column, kind) in kinds.enumerated() {
        sheet.label(kind.rawValue, at: CGPoint(x: left + CGFloat(column) * (cell.width + gap), y: sheet.size.height - 28),
                    size: 15, bold: true)
    }
    for (row, mark) in rows.enumerated() {
        let y = sheet.size.height - top - CGFloat(row + 1) * (cell.height + gap) + gap
        sheet.label(mark.rawValue, at: CGPoint(x: 16, y: y + cell.height - 20), size: 15, bold: true)
        for (column, kind) in kinds.enumerated() {
            let origin = CGPoint(x: left + CGFloat(column) * (cell.width + gap), y: y)
            let page = Page.make(kind, size: cell)
            let bitmap = PageBitmap(page)
            sheet.page(page, at: origin)
            var avoiding = page.lines.flatMap { page.rects(of: [$0.text]) }
            for (n, shown) in (shownMarks[kind]?[mark] ?? []).enumerated() {
                let ink = markLayers(shown, id: "m-\(kind)-\(mark)-\(n)", on: page, bitmap: bitmap, avoiding: avoiding)
                ink.freeze(at: ink.duration + 1)
                sheet.ink(ink, at: origin, clip: CGRect(origin: .zero, size: cell))
                avoiding += ink.plan.pieces.filter { $0.brush != .plate }.map(\.outline.boundingBoxOfPath)
            }
        }
    }
    try sheet.write(name)
}

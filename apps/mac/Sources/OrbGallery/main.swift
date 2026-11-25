import CoreGraphics
import CoreText
import Foundation
import ImageIO
import OrbKit
import OrbUI
import UniformTypeIdentifiers

// Renders the ink through the real InkLayers into PNGs (drawing-engine.md section 10.4):
// `swift run orb-gallery [out-dir]`, default `.build/gallery`.

let out = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? ".build/gallery", isDirectory: true)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

let scale: CGFloat = 2
try Fonts.register(at: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../Resources/Fonts").standardizedFileURL)
let speak = InkColour(hex: 0xFF7A59)
let marks: [Mark] = [.underline, .box, .circle, .marker]

/// A drawing surface at `scale`, y up, in points.
@MainActor
struct Sheet {
    let ctx: CGContext
    let size: CGSize

    init(_ size: CGSize, background: CGColor = CGColor(srgbRed: 0.9, green: 0.9, blue: 0.91, alpha: 1)) {
        self.size = size
        ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                        bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.scaleBy(x: scale, y: scale)
        ctx.setFillColor(background)
        ctx.fill(CGRect(origin: .zero, size: size))
    }

    func page(_ page: Page, at origin: CGPoint) {
        ctx.saveGState()
        ctx.translateBy(x: origin.x, y: origin.y)
        ctx.clip(to: CGRect(origin: .zero, size: page.size))
        page.draw(in: ctx)
        ctx.restoreGState()
    }

    /// The layers as they render, placed with the page they were planned on.
    func ink(_ layers: InkLayers, at origin: CGPoint, clip: CGRect) {
        ctx.saveGState()
        ctx.translateBy(x: origin.x, y: origin.y)
        ctx.clip(to: clip)
        ctx.translateBy(x: layers.root.frame.minX, y: layers.root.frame.minY)
        layers.root.render(in: ctx)
        ctx.restoreGState()
    }

    func label(_ text: String, at point: CGPoint, size: CGFloat = 13, bold: Bool = false,
               colour: CGColor = CGColor(gray: 0.2, alpha: 1)) {
        let font = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, nil)!
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): colour,
        ]))
        ctx.textPosition = point
        CTLineDraw(line, ctx)
    }

    func write(_ name: String) throws {
        let url = out.appendingPathComponent(name)
        guard let image = ctx.makeImage(),
              let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(file, image, nil)
        guard CGImageDestinationFinalize(file) else { throw CocoaError(.fileWriteUnknown) }
        print("wrote \(url.path)")
    }
}

@MainActor
func layers(_ mark: Mark, _ rects: [CGRect], id: String, on page: Page) -> InkLayers {
    let plan = MarkInk.plan(mark, around: rects, id: id, ink: speak, ground: page.ground)
    return InkLayers(plan, timings: Timing.natural(plan), scale: scale)
}

/// Three targets per ground: a word, a phrase, and a passage that wraps.
let targets: [Page.Kind: [[String]]] = [
    .document: [["microseconds"], ["a short TTL"],
                ["When the data changes, the entry is invalidated and the", "next read pays the full price once."]],
    .editor: [["30"], ["try await store.fetch(key)"],
              ["if let hit = cache[key], hit.expires > .now {", "return hit.data"]],
    .photo: [["90%"], ["Edge caching"],
             ["Requests stop at the nearest point of presence", "and only a miss travels to the origin."]],
]

@MainActor
func marksSheet() throws {
    let cell = CGSize(width: 560, height: 290), gap: CGFloat = 18, left: CGFloat = 96, top: CGFloat = 44
    let kinds = Page.Kind.allCases
    let sheet = Sheet(CGSize(width: left + CGFloat(kinds.count) * (cell.width + gap),
                             height: top + CGFloat(marks.count) * (cell.height + gap)))
    for (column, kind) in kinds.enumerated() {
        sheet.label(kind.rawValue, at: CGPoint(x: left + CGFloat(column) * (cell.width + gap), y: sheet.size.height - 28),
                    size: 15, bold: true)
    }
    for (row, mark) in marks.enumerated() {
        let y = sheet.size.height - top - CGFloat(row + 1) * (cell.height + gap) + gap
        sheet.label(mark.rawValue, at: CGPoint(x: 16, y: y + cell.height - 20), size: 15, bold: true)
        for (column, kind) in kinds.enumerated() {
            let origin = CGPoint(x: left + CGFloat(column) * (cell.width + gap), y: y)
            let page = Page.make(kind, size: cell)
            sheet.page(page, at: origin)
            for (n, target) in targets[kind]!.enumerated() {
                let ink = layers(mark, page.rects(of: target), id: "m-\(kind)-\(mark)-\(n)", on: page)
                ink.freeze(at: ink.duration + 1)
                sheet.ink(ink, at: origin, clip: CGRect(origin: .zero, size: cell))
            }
        }
    }
    try sheet.write("marks.png")
}

func smallPage(_ text: [String], width: CGFloat = 250, height: CGFloat = 104) -> Page {
    let font = CTFontCreateUIFontForLanguage(.system, 14, nil)!
    let ink = CGColor(srgbRed: 0.13, green: 0.13, blue: 0.15, alpha: 1)
    return Page(kind: .document, size: CGSize(width: width, height: height), lines: text.enumerated().map { i, line in
        Page.Line(text: line, font: font, colour: ink, baseline: CGPoint(x: 26, y: height - 52 - CGFloat(i) * 22))
    })
}

@MainActor
func seedsSheet() throws {
    let cell = CGSize(width: 250, height: 104), gap: CGFloat = 12, left: CGFloat = 96, perRow = 6
    let page = smallPage(["The p99 latency is 340 ms today,", "down from 410 ms last week."])
    let shown: [(Mark, [String])] = [(.circle, ["340 ms"]), (.box, ["340 ms"]), (.underline, ["latency is 340 ms"])]
    let rows = shown.count * 2
    let sheet = Sheet(CGSize(width: left + CGFloat(perRow) * (cell.width + gap), height: 20 + CGFloat(rows) * (cell.height + gap)))
    for (m, (mark, target)) in shown.enumerated() {
        for seed in 0..<12 {
            let row = m * 2 + seed / perRow
            let origin = CGPoint(x: left + CGFloat(seed % perRow) * (cell.width + gap),
                                 y: sheet.size.height - 20 - CGFloat(row + 1) * (cell.height + gap) + gap)
            if seed == 0 { sheet.label(mark.rawValue, at: CGPoint(x: 16, y: origin.y + cell.height - 20), size: 15, bold: true) }
            sheet.page(page, at: origin)
            let ink = layers(mark, page.rects(of: target), id: "m\(seed)", on: page)
            ink.freeze(at: ink.duration + 1)
            sheet.ink(ink, at: origin, clip: CGRect(origin: .zero, size: cell))
        }
    }
    try sheet.write("seeds.png")
}

struct TimelineRow: Encodable {
    struct Piece: Encodable { var index: Int; var brush: String; var reveal: String; var start: Double; var duration: Double }
    var mark: String
    var erasing: Bool
    var duration: Double
    var frames: [Double]
    var pieces: [Piece]
}

@MainActor
func filmSheet() throws {
    let cell = CGSize(width: 250, height: 126), gap: CGFloat = 10, left: CGFloat = 120, steps = 8
    let page = smallPage(["Hit rates above 90% are normal", "for static assets, and a miss", "still costs a full trip."],
                         height: cell.height)
    let rows: [(Mark, [String], Bool)] = [
        (.circle, ["90%"], false), (.box, ["static assets"], false),
        (.underline, ["Hit rates above 90% are normal", "for static assets"], false),
        (.marker, ["for static assets, and a miss", "still costs a full trip."], false),
        (.circle, ["90%"], true),
    ]
    let sheet = Sheet(CGSize(width: left + CGFloat(steps) * (cell.width + gap),
                             height: 20 + CGFloat(rows.count) * (cell.height + gap + 18)))
    var timeline: [TimelineRow] = []
    for (r, (mark, target, erasing)) in rows.enumerated() {
        let y = sheet.size.height - 20 - CGFloat(r + 1) * (cell.height + gap + 18) + gap
        sheet.label(erasing ? "\(mark.rawValue), erase" : mark.rawValue, at: CGPoint(x: 12, y: y + cell.height - 20),
                    size: 14, bold: true)
        let probe = layers(mark, page.rects(of: target), id: "film-\(mark)", on: page)
        let erase = Timing.erasing(probe.plan)
        let total = erasing ? erase.map { $0.start + $0.duration }.max() ?? 0 : probe.duration
        let times = (0..<steps).map { total * Double($0) / Double(steps - 1) }
        for (k, time) in times.enumerated() {
            let origin = CGPoint(x: left + CGFloat(k) * (cell.width + gap), y: y)
            sheet.page(page, at: origin)
            let ink = layers(mark, page.rects(of: target), id: "film-\(mark)", on: page)
            ink.freeze(at: time, erasing: erasing)
            sheet.ink(ink, at: origin, clip: CGRect(origin: .zero, size: cell))
            sheet.label(String(format: "%.2f s", time), at: CGPoint(x: origin.x + 4, y: y - 14), size: 11)
        }
        let schedule = erasing ? erase : probe.timings
        timeline.append(TimelineRow(mark: mark.rawValue, erasing: erasing, duration: total, frames: times,
                                    pieces: zip(probe.plan.pieces, schedule).enumerated().map { i, entry in
            .init(index: i, brush: "\(entry.0.brush)", reveal: "\(entry.0.reveal)", start: entry.1.start,
                  duration: entry.1.duration)
        }))
    }
    try sheet.write("film.png")
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(timeline).write(to: out.appendingPathComponent("timeline.json"))
    print("wrote \(out.appendingPathComponent("timeline.json").path)")
}

try marksSheet()
try seedsSheet()
try filmSheet()
try fontsSheet()
if try cardsSheet() > 0 { exit(1) }

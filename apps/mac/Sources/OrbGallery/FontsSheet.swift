import CoreGraphics
import Foundation
import OrbKit
import OrbUI

/// `fonts.png`: each face at 13, 15, 18 and 24 pt, a bold title, Devanagari, step numbers and a wrapped note, on the
/// three grounds; then one note frozen mid-wipe.
@MainActor
func fontsSheet() throws {
    let cell = CGSize(width: 560, height: 520), gap: CGFloat = 18, left: CGFloat = 96, top: CGFloat = 44
    let wipeRow: CGFloat = 110
    let kinds = Page.Kind.allCases
    let sheet = Sheet(CGSize(width: left + CGFloat(kinds.count) * (cell.width + gap),
                             height: top + CGFloat(Lettering.Face.allCases.count) * (cell.height + gap) + wipeRow + gap))
    for (column, kind) in kinds.enumerated() {
        sheet.label(kind.rawValue, at: CGPoint(x: left + CGFloat(column) * (cell.width + gap), y: sheet.size.height - 28),
                    size: 15, bold: true)
    }
    for (row, face) in Lettering.Face.allCases.enumerated() {
        let y = sheet.size.height - top - CGFloat(row + 1) * (cell.height + gap) + gap
        sheet.label(face.rawValue, at: CGPoint(x: 16, y: y + cell.height - 20), size: 15, bold: true)
        for (column, kind) in kinds.enumerated() {
            let origin = CGPoint(x: left + CGFloat(column) * (cell.width + gap), y: y)
            let page = Page(kind: kind, size: cell, lines: [])
            sheet.page(page, at: origin)
            let colour = ink(on: page)
            let caption = kind == .document ? CGColor(gray: 0.45, alpha: 1) : CGColor(gray: 0.75, alpha: 1)
            var cursor = cell.height - 40
            func write(_ text: String, _ style: Lettering, note: String, maxWidth: CGFloat = 440) {
                sheet.label(note, at: CGPoint(x: origin.x + 12, y: origin.y + cursor - style.size), size: 10,
                            colour: caption)
                let plan = Text.ink(text, style, at: CGPoint(x: 96, y: cursor), maxWidth: maxWidth,
                                    id: "fonts/\(face)/\(note)", colour: colour)
                let layers = InkLayers(plan, timings: Timing.natural(plan), scale: scale)
                layers.freeze(at: layers.duration + 1)
                sheet.ink(layers, at: origin, clip: CGRect(origin: .zero, size: cell))
                cursor -= Text.measure(text, style, maxWidth: maxWidth).height + 6
            }
            for size: CGFloat in [13, 15, 18, 24] {
                write("Cache hit returns in 2 ms, a miss in 140", Lettering(face: face, size: size), note: "\(Int(size)) pt")
            }
            write("How the cache works", Lettering(face: face, size: 22, weight: .bold), note: "22 bold")
            write("कैश पहले देखो, फिर डेटाबेस से पूछो", Lettering(face: face, size: 18), note: "हिन्दी 18")
            write("① ask  ② check cache  ③ fetch  ④ store", Lettering(face: face, size: 16), note: "steps 16")
            write("1. ask   2. check   3. fetch   4. store", Lettering(face: face, size: 16), note: "1. 2. 16")
            write("0123456789  p99 340 ms  90%  x² → 2×", Lettering(face: face, size: 15), note: "digits 15")
            write("Only a miss travels to the origin, so the hit rate decides what users feel.",
                  Lettering(face: face, size: 15), note: "wrap 15", maxWidth: 260)
            write("Edge cache", Lettering(face: face, size: 13, weight: .light), note: "13 light")
        }
    }
    let note = "Only a miss travels to the origin."
    let style = Lettering(face: Lettering.hand, size: 18)
    let frames: [CGFloat] = [0.15, 0.35, 0.55, 0.75, 1]
    let frame = CGSize(width: (CGFloat(kinds.count) * (cell.width + gap) - gap - CGFloat(frames.count - 1) * gap)
                       / CGFloat(frames.count), height: wipeRow - 24)
    sheet.label("wipe", at: CGPoint(x: 16, y: frame.height - 6), size: 15, bold: true)
    for (k, share) in frames.enumerated() {
        let origin = CGPoint(x: left + CGFloat(k) * (frame.width + gap), y: 24)
        let page = Page(kind: .document, size: frame, lines: [])
        sheet.page(page, at: origin)
        let plan = Text.ink(note, style, at: CGPoint(x: 14, y: frame.height - 30), maxWidth: frame.width - 28,
                            id: "fonts/wipe", colour: ink(on: page))
        let layers = InkLayers(plan, timings: Timing.natural(plan), scale: scale)
        let time = layers.duration * Double(share)
        layers.freeze(at: time)
        sheet.ink(layers, at: origin, clip: CGRect(origin: .zero, size: frame))
        sheet.label(String(format: "%.2f s", time), at: CGPoint(x: origin.x + 4, y: 8), size: 11)
    }
    try sheet.write("fonts.png")
}

/// Stands in for `Contrast.ink` (DE-7): the companion's orange, darkened on a light ground.
private func ink(on page: Page) -> InkColour {
    page.ground == .light ? InkColour(hex: 0xC2410C) : speak
}

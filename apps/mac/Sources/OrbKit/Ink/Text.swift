import CoreGraphics
import CoreText
import Foundation

/// A face, size and weight for handwriting (drawing-engine.md section 5.4).
public struct Lettering: Equatable, Sendable {
    public enum Face: String, CaseIterable, Sendable { case kalam = "Kalam", caveat = "Caveat" }
    public enum Weight: Sendable { case light, regular, bold }

    /// orb's hand. The gallery's `fonts.png` compares the faces; switching is this one constant.
    public static let hand = Face.kalam

    public static let title = Lettering(size: 22, weight: .bold)
    public static let label = Lettering(size: 16)
    public static let detail = Lettering(size: 13)
    public static let note = Lettering(size: 15)

    public var face: Face
    public var size: CGFloat
    public var weight: Weight

    public init(face: Face = hand, size: CGFloat, weight: Weight = .regular) {
        (self.face, self.size, self.weight) = (face, size, weight)
    }

    /// Kalam ships three weights as files; Caveat is one variable file, 400 to 700.
    public var font: CTFont {
        switch face {
        case .kalam:
            let name = switch weight { case .light: "Kalam-Light"; case .regular: "Kalam-Regular"; case .bold: "Kalam-Bold" }
            return CTFontCreateWithName(name as CFString, size, nil)
        case .caveat:
            let wght = 0x7767_6874 as CFNumber
            let base = CTFontDescriptorCreateWithNameAndSize("Caveat-Regular" as CFString, size)
            let descriptor = CTFontDescriptorCreateCopyWithVariation(base, wght, weight == .bold ? 700 : 400)
            return CTFontCreateWithFontDescriptor(descriptor, size, nil)
        }
    }

    public var lineHeight: CGFloat {
        let font = font
        return (CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)).rounded(.up)
    }
}

/// Words as ink: measured and wrapped with Core Text, drawn as glyph outlines filled like strokes, so the gallery and
/// the live renderer share one path. Each glyph wanders off the baseline and tilts a little, seeded by the part's id,
/// so repeated letters do not look stamped. Glyphs the face lacks fall back through the system cascade.
public enum Text {
    static let wander: CGFloat = 0.6
    static let tilt: CGFloat = 0.8 * .pi / 180

    /// The size of `text` set in `style`, wrapped at `maxWidth`: the widest line by the number of lines.
    public static func measure(_ text: String, _ style: Lettering, maxWidth: CGFloat = .infinity) -> CGSize {
        let lines = typeset(text, style, maxWidth: maxWidth)
        return CGSize(width: lines.map(\.width).max() ?? 0, height: CGFloat(lines.count) * style.lineHeight)
    }

    /// `text` broken into lines no wider than `maxWidth`, at word boundaries where it can; `\n` always breaks.
    public static func lines(_ text: String, _ style: Lettering, maxWidth: CGFloat) -> [String] {
        typeset(text, style, maxWidth: maxWidth).map(\.text)
    }

    /// One piece per line, on the `words` layer, wiped in left to right. `topLeft` is the block's top-left corner,
    /// y up.
    public static func ink(_ text: String, _ style: Lettering, at topLeft: CGPoint, maxWidth: CGFloat = .infinity,
                           id: PartID, colour: InkColour) -> InkPlan {
        var rng = Seeded(Seeds.of(id, "words"))
        let ascent = CTFontGetAscent(style.font)
        let pieces = typeset(text, style, maxWidth: maxWidth).enumerated().map { i, line in
            let baseline = CGPoint(x: topLeft.x, y: topLeft.y - ascent - CGFloat(i) * style.lineHeight)
            return InkPiece(part: id, outline: outline(line.ctLine, at: baseline, &rng),
                            centreline: [baseline, CGPoint(x: baseline.x + line.width, y: baseline.y)],
                            brush: .hand, colour: colour, layer: .words,
                            reveal: .write(characters: line.text.count), glow: nil)
        }
        return InkPlan(pieces: pieces)
    }

    private struct Line {
        var text: String
        var ctLine: CTLine
        var width: CGFloat
    }

    private static func typeset(_ text: String, _ style: Lettering, maxWidth: CGFloat) -> [Line] {
        let font = style.font
        return text.components(separatedBy: "\n").flatMap { paragraph -> [Line] in
            let string = NSAttributedString(string: paragraph, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
            ])
            let typesetter = CTTypesetterCreateWithAttributedString(string)
            let utf16 = paragraph.utf16.count
            var (lines, start) = ([Line](), 0)
            repeat {
                let count = maxWidth.isFinite ? max(CTTypesetterSuggestLineBreak(typesetter, start, Double(maxWidth)), 1)
                                              : utf16 - start
                let ctLine = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
                let width = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil)
                    - CTLineGetTrailingWhitespaceWidth(ctLine))
                let range = NSRange(location: start, length: count)
                let piece = (paragraph as NSString).substring(with: range).trimmingCharacters(in: .whitespaces)
                lines.append(Line(text: piece, ctLine: ctLine, width: width))
                start += count
            } while start < utf16
            return lines
        }
    }

    private static func outline(_ line: CTLine, at baseline: CGPoint, _ rng: inout Seeded) -> CGPath {
        let path = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let font = attributes[kCTFontAttributeName as String] as! CTFont
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            var advances = [CGSize](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &positions)
            CTRunGetAdvances(run, CFRange(), &advances)
            for i in 0..<count {
                let (lift, turn) = (rng.next(wander), rng.next(tilt))
                guard let glyph = CTFontCreatePathForGlyph(font, glyphs[i], nil) else { continue }
                let middle = advances[i].width / 2
                let place = CGAffineTransform(translationX: -middle, y: 0)
                    .concatenating(CGAffineTransform(rotationAngle: turn))
                    .concatenating(CGAffineTransform(translationX: baseline.x + positions[i].x + middle,
                                                     y: baseline.y + positions[i].y + lift))
                path.addPath(glyph, transform: place)
            }
        }
        return path
    }
}

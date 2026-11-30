import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import OrbKit

@Suite struct TextTests {
    static let fonts = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Fonts")
    let ink = InkColour(hex: 0x4F7BFF)
    let label = Lettering(face: .kalam, size: 16, weight: .regular)

    init() throws { try Fonts.register(at: Self.fonts) }

    func plan(_ text: String, _ style: Lettering? = nil, id: String = "c1/cache", maxWidth: CGFloat = .infinity)
        -> InkPlan {
        Text.ink(text, style ?? label, at: CGPoint(x: 40, y: 300), maxWidth: maxWidth, id: id, colour: ink)
    }

    /// The share of a 1 pt grid the outline covers, so a reveal can be compared by how much ink shows.
    func area(_ path: CGPath, in bounds: CGRect) -> Int {
        let (w, h) = (Int(bounds.width.rounded(.up)) + 2, Int(bounds.height.rounded(.up)) + 2)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.translateBy(x: 1 - bounds.minX, y: 1 - bounds.minY)
        ctx.addPath(path)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fillPath()
        let pixels = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h)
        return (0..<(w * h)).reduce(0) { $0 + (pixels[$1] > 127 ? 1 : 0) }
    }

    @Test func registeringTwiceIsFineAndBothFacesResolveToThemselves() throws {
        try Fonts.register(at: Self.fonts)
        for face in Lettering.Face.allCases {
            for weight in [Lettering.Weight.light, .regular, .bold] {
                let font = Lettering(face: face, size: 15, weight: weight).font
                #expect(CTFontCopyFamilyName(font) as String == face.rawValue)
            }
        }
    }

    @Test func measuredWidthGrowsWithTheText() {
        let widths = ["cache", "cache hit", "cache hit rate 90%"].map { Text.measure($0, label).width }
        #expect(widths[0] > 0)
        #expect(widths[0] < widths[1] && widths[1] < widths[2])
        #expect(Text.measure("cache", Lettering(face: .kalam, size: 24, weight: .regular)).width > widths[0])
    }

    @Test func wrappingKeepsEveryLineInsideTheWidth() {
        let text = "Requests stop at the nearest point of presence and only a miss travels to the origin."
        let one = Text.measure(text, label)
        let lines = Text.lines(text, label, maxWidth: 160)
        #expect(lines.count >= 3)
        #expect(lines.joined(separator: " ") == text)
        #expect(lines.allSatisfy { Text.measure($0, label).width <= 160 })
        let wrapped = Text.measure(text, label, maxWidth: 160)
        #expect(wrapped.width <= 160)
        #expect(abs(wrapped.height - CGFloat(lines.count) * one.height) < 0.5)
        #expect(Text.lines("first\nsecond", label, maxWidth: 500) == ["first", "second"])
    }

    @Test func oneInkPiecePerLineOnTheWordsLayer() {
        let p = plan("Requests stop at the nearest point of presence.", maxWidth: 160)
        #expect(p.pieces.count == Text.lines("Requests stop at the nearest point of presence.", label, maxWidth: 160).count)
        for piece in p.pieces {
            #expect(piece.layer == .words && piece.brush == .hand && piece.glow == nil)
            #expect(piece.outline.boundingBoxOfPath.width <= 160 + 2)
        }
        let tops = p.pieces.map { $0.outline.boundingBoxOfPath.midY }
        #expect(zip(tops, tops.dropFirst()).allSatisfy { $0 > $1 }, "lines run downwards")
    }

    @Test func theSameIdDrawsTheSameLettersAndAnotherIdWandersDifferently() {
        let text = "mississippi 1 2 3"
        #expect(plan(text).pieces[0].outline == plan(text).pieces[0].outline)
        #expect(plan(text, id: "c2/cache").pieces[0].outline != plan(text).pieces[0].outline)
    }

    @Test func theWanderIsSmall() {
        let piece = plan("Hello").pieces[0]
        let size = Text.measure("Hello", label)
        let b = piece.outline.boundingBoxOfPath
        #expect(b.minX >= 40 - 2 && b.maxX <= 40 + size.width + 2)
        #expect(b.maxY <= 300 + 1 && b.minY >= 300 - size.height - 1)
    }

    @Test func latinDevanagariAndDigitsAllBecomeGlyphOutlines() {
        for face in Lettering.Face.allCases {
            let style = Lettering(face: face, size: 16, weight: .regular)
            for text in ["Edge caching", "कैश पहले जाँचो", "1. 2. 3. 0123456789"] {
                let piece = plan(text, style).pieces[0]
                let b = piece.outline.boundingBoxOfPath
                #expect(!piece.outline.isEmpty && b.width > 30 && b.height > 6, "\(face) \(text)")
            }
        }
    }

    @Test func aWipeOnlyEverShowsMoreInk() {
        let piece = plan("cache hit rate 90%").pieces[0]
        let bounds = piece.outline.boundingBoxOfPath
        let shown = stride(from: 0.0, through: 1.0, by: 0.1).map { area(piece.revealed(CGFloat($0)).outline, in: bounds) }
        #expect(shown.first == 0)
        #expect(zip(shown, shown.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(shown[5] > 0 && shown[5] < shown[10])
        #expect(shown[10] == area(piece.outline, in: bounds))
        let half = piece.revealed(0.5).outline.boundingBoxOfPath
        #expect(half.minX - bounds.minX < 2 && half.maxX < bounds.maxX - 10, "the wipe runs left to right")
    }

    @Test func wordsTakeLongerTheMoreLettersTheyHave() {
        let short = plan("a"), long = plan(String(repeating: "cache ", count: 20))
        #expect(Timing.natural(short)[0].duration == 0.35)
        #expect(abs(Timing.natural(plan("cache hit"))[0].duration - (0.3 + 0.028 * 9)) < 1e-9)
        #expect(Timing.natural(long)[0].duration == 1.4)
        let two = plan("first\nsecond")
        let t = Timing.natural(two)
        #expect(abs(t[1].start - t[0].duration * 0.7) < 1e-9)
    }
}

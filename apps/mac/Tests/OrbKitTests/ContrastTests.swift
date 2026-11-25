import CoreGraphics
import Testing
@testable import OrbKit

@Suite struct ContrastTests {
    let speak = InkColour(hex: 0xFF7A59)

    func hue(_ c: InkColour) -> CGFloat {
        let (high, low) = (max(c.red, c.green, c.blue), min(c.red, c.green, c.blue))
        guard high > low else { return 0 }
        let d = high - low
        let h: CGFloat = high == c.red ? (c.green - c.blue) / d : high == c.green ? 2 + (c.blue - c.red) / d : 4 + (c.red - c.green) / d
        return (h * 60 + 360).truncatingRemainder(dividingBy: 360)
    }

    @Test func lumaIsRelativeLuminanceFromBlackToWhite() {
        #expect(Contrast.luma(InkColour(hex: 0xFFFFFF)) == 1 && Contrast.luma(InkColour(hex: 0x000000)) == 0)
        #expect(abs(Contrast.luma(InkColour(hex: 0x777777)) - 0.184) < 0.01)
        #expect(Contrast.luma(InkColour(hex: 0x00FF00)) > Contrast.luma(InkColour(hex: 0xFF0000)))
    }

    @Test func aGroundIsLightAboveMidGreyAndDarkBelow() {
        #expect(Contrast.ground(0.9) == .light && Contrast.ground(0.3) == .light)
        #expect(Contrast.ground(0.1) == .dark && Contrast.ground(0.02) == .dark)
    }

    @Test func theCompanionsColourIsKeptWhereItAlreadyReads() {
        let page = Contrast.palette(speak, on: 0.92)
        #expect(page.stroke == speak && page.words == speak && page.ground == .light)
        #expect(Contrast.palette(speak, on: 0.02).stroke == speak)
    }

    @Test func wordsOnADarkGroundAreLightenedInTheSameHueUntilTheyRead() {
        let words = Contrast.palette(speak, on: 0.02).words
        #expect(Contrast.luma(words) - 0.02 >= 0.45 && words != speak)
        #expect(abs(hue(words) - hue(speak)) < 4)
    }

    @Test func strokesOnAGroundTooCloseToTheInkAreDarkenedOrLightenedAway() {
        for luma: CGFloat in [0.2, 0.3, 0.4, 0.55, 0.7, 0.1] {
            let p = Contrast.palette(speak, on: luma)
            #expect(abs(Contrast.luma(p.stroke) - luma) >= 0.2, "stroke on \(luma)")
            #expect(abs(Contrast.luma(p.words) - luma) >= (p.ground == .light ? 0.3 : 0.45), "words on \(luma)")
            #expect(abs(hue(p.stroke) - hue(speak)) < 4)
        }
    }

    @Test func aGreyInkGoesNearBlackOnLightAndWhiteOnDark() {
        let grey = InkColour(hex: 0x8A8A8A)
        #expect(Contrast.palette(grey, on: 0.9).stroke == InkColour(hex: 0x15171C))
        #expect(Contrast.palette(grey, on: 0.03).stroke == InkColour(hex: 0xFFFFFF))
    }

    @Test func theHighlighterChangesWithTheGround() {
        let light = Contrast.palette(speak, on: 0.9).highlighter, dark = Contrast.palette(speak, on: 0.03).highlighter
        #expect(light != dark && light.alpha > 0 && dark.alpha > 0)
    }

    @Test func theRingIsAnEightPointBandAroundTheRectNotItsInside() {
        let rect = CGRect(x: 100, y: 200, width: 60, height: 20)
        let ring = Contrast.ring(around: rect)
        #expect(!ring.isEmpty && ring.allSatisfy { !rect.contains($0) && rect.insetBy(dx: -8, dy: -8).contains($0) })
        #expect(ring.contains { $0.x < rect.minX } && ring.contains { $0.x > rect.maxX })
        #expect(ring.contains { $0.y < rect.minY } && ring.contains { $0.y > rect.maxY })
    }

    @Test func theMeanLumaOfSampledPixelsIsTheirAverageLuminance() {
        #expect(Contrast.meanLuma([(1, 1, 1), (0, 0, 0)]) == 0.5)
        #expect(Contrast.meanLuma([]) == nil)
    }
}

@Suite struct TelemetryTests {
    @Test func fieldsAreKeyValuePairsWithTheWordsKeptApart() {
        let (open, words) = Telemetry.line(["id": .name("m3"), "style": .name("box"), "ms": .number(12.345),
                                            "rects": .int(2), "note": .words("the cache")])
        #expect(open == "id=m3 style=box ms=12.3 rects=2" && words == "note=\"the cache\"")
    }

    @Test func anIntervalReturnsItsBodysValueAndTime() {
        let (value, ms) = Telemetry.draw.interval("ink.plan") { 41 + 1 }
        #expect(value == 42 && ms >= 0)
    }
}

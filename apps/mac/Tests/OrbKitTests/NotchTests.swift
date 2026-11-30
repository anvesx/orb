import CoreGraphics
import Foundation
import Testing
@testable import OrbKit

@Suite struct NotchTests {
    @Test func theNotchHidesUntilThePointerOrACallBringsItOut() {
        var n = Notch()
        #expect(n.state == .closed)
        n.apply(.call(true))
        #expect(n.state == .live)
        n.apply(.pointerEntered)
        #expect(n.state == .peek)
        n.apply(.pointerLeft)
        #expect(n.state == .live)
        n.apply(.call(false))
        #expect(n.state == .closed)
    }

    @Test func settingsStayOpenWhenThePointerLeavesAndCloseOnAClickOutside() {
        var n = Notch()
        n.apply(.pointerEntered)
        n.apply(.openSettings(.voice))
        n.apply(.pointerLeft)
        #expect(n.state == .settings(.voice))
        n.apply(.openSettings(.cursor))
        #expect(n.state == .settings(.cursor))
        n.apply(.closeSettings)
        #expect(n.state == .closed)  // the click was outside, so the pointer is too
    }

    /// A failure used to be one grey line on hover: missed by anyone not pointing at the notch.
    @Test func aFailureOpensThePeekWithoutThePointerAndSettingsStayOnTop() {
        var n = Notch()
        n.apply(.call(true))
        n.apply(.alert(true))
        #expect(n.state == .peek)
        n.apply(.alert(false))
        #expect(n.state == .live)
        n.apply(.alert(true))
        n.apply(.openSettings(.voice))
        #expect(n.state == .settings(.voice))
    }

    @Test func eachStateHasItsSize() {
        let notch = CGSize(width: 180, height: 32)
        #expect(Notch.size(of: .closed, notch: notch) == notch)
        #expect(Notch.size(of: .live, notch: notch) == CGSize(width: 180 + 2 * Notch.wing, height: 32))
        #expect(Notch.size(of: .peek, notch: notch).width == Notch.peekWidth)
        #expect(Notch.size(of: .settings(.general), notch: notch) == Notch.settingsSize)
    }

    @Test func theHardwareNotchIsBetweenTheTwoMenuBarAreas() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let g = NotchGeometry(screen: screen, safeTop: 32, left: CGRect(x: 0, y: 950, width: 666, height: 32),
                              right: CGRect(x: 846, y: 950, width: 666, height: 32), menuBar: 24)
        #expect(g.hardware && g.notch == CGRect(x: 666, y: 950, width: 180, height: 32))
        #expect(g.frame(for: CGSize(width: 520, height: 200)) == CGRect(x: 496, y: 782, width: 520, height: 200))
    }

    @Test func aScreenWithoutANotchGetsAVirtualOneAtTheTopCentre() {
        let screen = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let g = NotchGeometry(screen: screen, safeTop: 0, left: nil, right: nil, menuBar: 24)
        #expect(!g.hardware && g.notch == CGRect(x: -1920 + 960 - 100, y: 1056, width: 200, height: 24))
        #expect(g.hotZone(for: .closed).height == NotchGeometry.strip)  // only a thin strip wakes it
    }

    @Test func theHotZoneIsTheShapeWithAMargin() {
        let g = NotchGeometry(screen: CGRect(x: 0, y: 0, width: 1512, height: 982), safeTop: 32,
                              left: CGRect(x: 0, y: 950, width: 666, height: 32),
                              right: CGRect(x: 846, y: 950, width: 666, height: 32), menuBar: 24)
        let zone = g.hotZone(for: .peek)
        #expect(zone.contains(CGPoint(x: 756, y: 981)) && zone.contains(CGPoint(x: 756 + Notch.peekWidth / 2 + 4, y: 900)))
        #expect(!zone.contains(CGPoint(x: 100, y: 500)))
    }
}

@Suite struct AccentTests {
    @Test func theAccentIsTheInkOfMarksAndCards() {
        #expect(InkColour(Accent.tide) == InkColour(hex: 0x4C8DFF))
        #expect(CardInk.Palette.with(.moss).accent == InkColour(hex: Accent.moss.onPaper))
        #expect(CardInk.Palette.with(.ember) == .standard)  // today's look is the default
        #expect(Contrast.palette(InkColour(.saffron), on: 0.1).base == InkColour(.saffron))
    }

    @Test func oldSettingsKeepTheirVoiceAndGetTheDefaultAccent() throws {
        let old = #"{"serviceURL":"http://127.0.0.1:8100","geminiVoice":"Puck","geminiModel":"gemini-3.8-live"}"#
        let s = try JSONDecoder().decode(Settings.self, from: Data(old.utf8))
        #expect(s.voice == "Puck" && s.voiceModel == "gemini-3.8-live" && s.accent == .ember)
        let again = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s))
        #expect(again.voice == "Puck" && again.accent == .ember)
    }
}

import AppKit
import OrbKit
@preconcurrency import Vision

/// `ORB_DRAW_DEMO=1`: on launch, every mark style is drawn over whatever is on the main display (on lines of text
/// that Vision reads there, or on fixed spots without Screen Recording), then erased, so the reveal, settle and erase
/// can be watched without a call.
@MainActor
enum DrawDemo {
    static var wanted: Bool { ProcessInfo.processInfo.environment["ORB_DRAW_DEMO"] == "1" }

    static func run(on mac: MacScreen) async {
        guard let screen = NSScreen.main, let displayID = screen.displayID else { return }
        let frame = try? await mac.current()
        let seen = frame.flatMap { try? ScreenVision.read($0) }
        let spots = spots(seen, in: screen.frame)
        let renderer = CanvasRenderer(screen: screen)
        let window = overlay(screen, renderer)
        var shown: [Annotation] = []
        for (i, mark) in Mark.allCases.enumerated() {
            let spot = spots[i]
            let rects = [.underline, .marker, .strike, .check, .cross, .spotlight].contains(mark) ? [spot.line]
                : mark == .frame ? [spot.line, spots[(i + 1) % spots.count].line] : [spot.word]
            let to = mark == .connect ? Anchor.screen(displayID: displayID, rects: [spots[11].word], frameID: 0) : nil
            let luma = frame?.luma(around: rects + (to?.rects ?? []))
            shown.append(Annotation(id: "demo\(i)", kind: .mark(mark, to: to),
                                    anchor: .screen(displayID: displayID, rects: rects, frameID: frame?.id ?? 0),
                                    note: mark == .number ? "1" : mark.rawValue, luma: luma))
            renderer.render(shown, appearAfter: 0)
            try? await Task.sleep(for: .milliseconds(900))
        }
        try? await Task.sleep(for: .seconds(5))
        renderer.render([], appearAfter: 0)
        try? await Task.sleep(for: .seconds(1.5))
        window.close()
    }

    struct Spot {
        var line: CGRect
        var word: CGRect
    }

    /// Twelve lines spread down the screen, each with its first word; fixed spots where nothing was read.
    static func spots(_ seen: Seen?, in display: CGRect) -> [Spot] {
        var read: [Spot] = []
        for line in seen?.lines ?? [] where (12...90).contains(line.string.count) {
            let text = line.string
            let word = text.range(of: #"\S+"#, options: .regularExpression) ?? text.startIndex..<text.endIndex
            guard let whole = try? line.boundingBox(for: text.startIndex..<text.endIndex)?.boundingBox,
                  let first = try? line.boundingBox(for: word)?.boundingBox else { continue }
            read.append(Spot(line: ScreenMap.rect(vision: whole, display: display),
                             word: ScreenMap.rect(vision: first, display: display)))
        }
        let picked = read.count >= 12 ? (0..<12).map { read[$0 * read.count / 12] } : read
        let fixed = (0..<12).map { k in
            let line = CGRect(x: display.minX + display.width * (k % 2 == 0 ? 0.2 : 0.55),
                              y: display.maxY - display.height * (0.12 + 0.065 * CGFloat(k)), width: 260, height: 20)
            return Spot(line: line, word: CGRect(x: line.minX, y: line.minY, width: 70, height: line.height))
        }
        return picked + fixed.dropFirst(picked.count)
    }

    static func overlay(_ screen: NSScreen, _ renderer: CanvasRenderer) -> NSPanel {
        let window = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                             defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.setFrame(screen.frame, display: false)
        let root = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        root.wantsLayer = true
        root.layer?.addSublayer(renderer.root)
        window.contentView = root
        window.orderFrontRegardless()
        return window
    }
}

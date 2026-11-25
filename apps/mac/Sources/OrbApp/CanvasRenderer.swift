import AppKit
import OrbKit
import OrbUI
import QuartzCore

/// Draws the canvas's annotations that are on one display (drawing-engine.md section 6). It diffs by id: a new
/// annotation is planned in ink and drawn in, a gone one is undrawn backwards, an unchanged mark is left alone and a
/// card is brought to its state (its diagram, the beats revealed so far).
@MainActor
final class CanvasRenderer {
    static let speak: InkColour = {
        let c = NSColor(Theme.speak).usingColorSpace(.sRGB) ?? .orange
        return InkColour(red: c.redComponent, green: c.greenComponent, blue: c.blueComponent)
    }()

    let root = CALayer()
    private let screen: NSScreen
    private var drawn: [String: InkLayers] = [:]
    private var cards: [String: CardLayers] = [:]

    init(screen: NSScreen) {
        self.screen = screen
    }

    func render(_ annotations: [Annotation], reveals: [BeatReveal] = [], appearAfter delay: TimeInterval) {
        let here = annotations.filter { $0.anchor.displayID == screen.displayID }
        let ids = Set(here.map(\.id))
        for (id, ink) in drawn where !ids.contains(id) {
            drawn[id] = nil
            ink.erase(begin: CACurrentMediaTime())
        }
        for (id, card) in cards where !ids.contains(id) || here.first(where: { $0.id == id })?.anchor.bounds != card.paper {
            cards[id] = nil
            card.erase()
        }
        for annotation in here {
            guard let card = annotation.card else { continue }
            if let layers = cards[annotation.id] {
                layers.update(card, reveals: reveals)
                continue
            }
            let (layers, ms) = Telemetry.draw.interval("ink.layers") {
                CardLayers(id: annotation.id, card: card, paper: annotation.anchor.bounds, display: screen.frame,
                           scale: screen.backingScaleFactor)
            }
            layers.update(card, reveals: reveals)
            root.addSublayer(layers.root)
            cards[annotation.id] = layers
            Telemetry.draw.event("draw.budget", ["id": .name(annotation.id), "layers": .int(layers.shapeCount),
                                                 "ms_layers": .number(ms)])
        }
        for annotation in here where annotation.card == nil && drawn[annotation.id] == nil {
            let others = here.filter { $0.id != annotation.id }.flatMap { local($0.anchor.rects) }
            guard let ink = draw(annotation, avoiding: others) else { continue }
            root.addSublayer(ink.root)
            ink.reveal(begin: CACurrentMediaTime() + delay)
            drawn[annotation.id] = ink
        }
    }

    private func draw(_ annotation: Annotation, avoiding others: [CGRect]) -> InkLayers? {
        guard case .mark(let mark, let to) = annotation.kind else { return nil }
        let palette = Contrast.palette(Self.speak, on: annotation.luma ?? 0.5)
        let (plan, msPlan) = Telemetry.draw.interval("ink.plan") {
            MarkInk.plan(mark, around: local(annotation.anchor.rects), to: local(to?.rects ?? []), note: annotation.note,
                         id: annotation.id, palette: palette, within: CGRect(origin: .zero, size: screen.frame.size),
                         avoiding: others)
        }
        let (ink, msLayers) = Telemetry.draw.interval("ink.layers") {
            InkLayers(plan, timings: Timing.natural(plan), scale: screen.backingScaleFactor)
        }
        Telemetry.draw.event("draw.ink", [
            "id": .name(annotation.id), "style": .name(mark.rawValue), "pieces": .int(plan.pieces.count),
            "ground": .name("\(palette.ground)"), "luma": .number(Double(palette.luma)),
            "ink": .name(palette.stroke.hex), "words": .name(palette.words.hex),
            "ms_plan": .number(msPlan), "ms_layers": .number(msLayers),
        ])
        return ink
    }

    private func local(_ rects: [CGRect]) -> [CGRect] {
        rects.map { $0.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY) }
    }
}

extension InkColour {
    var hex: String {
        String(format: "#%02X%02X%02X", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }
}

import OrbKit
import QuartzCore

/// A card as layers (drawing-engine.md section 6): the paper and title, then one container per beat holding each of
/// its parts' ink, so a beat can be rushed as a unit and a part can be erased, drawn or moved alone when the card is
/// revised. Coordinates are global points: the owner sets `root.bounds` to the display's frame.
@MainActor
public final class CardLayers {
    public static let rushSpeed: Float = 2.5
    public static let glide: CFTimeInterval = 0.45
    public static let fade: CFTimeInterval = 0.3
    /// Between one beat's erase and the one before it.
    public static let eraseStagger: CFTimeInterval = 0.12

    public let root = CALayer()
    public let id: String
    public private(set) var card: Card
    public let paper: CGRect
    let scale: CGFloat
    var title: InkLayers?
    var plans: [PartID: InkPlan] = [:]
    var parts: [PartID: InkLayers] = [:]
    var beats: [CALayer] = []
    var beatEnds: [Int: CFTimeInterval] = [:]
    var shown = 0
    let palette: CardInk.Palette

    /// `display`: the frame of the display it is drawn on, in global points.
    public init(id: String, card: Card, paper: CGRect, display: CGRect, scale: CGFloat,
                palette: CardInk.Palette = .standard) {
        self.id = id
        self.palette = palette
        self.card = card
        self.paper = paper
        self.scale = scale
        root.frame = CGRect(origin: .zero, size: display.size)
        root.bounds = display
        title = layers(titlePlan(card))
        title?.reveal(begin: CACurrentMediaTime())
        if card.spec != nil { replan(card) }
        update(card, reveals: [])
    }

    /// Shape layers on the screen, for the budget log.
    public var shapeCount: Int { (title?.plan.pieces.count ?? 0) + parts.values.reduce(0) { $0 + $1.plan.pieces.count } }

    /// Brings the layers to `card`: the diagram's plan when the spec arrives or changes, then every beat now revealed,
    /// timed by its reveal when the pacer gave one.
    public func update(_ next: Card, reveals: [BeatReveal], now: Date = .now) {
        let old = card
        card = next
        if next.spec != old.spec, next.spec != nil {
            if old.spec == nil { swapTitle(next) } else { revise(from: old, to: next) }
        }
        guard card.spec != nil else { return }
        while shown < card.revealed {
            reveal(beat: shown, reveals.last { $0.card == id && $0.beat == shown }, now: now)
            shown += 1
        }
    }

    /// Undraws the parts, the last beat first, then the paper and title, and leaves the tree.
    public func erase() {
        let now = CACurrentMediaTime()
        var begin = now
        for k in beats.indices.reversed() {
            let here = Set(card.beats.indices.contains(k) ? card.beats[k].reveals : [])
            for (part, ink) in parts where here.contains(part) { ink.erase(begin: begin) }
            if !here.isEmpty { begin += Self.eraseStagger }
        }
        for (part, ink) in parts where !card.beats.contains(where: { $0.reveals.contains(part) }) { ink.erase(begin: now) }
        parts = [:]
        title?.erase(begin: begin) { [root] in root.removeFromSuperlayer() }
        if title == nil { root.removeFromSuperlayer() }
    }

    /// Every part shown as it ends up, masks off: a still for `CALayer.render(in:)`.
    public func still() {
        title?.settle()
        parts.values.forEach { $0.settle() }
    }

    // MARK: - Beats

    func container(_ k: Int) -> CALayer {
        while beats.count <= k {
            let beat = CALayer()
            beat.frame = root.bounds
            beat.bounds = root.bounds
            root.addSublayer(beat)
            beats.append(beat)
        }
        return beats[k]
    }

    func reveal(beat k: Int, _ paced: BeatReveal?, now: Date) {
        guard card.beats.indices.contains(k) else { return }
        let media = CACurrentMediaTime()
        let begin = media + (paced.map { max(0, $0.at.timeIntervalSince(now)) } ?? 0)
        if k > 0, let end = beatEnds[k - 1], end > begin + 0.4, begin <= media + 0.05 { rush(k - 1, at: media) }
        let reveals = card.beats[k].reveals.filter { plans[$0] != nil }
        let beatPlan = InkPlan(pieces: reveals.flatMap { plans[$0]!.pieces })
        let natural = PacerBeat(cue: "", plan: beatPlan).natural
        var end = begin
        for part in reveals {
            let partPlan = plans[part]!
            let key = "\(id)/\(part)"
            let span = paced?.timings[key] ?? natural[key] ?? Timing(start: 0, duration: 0)
            let own = Timing.natural(partPlan)
            let length = own.map { $0.start + $0.duration }.max() ?? 0
            let stretch = length > 0 ? span.duration / length : 1
            let timings = own.map { Timing(start: span.start + $0.start * stretch, duration: $0.duration * stretch) }
            let ink = InkLayers(partPlan, timings: timings, scale: scale)
            parts[part]?.root.removeFromSuperlayer()
            parts[part] = ink
            container(k).addSublayer(ink.root)
            ink.reveal(begin: begin)
            end = max(end, begin + ink.duration)
        }
        beatEnds[k] = end
    }

    /// The next cue came while beat `k` was still drawing: it finishes about 2.5 times as fast, without restarting.
    func rush(_ k: Int, at media: CFTimeInterval) {
        guard beats.indices.contains(k), let parent = beats[k].superlayer else { return }
        let beat = beats[k]
        let local = beat.convertTime(media, from: nil)
        beat.beginTime = parent.convertTime(media, from: nil)
        beat.timeOffset = local
        beat.speed = Self.rushSpeed
        if let end = beatEnds[k] { beatEnds[k] = media + (end - media) / CFTimeInterval(Self.rushSpeed) }
    }

    // MARK: - Plans

    func titlePlan(_ card: Card) -> InkPlan {
        guard let layout = card.layout(on: paper, within: CalmSpace.inner(root.bounds)) else { return CardInk.pending(card.title, paper: paper, card: id, palette: palette) }
        let plan = CardInk.plan(layout, card: id, palette: palette)
        return InkPlan(pieces: plan.pieces.filter { $0.part == "\(id)/title" })
    }

    /// The diagram's ink, by part.
    func replan(_ card: Card) {
        guard let layout = card.layout(on: paper, within: CalmSpace.inner(root.bounds)) else { return }
        let plan = CardInk.plan(layout, card: id, palette: palette)
        let prefix = "\(id)/"
        plans = Dictionary(grouping: plan.pieces.filter { $0.part != "\(id)/title" }) { String($0.part.dropFirst(prefix.count)) }
            .mapValues { InkPlan(pieces: $0) }
    }

    /// Ink built already drawn: no reveal.
    func drawn(_ plan: InkPlan) -> InkLayers { InkLayers(plan, timings: Timing.natural(plan), scale: scale) }

    func layers(_ plan: InkPlan) -> InkLayers {
        let ink = InkLayers(plan, timings: Timing.natural(plan), scale: scale)
        root.addSublayer(ink.root)
        return ink
    }

    /// The paper grows or shrinks to the laid-out card: the new paper and title fade in over the old.
    func swapTitle(_ card: Card) {
        replan(card)
        let next = drawn(titlePlan(card))
        guard next.plan != title?.plan else { return }
        root.insertSublayer(next.root, at: 0)
        Self.fade(next.root, from: 0, to: 1)
        if let old = title?.root {
            Self.fade(old, from: 1, to: 0) { old.removeFromSuperlayer() }
        }
        title = next
    }

    // MARK: - Revise

    /// Parts diffed by id: gone ones erase, new ones draw, moved ones glide, changed ones are redrawn.
    func revise(from old: Card, to next: Card) {
        let before = plans
        swapTitle(next)
        let media = CACurrentMediaTime()
        var moved = 0
        for (part, ink) in parts where plans[part] == nil {
            ink.erase(begin: media)
            parts[part] = nil
        }
        for (k, beat) in next.beats.enumerated() where k < shown {
            for part in beat.reveals {
                guard let plan = plans[part] else { continue }
                if let ink = parts[part], before[part] == plan {
                    if ink.root.superlayer !== container(k) { container(k).addSublayer(ink.root) }
                    continue
                }
                if let ink = parts[part], let from = before[part], let shift = Self.shift(from, to: plan) {
                    glide(ink, by: shift, into: k, becoming: plan, part: part)
                    moved += 1
                    continue
                }
                parts[part]?.erase(begin: media)
                let fresh = InkLayers(plan, timings: Timing.natural(plan), scale: scale)
                container(k).addSublayer(fresh.root)
                fresh.reveal(begin: media)
                parts[part] = fresh
            }
        }
        Telemetry.draw.event("draw.revise.layers", ["id": .name(id), "moved": .int(moved), "layers": .int(shapeCount)])
    }

    func glide(_ ink: InkLayers, by shift: CGPoint, into k: Int, becoming plan: InkPlan, part: PartID) {
        let fresh = drawn(plan)
        let start = ink.root.position
        let end = CGPoint(x: start.x + shift.x, y: start.y + shift.y)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                ink.root.removeFromSuperlayer()
                guard let self, self.parts[part] === fresh else { return }
                self.container(k).addSublayer(fresh.root)
            }
        }
        let animation = CABasicAnimation(keyPath: "position")
        animation.fromValue = NSValue(point: start)
        animation.toValue = NSValue(point: end)
        animation.duration = Self.glide
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        ink.root.position = end
        ink.root.add(animation, forKey: "glide")
        CATransaction.commit()
        parts[part] = fresh
    }

    /// How far a part moved when it kept its size (a relaid-out node or arrow); nil when it changed shape.
    static func shift(_ a: InkPlan, to b: InkPlan) -> CGPoint? {
        let (x, y) = (a.bounds, b.bounds)
        guard !x.isNull, !y.isNull, abs(x.width - y.width) < 3, abs(x.height - y.height) < 3 else { return nil }
        let d = CGPoint(x: y.midX - x.midX, y: y.midY - x.midY)
        return hypot(d.x, d.y) < 0.5 ? nil : d
    }

    static func fade(_ layer: CALayer, from a: Float, to b: Float, then: (@MainActor () -> Void)? = nil) {
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { then?() } }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = a
        animation.toValue = b
        animation.duration = fade
        layer.opacity = b
        layer.add(animation, forKey: "fade")
        CATransaction.commit()
    }
}

extension InkPlan {
    var bounds: CGRect { pieces.reduce(CGRect.null) { $0.union($1.outline.boundingBoxOfPath) } }
}

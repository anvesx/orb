import Foundation

/// One beat of a card as the pacer sees it: the words orb will say and how long its parts take to draw by hand.
public struct PacerBeat: Equatable, Sendable {
    public var cue: String
    /// Natural timings (section 5.5), starting at 0 for the beat.
    public var natural: [PartID: Timing]

    public init(cue: String, natural: [PartID: Timing]) {
        self.cue = cue
        self.natural = natural
    }

    /// A beat from the plan of its parts: pieces of one part merge into one span.
    public init(cue: String, plan: InkPlan) {
        var spans: [PartID: (start: TimeInterval, end: TimeInterval)] = [:]
        for (piece, timing) in zip(plan.pieces, Timing.natural(plan)) {
            let old = spans[piece.part]
            spans[piece.part] = (min(old?.start ?? timing.start, timing.start),
                                 max(old?.end ?? 0, timing.start + timing.duration))
        }
        let origin = spans.values.map(\.start).min() ?? 0
        self.init(cue: cue, natural: spans.mapValues { Timing(start: $0.start - origin, duration: $0.end - $0.start) })
    }

    public var duration: TimeInterval { natural.values.map { $0.start + $0.duration }.max() ?? 0 }

    /// A card's beats, each timed by the pieces of the parts it reveals in the card's plan.
    public static func beats(of card: Card, plan: InkPlan, id: String) -> [PacerBeat] {
        card.beats.map { beat in
            let parts = Set(beat.reveals.map { "\(id)/\($0)" })
            return PacerBeat(cue: beat.cue, plan: InkPlan(pieces: plan.pieces.filter { parts.contains($0.part) }))
        }
    }
}

public struct BeatReveal: Equatable, Sendable {
    public enum How: String, Sendable { case cue, fallback, end, late }

    public var card: String
    public var beat: Int
    public var at: Date
    public var how: How
    /// Seconds from `at`, already scaled to the pace of this beat.
    public var timings: [PartID: Timing]
    /// Seconds from orb starting to speak to the cue being heard, when it was heard as it arrived.
    public var cueOffset: TimeInterval?
}

public enum PacerEffect: Equatable, Sendable {
    case reveal(BeatReveal)
    /// The cue of the next beat came while this one was still drawing: finish it fast.
    case rush(card: String, beat: Int, at: Date)
}

public enum PacerEvent: Equatable, Sendable {
    case cardReady(id: String, beats: [PacerBeat], at: Date)
    /// The turn's text so far.
    case orbWords(String, at: Date)
    case orbSpeaking(at: Date)
    case orbStopped(at: Date)
    case youSpoke
    case tick(Date)
}

public struct PacerState: Equatable, Sendable {
    struct Card: Equatable, Sendable {
        var id: String
        var beats: [PacerBeat]
        var next = 0
        var lastAt = Date.distantPast
        var lastEnd = Date.distantPast
    }

    var card: Card?
    var words: [String] = []
    var cursor = 0
    var speaking = false
    var held = false
    var turnStart: Date?

    public init() {}

    /// Beats still to reveal.
    public var waiting: Int { card.map { $0.beats.count - $0.next } ?? 0 }

    /// When the next beat reveals anyway if its cue has not been heard; the model ticks then.
    public var deadline: Date? {
        guard let c = card, speaking, !held, c.next > 0, c.next < c.beats.count else { return nil }
        return c.lastAt + max(Pacer.fallbackFloor, c.beats[c.next - 1].duration + Pacer.fallbackSlack)
    }
}

/// Cards drawn in step with orb's words: a pure function of (state, event), like `Canvas`.
public enum Pacer {
    public static let fallbackFloor: TimeInterval = 2.5
    public static let fallbackSlack: TimeInterval = 1.0
    public static let rushSpeed = 1.5
    public static let endDelay: TimeInterval = 0.6
    public static let wordsPerSecond = 2.6
    public static let paceRange = 0.8...1.4

    public static func reduce(_ state: PacerState, _ event: PacerEvent) -> (PacerState, [PacerEffect]) {
        var s = state
        var out: [PacerEffect] = []
        switch event {
        case .cardReady(let id, let beats, let at):
            s.card = beats.isEmpty ? nil : PacerState.Card(id: id, beats: beats)
            s.cursor = 0
            if s.speaking, !s.held { s.drain(at: at, late: true, into: &out) }
        case .orbWords(let text, let at):
            s.hear(CueMatch.tokens(text), at: at)
            if s.speaking, !s.held { s.drain(at: at, late: false, into: &out) }
        case .orbSpeaking(let at):
            if s.held { s.newTurn(at: at) }
            if s.words.isEmpty { s.turnStart = at }
            s.speaking = true
            s.drain(at: at, late: false, into: &out)
        case .orbStopped(let at):
            s.speaking = false
            if !s.held { s.finish(at: at, into: &out) }
        case .youSpoke:
            s.held = true
        case .tick(let now):
            if let due = s.deadline, now >= due {
                s.reveal(.fallback, at: now, speed: s.paceScale(), cueOffset: nil, into: &out)
                s.drain(at: now, late: false, into: &out)
            }
        }
        return (s, out)
    }
}

extension PacerState {
    mutating func newTurn(at: Date) {
        words = []
        cursor = 0
        held = false
        turnStart = at
    }

    mutating func hear(_ tokens: [String], at: Date) {
        guard !tokens.isEmpty else { return }
        let keep = max(words.count - 1, 0)
        let continues = tokens.count >= words.count && Array(tokens.prefix(keep)) == Array(words.prefix(keep))
        if !continues { newTurn(at: at) } else if words.isEmpty { turnStart = turnStart ?? at }
        words = tokens
        speaking = true
    }

    func paceScale() -> Double {
        guard let c = card, c.next < c.beats.count else { return 1 }
        let beat = c.beats[c.next]
        guard beat.duration > 0 else { return 1 }
        let window = Double(CueMatch.tokens(beat.cue).count) / Pacer.wordsPerSecond
        return min(max(window / beat.duration, Pacer.paceRange.lowerBound), Pacer.paceRange.upperBound)
    }

    mutating func reveal(_ how: BeatReveal.How, at: Date, speed: Double, cueOffset: TimeInterval?,
                         into out: inout [PacerEffect]) {
        guard var c = card, c.next < c.beats.count else { return }
        let beat = c.beats[c.next]
        let timings = beat.natural.mapValues { Timing(start: $0.start * speed, duration: $0.duration * speed) }
        out.append(.reveal(BeatReveal(card: c.id, beat: c.next, at: at, how: how, timings: timings, cueOffset: cueOffset)))
        c.next += 1
        c.lastAt = at
        c.lastEnd = at + beat.duration * speed
        card = c
    }

    /// Reveals every beat whose cue is in the words after the cursor, in order. Beat 0 needs no cue.
    mutating func drain(at now: Date, late: Bool, into out: inout [PacerEffect]) {
        while let c = card, c.next < c.beats.count {
            let k = c.next
            let end = CueMatch.find(CueMatch.tokens(c.beats[k].cue), in: words, after: cursor)
            if end == nil, k > 0 { return }
            if let end { cursor = end }
            if late, end != nil {
                reveal(.late, at: k > 0 ? max(now, c.lastEnd) : now, speed: 1 / Pacer.rushSpeed, cueOffset: nil, into: &out)
            } else {
                if k > 0, c.lastEnd > now { out.append(.rush(card: c.id, beat: k - 1, at: now)) }
                let offset = end == nil ? nil : turnStart.map { now.timeIntervalSince($0) }
                reveal(.cue, at: now, speed: paceScale(), cueOffset: offset, into: &out)
            }
        }
    }

    /// Orb stopped with beats left: a half-drawn card is worse than a quick finish.
    mutating func finish(at: Date, into out: inout [PacerEffect]) {
        var start = at.addingTimeInterval(Pacer.endDelay)
        while let c = card, c.next < c.beats.count {
            reveal(.end, at: max(start, c.lastEnd), speed: 1 / Pacer.rushSpeed, cueOffset: nil, into: &out)
            start = card?.lastEnd ?? start
        }
    }
}

import CoreGraphics
import Foundation

/// Where an annotation is attached (screen-canvas.md section 4). Window and element anchors, which follow a window or
/// a scroll, come later as more cases.
public enum Anchor: Equatable, Sendable {
    case screen(displayID: UInt32, rects: [CGRect], frameID: UInt64)

    public var displayID: UInt32 {
        switch self { case .screen(let id, _, _): id }
    }

    public var rects: [CGRect] {
        switch self { case .screen(_, let rects, _): rects }
    }

    public var bounds: CGRect { rects.reduce(CGRect.null) { $0.union($1) } }
}

public struct Annotation: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        /// `to`: the second target of `connect`.
        case mark(Mark, to: Anchor? = nil)
        /// Its anchor is the paper's rect that calm space chose.
        case card(Card)
    }

    public var id: String
    public var kind: Kind
    public var anchor: Anchor
    /// Written in ink next to a mark.
    public var note: String
    /// The mean luma of the screen around the target when it was marked (0 black, 1 white), nil when unknown.
    public var luma: CGFloat?

    public init(id: String, kind: Kind, anchor: Anchor, note: String = "", luma: CGFloat? = nil) {
        self.id = id
        self.kind = kind
        self.anchor = anchor
        self.note = note
        self.luma = luma
    }

    public var card: Card? {
        if case .card(let c) = kind { c } else { nil }
    }

    var isMark: Bool { card == nil }
}

/// One edit as the steps that undo it (drawing-engine.md section 4.7).
public struct Edit: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case remove([String])
        /// Puts each annotation back, in place of one with its id or after the others.
        case restore([Annotation])
    }

    /// "erase m2", "explain c1": what undo says it undid.
    public var what: String
    public var undo: [Step]
}

public struct CanvasState: Equatable, Sendable {
    public var annotations: [Annotation] = []
    /// When the marks go; nil while there are none.
    public var expires: Date?
    /// The edits that undo can take back, newest last.
    public internal(set) var history: [Edit] = []
    var applied: Set<String> = []

    public init() {}

    /// The newest annotation: the companion stands there.
    public var focus: Annotation? { annotations.last }

    /// The ids that `named` means on the canvas: "last" is the newest, "all" is everything, unknown ids are dropped.
    public func ids(_ named: [String]) -> [String] {
        if named.contains("all") { return annotations.map(\.id) }
        let wanted = Set(named.map { $0 == "last" ? annotations.last?.id ?? "" : $0 })
        return annotations.map(\.id).filter(wanted.contains)
    }

    /// The edit the next undo takes back: the newest whose undoing still changes something.
    public var undoable: Edit? {
        history.last { Canvas.applying($0.undo, to: self, at: .distantPast).annotations != annotations }
    }
}

public enum CanvasEvent: Equatable, Sendable {
    case add(Annotation, opID: String, at: Date)
    /// Ids, "last" or "all".
    case erase([String])
    /// The card's diagram becomes `spec`: the writer's first answer, or a revision of it. `paper` is where the laid-out
    /// card ended up, inside its screen; the anchor moves there so every layout of it agrees.
    case revise(String, spec: DiagramSpec, paper: CGRect? = nil)
    case reveal(String, upTo: Int)
    case undo(at: Date)
    /// A card whose writer failed goes, with nothing to undo.
    case withdraw(String)
    case callEnded
    case youSpoke
    case orbSpeaking
    case orbStopped(at: Date)
    case tick(Date)
}

/// The canvas as a pure function of (state, event), like `CallMachine`. A mark stays while orb talks about it, and
/// goes when you next talk or `linger` after orb stops; one that orb never talks about goes after `unspoken`. A card
/// stays until it is erased, the next card on its display replaces it, or the call ends.
public enum Canvas {
    public static let linger: TimeInterval = 6
    public static let unspoken: TimeInterval = 12
    public static let historyLimit = 20

    public static func reduce(_ state: CanvasState, _ event: CanvasEvent) -> CanvasState {
        var s = state
        switch event {
        case .add(let a, let opID, let at):
            guard !s.applied.contains(opID) else { return s }
            s.applied.insert(opID)
            let replaced = s.annotations.filter { $0.id == a.id || (a.card != nil && $0.card != nil
                                                                     && $0.anchor.displayID == a.anchor.displayID) }
            s.annotations.removeAll { replaced.contains($0) }
            s.annotations.append(a)
            if a.isMark { s.expires = s.expires.map { max($0, at + unspoken) } ?? at + unspoken }
            s.record(Edit(what: "\(a.card == nil ? "mark" : "explain") \(a.id)",
                          undo: [.remove([a.id])] + (replaced.isEmpty ? [] : [.restore(replaced)])))
        case .erase(let named):
            let ids = s.ids(named)
            guard !ids.isEmpty else { return s }
            let gone = s.annotations.filter { ids.contains($0.id) }
            s.annotations.removeAll { ids.contains($0.id) }
            s.record(Edit(what: "erase " + (named.contains("all") ? "all" : ids.joined(separator: ", ")),
                          undo: [.restore(gone)]))
        case .revise(let id, let spec, let paper):
            guard let i = s.annotations.firstIndex(where: { $0.id == id }), let card = s.annotations[i].card else { return s }
            if let paper, case .screen(let display, _, let frame) = s.annotations[i].anchor {
                s.annotations[i].anchor = .screen(displayID: display, rects: [paper], frameID: frame)
            }
            var next = card.drawing(spec)
            if card.spec != nil {
                next.revealed = next.beats.count
                s.record(Edit(what: "revise \(id)", undo: [.restore([s.annotations[i]])]))
            }
            s.annotations[i].kind = .card(next)
        case .reveal(let id, let upTo):
            guard let i = s.annotations.firstIndex(where: { $0.id == id }), var card = s.annotations[i].card else { return s }
            card.revealed = min(max(card.revealed, upTo), card.beats.count)
            s.annotations[i].kind = .card(card)
        case .undo(let at):
            while let edit = s.history.popLast() {
                let undone = applying(edit.undo, to: s, at: at)
                if undone.annotations != s.annotations { return undone }
            }
        case .withdraw(let id):
            s.annotations.removeAll { $0.id == id }
        case .callEnded:
            s = CanvasState()
        case .youSpoke:
            s.annotations.removeAll(where: \.isMark)
        case .orbSpeaking:
            if s.annotations.contains(where: \.isMark) { s.expires = .distantFuture }
        case .orbStopped(let at):
            if s.expires == .distantFuture { s.expires = at + linger }
        case .tick(let now):
            if let e = s.expires, now >= e { s.annotations.removeAll(where: \.isMark) }
        }
        if !s.annotations.contains(where: \.isMark) { s.expires = nil }
        return s
    }

    /// The steps applied in order; marks they bring back get a fresh `unspoken` from `at`.
    static func applying(_ steps: [Edit.Step], to state: CanvasState, at: Date) -> CanvasState {
        var s = state
        for step in steps {
            switch step {
            case .remove(let ids):
                s.annotations.removeAll { ids.contains($0.id) }
            case .restore(let back):
                for a in back {
                    if let i = s.annotations.firstIndex(where: { $0.id == a.id }) { s.annotations[i] = a }
                    else { s.annotations.append(a) }
                }
                if back.contains(where: \.isMark) { s.expires = s.expires.map { max($0, at + unspoken) } ?? at + unspoken }
            }
        }
        if !s.annotations.contains(where: \.isMark) { s.expires = nil }
        return s
    }
}

extension CanvasState {
    mutating func record(_ edit: Edit) {
        history.append(edit)
        if history.count > Canvas.historyLimit { history.removeFirst(history.count - Canvas.historyLimit) }
    }
}

import Foundation

/// A drawing of the voice core, held until orb says the word it belongs to (voice-core.md sections 4 and 5).
public struct Held: Equatable, Sendable {
    public enum Item: Equatable, Sendable {
        case add(Annotation, opID: String)
        case reveal(card: String, upTo: Int)
        /// An erase or undo of the reply: it applies at its word, after the drawings before it.
        case edit(CanvasEvent)
    }

    /// The number of words of the reply spoken before it.
    public var at: Int
    public var item: Item

    public init(at: Int, item: Item) {
        self.at = at
        self.item = item
    }
}

public enum WordGateEvent: Equatable, Sendable {
    case hold(reply: String, [Held])
    /// The worker: this reply's audio is playing. `words` of it are in the captions already.
    case play(String, words: Int)
    /// The words of the playing reply so far.
    case words(Int)
    /// The person cut the reply off.
    case cut(String)
    case stopped(Date)
    case tick(Date)
    case callEnded
}

public struct WordGateState: Equatable, Sendable {
    public var held: [String: [Held]] = [:]
    public var playing: String?
    public var words = 0
    /// When the rest of the playing reply shows: orb stopped, and no cut came.
    public var deadline: Date?
    var finished: Set<String> = []
    var cut: Set<String> = []

    public init() {}
}

/// Pure, like `Canvas` and `Pacer`. Each item shows when the playing reply's captions reach its word. A reply that is
/// never played (LiveKit threw an early reply away) or that is cut never draws its held items. When orb stops, what
/// is left of the reply shows after `grace`, so a word count that runs short still draws everything.
public enum WordGate {
    public static let grace: TimeInterval = 1.0

    public static func reduce(_ state: WordGateState, _ event: WordGateEvent) -> (WordGateState, [Held.Item]) {
        var s = state
        var out: [Held.Item] = []
        switch event {
        case .hold(let reply, let items):
            if s.cut.contains(reply) { break }
            if s.finished.contains(reply) { return (s, items.map(\.item)) }
            s.held[reply, default: []] += items
            if reply == s.playing { out = release(&s, upTo: s.words) }
        case .play(let reply, let words):
            if reply == s.playing {  // a resume after a false interruption: same reply, same place
                s.deadline = nil
                break
            }
            s.held = s.held.filter { $0.key == reply }
            (s.playing, s.words, s.deadline) = (reply, words, nil)
            out = release(&s, upTo: words)
        case .words(let n):
            guard s.playing != nil else { break }
            s.words = max(s.words, n)
            out = release(&s, upTo: s.words)
        case .cut(let reply):
            s.cut.insert(reply)
            s.held[reply] = nil
            if s.playing == reply { s.deadline = nil }
        case .stopped(let at):
            if let p = s.playing, !s.cut.contains(p) { s.deadline = at + grace }
        case .tick(let now):
            guard let d = s.deadline, now >= d, let p = s.playing else { break }
            out = release(&s, upTo: .max)
            s.finished.insert(p)
            s.deadline = nil
        case .callEnded:
            s = WordGateState()
        }
        return (s, out)
    }

    static func release(_ s: inout WordGateState, upTo words: Int) -> [Held.Item] {
        guard let p = s.playing, let items = s.held[p] else { return [] }
        let due = items.enumerated().filter { $0.element.at <= words }
            .sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
        s.held[p] = items.count == due.count ? nil : items.filter { $0.at > words }
        return due.map(\.item)
    }

    /// Spoken words, counted as the worker counts them (orb_voice/script.py `words`): whitespace-separated tokens with
    /// a letter or a digit.
    public static func words(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).filter { $0.contains { $0.isLetter || $0.isNumber } }.count
    }
}

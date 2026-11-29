import Foundation

/// The canvas wire format (screen-canvas.md section 6, `contracts/canvas-ops.json`): the worker's ops and the app's
/// answers on the RPC method `orb.canvas`.
public struct CanvasOp: Codable, Equatable, Sendable {
    /// `play` and `cut` come only from the voice core (voice-core.md section 5): which reply the person hears.
    public enum Name: String, Codable, Sendable { case mark, explain, revise, erase, undo, play, cut }

    public var v: Int
    public var op: Name
    public var opId: String
    public var target: String?
    public var kind: Target.Kind?
    public var style: Mark?
    public var to: String?
    public var toKind: Target.Kind?
    public var note: String?
    public var about: String?
    public var title: String?
    public var beats: [String]?
    public var layout: String?
    public var id: String?
    public var change: String?
    /// explain: "normal" (the default), "large" or "full", how much of the screen the card may take.
    public var size: String?
    /// The voice core: the reply the op belongs to, the words of it spoken before the op, a card's inline spec and the
    /// word at which each of its beats starts. A Gemini Live op has none of them.
    public var reply: String?
    public var atWord: Int?
    public var spec: DiagramSpec?
    public var beatWords: [Int]?

    public static let method = "orb.canvas"
    public static let version = 2

    public static func decode(_ payload: String) -> CanvasOp? {
        guard let op = try? JSONDecoder().decode(CanvasOp.self, from: Data(payload.utf8)), op.v == version else {
            return nil
        }
        return op
    }
}

public struct CanvasAnswer: Codable, Equatable, Sendable {
    public var found: Bool?
    public var id: String?
    public var by: GroundSource?
    public var matches: Int?
    public var confidence: Double?
    public var why: String?
    public var started: Bool?
    public var beats: Int?
    public var erased: Int?
    public var undone: String?
    public var error: String?

    public static func found(id: String, by: GroundSource, matches: Int, confidence: Double?) -> Self {
        Self(found: true, id: id, by: by, matches: matches, confidence: confidence)
    }

    public static func notFound(_ why: String) -> Self { Self(found: false, why: why) }
    public static func erased(_ n: Int) -> Self { Self(erased: n) }
    public static func explaining(id: String, beats: Int) -> Self { Self(id: id, started: true, beats: beats) }
    public static func revising(id: String) -> Self { Self(id: id, started: true) }
    public static func undone(_ what: String) -> Self { Self(undone: what) }
    public static func failed(_ why: String) -> Self { Self(error: why) }

    public var json: String {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return (try? e.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}

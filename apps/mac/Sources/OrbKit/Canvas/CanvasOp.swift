import Foundation

/// The canvas wire format (screen-canvas.md section 6, `contracts/canvas-ops.json`): the worker's ops and the app's
/// answers on the RPC method `orb.canvas`.
public struct CanvasOp: Codable, Equatable, Sendable {
    public enum Name: String, Codable, Sendable { case mark, explain, revise, erase, undo }

    public var v: Int
    public var op: Name
    public var opId: String
    public var target: String?
    public var kind: Target.Kind?
    public var style: MarkStyle?
    public var to: String?
    public var toKind: Target.Kind?
    public var note: String?
    public var about: String?
    public var title: String?
    public var beats: [String]?
    public var layout: String?
    public var id: String?
    public var change: String?

    public static let method = "orb.canvas"
    public static let version = 2

    public static func decode(_ payload: String) -> CanvasOp? {
        guard let op = try? JSONDecoder().decode(CanvasOp.self, from: Data(payload.utf8)), op.v == version else {
            return nil
        }
        return op
    }
}

/// Every style a `mark` op can name (drawing-engine.md section 4.2). `drawn` is the style the current renderer can
/// draw; the rest decode and are refused until the new ink lands.
public enum MarkStyle: String, Codable, Sendable {
    case underline, box, marker, circle, strike, arrow, connect, number, check, cross, frame, spotlight

    public var drawn: Mark? {
        switch self {
        case .underline: .underline
        case .box: .box
        case .marker: .marker
        case .circle: .circle
        default: nil
        }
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

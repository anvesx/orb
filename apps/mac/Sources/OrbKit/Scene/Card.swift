import CoreGraphics
import Foundation

/// A card on the canvas (drawing-engine.md section 4.4): paper and a title at once, then a diagram revealed beat by
/// beat in step with orb's words.
public struct Card: Equatable, Sendable {
    public enum Body: Equatable, Sendable {
        /// The paper and title are down; the writer is working.
        case pending(about: String)
        case diagram(DiagramSpec)
    }

    /// How much of the screen the card may take: `explain`'s `size`, large or full when the person asks for a big
    /// or full-screen diagram.
    public enum Size: String, Codable, Sendable {
        case normal, large, full

        /// The diagram's largest scale: a big card draws a big diagram, not a small one on a lot of paper.
        public var largest: CGFloat {
            switch self {
            case .normal: DiagramLayout.largest
            case .large: 1.6
            case .full: 2.2
            }
        }
    }

    public var title: String
    public var body: Body
    public var beats: [Beat]
    /// Beats `0..<revealed` are on the screen.
    public var revealed: Int
    public var size: Size

    public init(title: String, body: Body, beats: [Beat], revealed: Int = 0, size: Size = .normal) {
        (self.title, self.body, self.beats, self.revealed, self.size) = (title, body, beats, revealed, size)
    }

    /// A card whose writer has not answered yet: one beat per phrase orb will say.
    public static func pending(title: String, about: String, cues: [String], size: Size = .normal) -> Card {
        Card(title: title, body: .pending(about: about), beats: cues.map { Beat(cue: $0, reveals: []) }, size: size)
    }

    public var spec: DiagramSpec? {
        if case .diagram(let spec) = body { spec } else { nil }
    }

    /// The card with `spec` as its body: the cues stay, each beat reveals what the spec's beat of the same index does.
    public func drawing(_ spec: DiagramSpec) -> Card {
        var out = self
        out.body = .diagram(spec)
        out.beats = beats.indices.map { k in Beat(cue: beats[k].cue, reveals: k < spec.beats.count ? spec.beats[k].reveals : []) }
        return out
    }
}

public struct Beat: Equatable, Sendable {
    /// 2 to 5 words orb will say, from the `explain` call.
    public var cue: String
    /// Node ids and edge ids "from>to"; the title is beat 0's.
    public var reveals: [PartID]

    public init(cue: String, reveals: [PartID]) {
        self.cue = cue
        self.reveals = reveals
    }
}

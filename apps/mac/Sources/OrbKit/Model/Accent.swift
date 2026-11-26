import Foundation

/// orb's one colour (notch-ui.md section 3): the companion beside the pointer, the ink of its drawings and the
/// speaking state. Everything else in the UI is graphite and ink.
public enum Accent: String, Codable, CaseIterable, Sendable {
    case ember, tide, saffron, moss

    public var name: String {
        switch self {
        case .ember: "Ember"
        case .tide: "Tide"
        case .saffron: "Saffron"
        case .moss: "Moss"
        }
    }

    public var hex: UInt32 {
        switch self {
        case .ember: 0xFF7A59
        case .tide: 0x4C8DFF
        case .saffron: 0xFFB547
        case .moss: 0x3DDC97
        }
    }

    /// A deeper shade for ink on a card's light paper.
    public var onPaper: UInt32 {
        switch self {
        case .ember: 0xE0592A
        case .tide: 0x2F6FE0
        case .saffron: 0xC98A12
        case .moss: 0x1F9E68
        }
    }

    /// sRGB components, 0 to 1.
    public var rgb: (red: Double, green: Double, blue: Double) {
        (Double(hex >> 16 & 0xFF) / 255, Double(hex >> 8 & 0xFF) / 255, Double(hex & 0xFF) / 255)
    }
}

extension InkColour {
    /// The accent as the ink of a mark on the screen (Contrast adjusts it to what is under it).
    public init(_ accent: Accent) {
        let c = accent.rgb
        self.init(red: c.red, green: c.green, blue: c.blue)
    }
}

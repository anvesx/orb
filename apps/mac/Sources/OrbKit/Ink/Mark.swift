import CoreGraphics

/// How orb marks what it shows (drawing-engine.md section 4.2).
public enum Mark: String, Codable, Sendable, CaseIterable {
    case underline, box, marker, circle, strike, arrow, connect, number, check, cross, frame, spotlight
}

/// SplitMix64: small, fast, and the same numbers for the same seed.
struct Seeded {
    var state: UInt64

    init(_ seed: UInt64) { state = seed }

    mutating func unit() -> CGFloat {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return CGFloat(Double((z ^ (z >> 31)) >> 11) / Double(1 << 53))
    }

    /// A number in −amount…amount.
    mutating func next(_ amount: CGFloat) -> CGFloat { (unit() * 2 - 1) * amount }
}

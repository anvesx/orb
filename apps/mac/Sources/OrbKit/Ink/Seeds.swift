/// Stable seeds for ink. `String.hashValue` is randomised per process, so a mark would look different after a restart.
public enum Seeds {
    /// FNV-1a (64-bit) of `id`, or of `id/part` when a part is named.
    public static func of(_ id: String, _ part: String = "") -> UInt64 {
        let key = part.isEmpty ? id : "\(id)/\(part)"
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}

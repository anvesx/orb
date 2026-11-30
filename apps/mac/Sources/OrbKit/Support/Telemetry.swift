import Foundation
import os

/// A field of a telemetry event. `.words` is what someone said or wrote: private in the log unless `ORB_LOG_TEXT=1`.
public enum LogValue: Sendable, Equatable {
    case int(Int)
    case number(Double)
    case name(String)
    case words(String)
}

/// The logging seam of the drawing and the call (drawing-engine.md section 12, voice-latency.md): events and signposted intervals through `os.Logger`
/// (subsystem `ai.anvesx.orb`). A later sink is one more conformer behind the same calls.
public struct Telemetry: Sendable {
    public static let draw = Telemetry(category: "draw")
    public static let voice = Telemetry(category: "voice")

    let logger: Logger
    let signposter: OSSignposter
    let showWords: Bool

    public init(category: String, showWords: Bool = ProcessInfo.processInfo.environment["ORB_LOG_TEXT"] == "1") {
        logger = Logger(subsystem: "ai.anvesx.orb", category: category)
        signposter = OSSignposter(subsystem: "ai.anvesx.orb", category: category)
        self.showWords = showWords
    }

    public func event(_ name: StaticString, _ fields: KeyValuePairs<String, LogValue>) {
        let (open, words) = Self.line(fields)
        let event = "\(name)"
        if showWords || words.isEmpty {
            logger.log("\(event, privacy: .public) \(open, privacy: .public) \(words, privacy: .public)")
        } else {
            logger.log("\(event, privacy: .public) \(open, privacy: .public) \(words, privacy: .private)")
        }
    }

    /// Runs `body` inside a signpost interval and returns its result with how long it took.
    public func interval<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> (T, ms: Double) {
        let state = signposter.beginInterval(name)
        let start = DispatchTime.now().uptimeNanoseconds
        defer { signposter.endInterval(name, state) }
        let value = try body()
        return (value, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
    }

    /// `key=value` pairs: the open ones, and the words kept apart so the log can redact them.
    static func line(_ fields: KeyValuePairs<String, LogValue>) -> (open: String, words: String) {
        var open: [String] = [], words: [String] = []
        for (key, value) in fields {
            switch value {
            case .int(let n): open.append("\(key)=\(n)")
            case .number(let x): open.append("\(key)=\(String(format: "%.3g", x))")
            case .name(let s): open.append("\(key)=\(s)")
            case .words(let s): words.append("\(key)=\"\(s)\"")
            }
        }
        return (open.joined(separator: " "), words.joined(separator: " "))
    }
}

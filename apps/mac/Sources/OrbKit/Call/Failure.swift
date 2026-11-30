import Foundation

/// What went wrong in a call and what orb says about it (contracts/failures.json, docs/design/failures.md). The worker
/// sends most of them on the bench channel; the app finds the rest on its own (no agent, the agent left, no reply).
/// A fatal one ends the call; a degraded one is shown while the call goes on.
public struct Failure: Equatable, Sendable {
    public enum Severity: String, Sendable { case fatal, degraded }
    public enum Action: String, Sendable, CaseIterable { case tryAgain = "try_again", useCore = "use_core", openSettings = "open_settings" }

    public var code: String
    public var severity: Severity
    /// On the screen, five words at most.
    public var title: String
    /// Spoken once, plain words.
    public var say: String
    public var actions: [Action]
    /// For the log and the inspector; never shown big.
    public var detail: String?

    public init(code: String, severity: Severity, title: String, say: String, actions: [Action], detail: String? = nil) {
        (self.code, self.severity, self.title, self.say, self.actions, self.detail) = (code, severity, title, say, actions, detail)
    }

    public var fatal: Bool { severity == .fatal }

    /// A failure of the catalogue, with a detail.
    public static func named(_ code: String, detail: String? = nil) -> Failure {
        var f = catalogue[code] ?? catalogue["voice_failed"]!
        f.detail = detail
        return f
    }

    /// The worker's bench event: its words when it sent them, else the catalogue's.
    public init?(_ e: BenchEvent) {
        guard e.type == "failure", let code = e["code"]?.string else { return nil }
        var f = Failure.named(code, detail: e["detail"]?.string)
        f.code = code
        if let s = e["severity"]?.string.flatMap(Severity.init(rawValue:)) { f.severity = s }
        if let t = e["title"]?.string, !t.isEmpty { f.title = t }
        if let s = e["say"]?.string, !s.isEmpty { f.say = s }
        if let a = e["actions"] { f.actions = a.array.compactMap { $0.string.flatMap(Action.init(rawValue:)) } }
        self = f
    }

    static func f(_ code: String, _ severity: Severity, _ title: String, _ say: String, _ actions: Action...) -> (String, Failure) {
        (code, Failure(code: code, severity: severity, title: title, say: say, actions: actions))
    }

    public static let catalogue: [String: Failure] = Dictionary(uniqueKeysWithValues: [
        f("service_down", .fatal, "orb's service is off", "I can't reach orb's service on this Mac. Start orb again, then call me.", .tryAgain),
        f("worker_down", .fatal, "Voice is offline", "My voice isn't running right now. Restart orb, then try again.", .tryAgain),
        f("no_agent", .fatal, "Couldn't join the call", "I couldn't join the call. Let's try again.", .tryAgain),
        f("agent_left", .fatal, "orb left the call", "My voice disconnected, so I've ended the call.", .tryAgain),
        f("key_missing", .fatal, "No Gemini key", "There's no Gemini key on this Mac. You can add it in settings.", .openSettings),
        f("key_rejected", .fatal, "Gemini key not working", "Your Gemini key isn't working. You can fix it in settings.", .openSettings),
        f("model_refused", .fatal, "Voice model not available", "Gemini didn't accept this voice model. Pick another one in settings.", .openSettings),
        f("quota", .fatal, "Gemini limit reached", "Gemini's limit is used up for now. Try again in a few minutes.", .tryAgain),
        f("model_lost", .fatal, "Lost connection to Gemini", "I lost my connection to Gemini, so I've ended the call.", .tryAgain, .useCore),
        f("network_lost", .fatal, "No internet", "I can't reach the internet. Check your connection, then try again.", .tryAgain),
        f("context_full", .fatal, "Conversation too long", "This conversation got too long for me. A new call will fix it.", .tryAgain),
        f("brain_failed", .fatal, "orb's brain isn't answering", "My brain isn't answering, so I've ended the call. Try again, or pick another brain.", .tryAgain, .openSettings),
        f("ears_failed", .fatal, "Can't hear you", "I can't hear you right now, so I've ended the call.", .tryAgain),
        f("mouth_failed", .fatal, "Can't speak", "I can't speak right now, so I've ended the call.", .tryAgain),
        f("voice_failed", .fatal, "Something went wrong", "Something went wrong in my voice, so I've ended the call.", .tryAgain),
        f("no_reply", .degraded, "No answer came back", "I didn't get an answer back. Could you say that again?"),
        f("words_lost", .degraded, "Please say that again", "Sorry, I lost what you said. Could you say it again?"),
    ])

    /// The worker's status words: it is recovering, or it is back.
    public static let statuses = ["model_reconnecting": "Reconnecting…", "model_recovered": "Back"]
}

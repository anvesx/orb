import Foundation

/// How a call hears, thinks and speaks: one realtime model, or the voice core's ears, brain and mouth
/// (voice-core.md).
public enum VoiceEngine: String, Codable, Sendable, CaseIterable {
    case live, core

    /// The session config's `voice_mode`.
    public var mode: String { self == .live ? "gemini-live" : "cascade" }
}

/// The voice core's brains the app offers: the id the service knows, and its name.
public enum Brains {
    public static let all: [(id: String, name: String)] = [("gemini-3.5-flash-lite", "Gemini Flash-Lite"),
                                                           ("claude", "Claude (this Mac)")]
    public static let standard = all[0].id
}

/// What the person chose in Settings. Saved in UserDefaults as one JSON value.
public struct Settings: Codable, Equatable, Sendable {
    public var serviceURL = "http://127.0.0.1:8100"
    public var engine = VoiceEngine.live
    /// The voice core's brain, by the id the service knows (`orb_core.gemini.BRAINS`); nil is the service's default.
    public var brain: String?
    /// The voice model and the voice, by the ids the agent service lists (any provider).
    public var voiceModel: String?
    public var voice: String?
    public var accent = Accent.ember
    public var personas = false
    /// Google Search. A new key: the old "search" was off by default and saved as off.
    public var webSearch = true
    public var screen = true
    public var companion = true
    public var bubble = true
    public var idleMinutes = 3.0
    public var doubleTapOption = true
    /// Say a failure out loud with the Mac's voice, as well as show it (docs/design/failures.md).
    public var speakFailures = true
    /// orb may read files (docs/design/file-reading.md): off until the person turns it on, knowing the text goes to
    /// the voice model.
    public var files = false
    /// Where orb may read; empty is the home folder and /Volumes.
    public var fileRoots: [String] = []
    /// Paths the person made private, on top of the built-in ones.
    public var filePrivate: [String] = []
    /// Pages orb may read in one call.
    public var filePages = FileOps.pagesPerCall

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        serviceURL = try c.decodeIfPresent(String.self, forKey: .serviceURL) ?? d.serviceURL
        engine = (try? c.decodeIfPresent(VoiceEngine.self, forKey: .engine)) ?? d.engine
        brain = try c.decodeIfPresent(String.self, forKey: .brain)
        let old = try decoder.container(keyedBy: OldKeys.self)  // saved before the names were provider-neutral
        voiceModel = try c.decodeIfPresent(String.self, forKey: .voiceModel)
            ?? old.decodeIfPresent(String.self, forKey: .geminiModel)
        voice = try c.decodeIfPresent(String.self, forKey: .voice) ?? old.decodeIfPresent(String.self, forKey: .geminiVoice)
        accent = (try? c.decodeIfPresent(Accent.self, forKey: .accent)) ?? d.accent
        personas = try c.decodeIfPresent(Bool.self, forKey: .personas) ?? d.personas
        webSearch = try c.decodeIfPresent(Bool.self, forKey: .webSearch) ?? d.webSearch
        screen = try c.decodeIfPresent(Bool.self, forKey: .screen) ?? d.screen
        companion = try c.decodeIfPresent(Bool.self, forKey: .companion) ?? d.companion
        bubble = try c.decodeIfPresent(Bool.self, forKey: .bubble) ?? d.bubble
        idleMinutes = try c.decodeIfPresent(Double.self, forKey: .idleMinutes) ?? d.idleMinutes
        doubleTapOption = try c.decodeIfPresent(Bool.self, forKey: .doubleTapOption) ?? d.doubleTapOption
        speakFailures = try c.decodeIfPresent(Bool.self, forKey: .speakFailures) ?? d.speakFailures
        files = try c.decodeIfPresent(Bool.self, forKey: .files) ?? d.files
        fileRoots = try c.decodeIfPresent([String].self, forKey: .fileRoots) ?? d.fileRoots
        filePrivate = try c.decodeIfPresent([String].self, forKey: .filePrivate) ?? d.filePrivate
        filePages = try c.decodeIfPresent(Int.self, forKey: .filePages) ?? d.filePages
    }

    enum OldKeys: String, CodingKey { case geminiModel, geminiVoice }

    static let key = "orb.settings"

    public static func load(_ defaults: UserDefaults = .standard) -> Settings {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
    }

    public func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    public var serviceBase: URL { URL(string: serviceURL) ?? URL(string: Settings().serviceURL)! }

    public var config: SessionConfig {
        // the voice core has its own brain: the realtime model, personas and search are the live engine's
        engine == .live
            ? SessionConfig(geminiModel: voiceModel, geminiVoice: voice, geminiPersonas: personas,
                            geminiSearch: webSearch, geminiScreen: screen, files: files ? true : nil)
            : SessionConfig(voiceMode: engine.mode, geminiVoice: voice, geminiScreen: screen, brain: brain)
    }
}

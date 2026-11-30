import Foundation

/// Text from a context provider, as the agent service takes it (decision 0020): a name, never a path.
public struct Source: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case markdown, text, pdf, document, code }
    public var name: String
    public var kind: Kind
    public var text: String

    public init(name: String, kind: Kind, text: String) {
        self.name = name
        self.kind = kind
        self.text = text
    }
}

/// How much of a source went into the prompt.
public struct SourceUse: Codable, Equatable, Sendable {
    public var name: String
    public var kind: String
    public var chars: Int
    public var used: Int
    public var whole: Bool
}

/// The voice settings of a session: Gemini Live, or the voice core ("cascade", decision 0024).
public struct SessionConfig: Codable, Equatable, Sendable {
    public var voiceMode = "gemini-live"
    public var geminiModel: String?
    public var geminiVoice: String?
    public var geminiPersonas: Bool?
    public var geminiSearch: Bool?
    public var geminiScreen: Bool?
    public var brain: String?
    /// The file tools (docs/design/file-reading.md): the app answers `orb.files`.
    public var files: Bool?

    public init(voiceMode: String = "gemini-live", geminiModel: String? = nil, geminiVoice: String? = nil,
                geminiPersonas: Bool? = nil, geminiSearch: Bool? = nil, geminiScreen: Bool? = nil, brain: String? = nil,
                files: Bool? = nil) {
        self.brain = brain
        self.files = files
        self.voiceMode = voiceMode
        self.geminiModel = geminiModel
        self.geminiVoice = geminiVoice
        self.geminiPersonas = geminiPersonas
        self.geminiSearch = geminiSearch
        self.geminiScreen = geminiScreen
    }

    enum CodingKeys: String, CodingKey {
        case voiceMode = "voice_mode", geminiModel = "gemini_model", geminiVoice = "gemini_voice"
        case geminiPersonas = "gemini_personas", geminiSearch = "gemini_search", geminiScreen = "gemini_screen", brain
        case files
    }
}

public struct SessionInfo: Decodable, Equatable, Sendable {
    public var id: String
    public var topic: String
    public var sources: [SourceUse]
}

public struct VoiceStatus: Decodable, Equatable, Sendable {
    public var url: String
    public var dev: Bool
    public var local: Bool
    public var livekit: Bool?
    public var worker: Bool?
}

public struct VoiceToken: Decodable, Equatable, Sendable {
    public var url: String
    public var room: String
    public var identity: String
    public var token: String
}

public struct GeminiOptions: Decodable, Equatable, Sendable {
    public var available: Bool
    public var models: [String]
    public var defaultModel: String
    public var voices: [String]
    public var defaultVoice: String

    enum CodingKeys: String, CodingKey {
        case available, models, voices, defaultModel = "default_model", defaultVoice = "default_voice"
    }
}

/// The voices orb can speak with (`GET /v1/voices`, notch-ui.md section 5), from whichever provider the service uses.
public struct VoiceCatalog: Decodable, Equatable, Sendable {
    public var provider: String
    public var defaultVoice: String
    public var voices: [VoiceInfo]

    public init(provider: String = "", defaultVoice: String = "", voices: [VoiceInfo] = []) {
        (self.provider, self.defaultVoice, self.voices) = (provider, defaultVoice, voices)
    }

    enum CodingKeys: String, CodingKey { case provider, voices, defaultVoice = "default" }
}

public struct VoiceInfo: Decodable, Equatable, Sendable, Identifiable {
    public enum Gender: String, Decodable, Sendable { case female, male }
    public var id: String
    public var name: String
    public var tone: String
    public var gender: Gender?
    /// The path of a short WAV of this voice.
    public var sample: String

    public init(id: String, name: String, tone: String, gender: Gender?, sample: String) {
        (self.id, self.name, self.tone, self.gender, self.sample) = (id, name, tone, gender, sample)
    }
}

/// A box the vision model found (`POST /v1/ground`): `box` is [ymin, xmin, ymax, xmax], 0 to 1000 over the image.
public struct GroundBox: Codable, Equatable, Sendable {
    public var box: [Int]
    public var label: String
    public var confidence: Double?

    public init(box: [Int], label: String = "", confidence: Double? = nil) {
        self.box = box
        self.label = label
        self.confidence = confidence
    }
}

/// What the service can do with a model behind it (`GET /v1/models`): each capability's model, nil without a key.
public struct Capabilities: Decodable, Equatable, Sendable {
    public var locate: String?
    public var sketch: String?

    public init(locate: String? = nil, sketch: String? = nil) {
        self.locate = locate
        self.sketch = sketch
    }
}

/// `POST /v1/sketch` (drawing-engine.md section 9.3): what to explain, or with `previous` and `change`, what to revise.
public struct SketchRequest: Encodable, Equatable, Sendable {
    /// Base64 of a JPEG of the screen.
    public var image: String?
    public var about: String
    public var title: String
    public var beats: [String]
    public var layout: String
    public var context: String
    public var previous: DiagramSpec?
    public var change: String?

    public init(image: Data?, about: String, title: String, beats: [String], layout: String, context: String,
                previous: DiagramSpec? = nil, change: String? = nil) {
        self.image = image?.base64EncodedString()
        (self.about, self.title, self.beats, self.layout, self.context) = (about, title, beats, layout, context)
        (self.previous, self.change) = (previous, change)
    }
}

public struct Sketched: Decodable, Equatable, Sendable {
    public var spec: DiagramSpec
    public var ms: Int
    public var provider: String
    public var model: String
    public var repaired: Bool

    public init(spec: DiagramSpec, ms: Int = 0, provider: String = "", model: String = "", repaired: Bool = false) {
        (self.spec, self.ms, self.provider, self.model, self.repaired) = (spec, ms, provider, model, repaired)
    }
}

public struct AgentError: Error, Equatable, LocalizedError {
    public var status: Int  // 0: no answer
    public var message: String
    /// A failure code of contracts/failures.json, when the service sent one (a refused call: "worker_down").
    public var code: String?
    public var errorDescription: String? { message }

    public init(status: Int, message: String, code: String? = nil) {
        self.status = status
        self.message = message
        self.code = code
    }

    public var isMissingSession: Bool { status == 404 }
}

/// The agent service's HTTP API, as the app uses it.
public protocol AgentAPI: Sendable {
    func health() async throws -> Bool
    func voiceStatus() async throws -> VoiceStatus?
    func gemini() async throws -> GeminiOptions
    func createSession(topic: String, config: SessionConfig, sources: [Source]) async throws -> SessionInfo
    func saveConfig(session: String, config: SessionConfig) async throws
    func token(session: String) async throws -> VoiceToken
    /// The session's state for the inspector, or nil when it has not changed since `version`.
    func state(session: String, since version: Int?) async throws -> [String: JSONValue]?
    /// Where a described thing is on a JPEG of the screen. `strict` checks every answer on its crop.
    func ground(image: Data, query: String, strict: Bool) async throws -> [GroundBox]
    func capabilities() async throws -> Capabilities
    /// A diagram for a card, written by the service's sketch model.
    func sketch(_ request: SketchRequest) async throws -> Sketched
    func voices() async throws -> VoiceCatalog
    /// A voice's sample WAV; the first one can take a few seconds while the service makes it.
    func voiceSample(_ voice: VoiceInfo) async throws -> Data
}

extension AgentAPI {
    public func voices() async throws -> VoiceCatalog { VoiceCatalog() }
    public func voiceSample(_ voice: VoiceInfo) async throws -> Data { Data() }
}

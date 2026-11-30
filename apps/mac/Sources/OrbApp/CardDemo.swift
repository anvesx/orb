import AppKit
import OrbKit

/// `ORB_DRAW_DEMO=card`: a scripted call with no network. orb "explains" a cached read: the paper and title go down,
/// a fixed diagram arrives after a writer-like pause, its three beats draw in step with a scripted transcript, then a
/// mark finds a node on the card, the card is revised, the revision undone and everything erased. The model, canvas,
/// pacer and renderer are the real ones; only the voice and the agent service are stand-ins. `ORB_DRAW_DEMO_SIZE`
/// (large, full) asks for a bigger card, `ORB_DRAW_DEMO_LAYOUT` (column, …) another template; `ORB_DRAW_DEMO_MARK` makes the mark a text one on that word of the real screen.
@MainActor
enum CardDemo {
    static var wanted: Bool { ProcessInfo.processInfo.environment["ORB_DRAW_DEMO"] == "card" }

    static let beats = ["a request comes in", "the cache answers hits", "misses go to the database"]
    static let transcript = "Sure. So a request comes in from the app. It asks the cache first, and the cache answers "
        + "hits straight away. Only when it has nothing, misses go to the database, which is slower but always right."
    nonisolated static let writerPause: Duration = .milliseconds(1200)

    nonisolated static let layout = ProcessInfo.processInfo.environment["ORB_DRAW_DEMO_LAYOUT"]
        .flatMap(DiagramSpec.Layout.init(rawValue:)) ?? .row

    nonisolated static let spec = DiagramSpec(
        layout: layout,
        nodes: [.init(id: "req", label: "Request", shape: .pill),
                .init(id: "cache", label: "Cache", tone: .accent, detail: "hit: answer now"),
                .init(id: "db", label: "Database", shape: .drum)],
        edges: [.init(from: "req", to: "cache"), .init(from: "cache", to: "db", label: "miss")],
        beats: [.init(reveals: ["req"]), .init(reveals: ["cache", "req>cache"]), .init(reveals: ["db", "cache>db"])])

    nonisolated static let revised = DiagramSpec(
        layout: layout,
        nodes: [.init(id: "req", label: "Request", shape: .pill), .init(id: "cdn", label: "CDN", tone: .good),
                .init(id: "cache", label: "Cache", tone: .accent, detail: "hit: answer now"),
                .init(id: "db", label: "Database", shape: .drum)],
        edges: [.init(from: "req", to: "cdn"), .init(from: "cdn", to: "cache"), .init(from: "cache", to: "db", label: "miss")],
        beats: [.init(reveals: ["req", "cdn", "req>cdn"]), .init(reveals: ["cache", "cdn>cache"]),
                .init(reveals: ["db", "cache>db"])])

    static func model(screen: MacScreen, voice: DemoVoice) -> AppModel {
        var settings = Settings.load()
        settings.screen = true
        settings.companion = true
        return AppModel(transport: voice, screen: DemoScreen(real: screen), settings: settings, microphone: { true },
                        makeAPI: { _ in DemoAPI() })
    }

    static func run(_ model: AppModel, _ voice: DemoVoice) async {
        try? await Task.sleep(for: .seconds(1))
        model.talkDown()
        model.talkUp()
        guard let canvas = await voice.handler(CanvasOp.method) else { return }
        func op(_ step: String, _ json: String) async {
            let answer = await canvas(json)
            Telemetry.draw.event("draw.demo", ["step": .name(step), "answer": .name(answer)])
        }
        let quoted = beats.map { "\"\($0)\"" }.joined(separator: ",")
        let size = ProcessInfo.processInfo.environment["ORB_DRAW_DEMO_SIZE"].map { #","size":""# + $0 + #"""# } ?? ""
        await op("explain", #"{"v":2,"op":"explain","opId":"d1","about":"how a read goes through a cache","title":"Read path","layout":"row","beats":["# + quoted + "]" + size + "}")
        await voice.send(.agentState(.speaking))
        for (k, word) in transcript.split(separator: " ").enumerated() {
            await voice.send(.orbWords(segment: "demo", chunk: (k == 0 ? "" : " ") + word))
            try? await Task.sleep(for: .seconds(1 / Pacer.wordsPerSecond))
        }
        await voice.send(.agentState(.listening))
        try? await Task.sleep(for: .seconds(4))
        if let word = ProcessInfo.processInfo.environment["ORB_DRAW_DEMO_MARK"] {  // a text on the real screen, by OCR
            await op("mark", #"{"v":2,"op":"mark","opId":"d2","target":""# + word + #"","kind":"text","style":"box","note":"here"}"#)
        } else {
            await op("mark", #"{"v":2,"op":"mark","opId":"d2","target":"the cache","kind":"visual","style":"circle","note":"hits"}"#)
        }
        try? await Task.sleep(for: .seconds(3))
        await op("erase", #"{"v":2,"op":"erase","opId":"d3","id":"last"}"#)
        await op("revise", #"{"v":2,"op":"revise","opId":"d4","id":"c1","change":"put a CDN before the cache"}"#)
        try? await Task.sleep(for: .seconds(4))
        await op("undo", #"{"v":2,"op":"undo","opId":"d5"}"#)
        try? await Task.sleep(for: .seconds(3))
        await op("erase", #"{"v":2,"op":"erase","opId":"d6","id":"all"}"#)
        try? await Task.sleep(for: .seconds(3))
        model.hangUp()
    }
}

/// The demo's voice: events come from the script, and the script calls the app's RPC handlers as the worker would.
actor DemoVoice: VoiceTransport {
    nonisolated let levels = AudioLevels()
    var continuation: AsyncStream<VoiceEvent>.Continuation?
    var handlers: [String: @Sendable (String) async -> String] = [:]

    func connect(url: String, token: String) async throws -> AsyncStream<VoiceEvent> {
        let (stream, c) = AsyncStream<VoiceEvent>.makeStream()
        continuation = c
        c.yield(.agentJoined)
        return stream
    }

    func send(_ event: VoiceEvent) { continuation?.yield(event) }
    func setMicrophone(_ on: Bool) async throws {}
    func serve(_ method: String, _ handler: @escaping @Sendable (String) async -> String) async { handlers[method] = handler }
    func startScreen() async -> ScreenSink? { nil }
    func disconnect() async { continuation?.finish() }

    /// The handler for `method` once the call serves it, nil after 10 s.
    func handler(_ method: String) async -> (@Sendable (String) async -> String)? {
        for _ in 0..<200 {
            if let h = handlers[method] { return h }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }
}

/// The agent service as the demo needs it: a call that always starts, and a writer that answers the fixed diagram.
struct DemoAPI: AgentAPI {
    func health() async throws -> Bool { true }
    func voiceStatus() async throws -> VoiceStatus? {
        try Self.decode(#"{"url":"demo","dev":true,"local":true,"livekit":true,"worker":true}"#)
    }
    func gemini() async throws -> GeminiOptions {
        try Self.decode(#"{"available":true,"models":["demo"],"default_model":"demo","voices":["demo"],"default_voice":"demo"}"#)
    }
    func createSession(topic: String, config: SessionConfig, sources: [Source]) async throws -> SessionInfo {
        try Self.decode(#"{"id":"demo","topic":"Demo","sources":[]}"#)
    }
    func saveConfig(session: String, config: SessionConfig) async throws {}
    func token(session: String) async throws -> VoiceToken {
        try Self.decode(#"{"url":"demo","room":"demo","identity":"demo","token":"demo"}"#)
    }
    func state(session: String, since version: Int?) async throws -> [String: JSONValue]? { nil }
    func ground(image: Data, query: String, strict: Bool) async throws -> [GroundBox] { [] }
    func capabilities() async throws -> Capabilities { Capabilities(sketch: "demo:fixed") }
    func sketch(_ request: SketchRequest) async throws -> Sketched {
        try await Task.sleep(for: CardDemo.writerPause)
        return Sketched(spec: request.previous == nil ? CardDemo.spec : CardDemo.revised, ms: 1200, provider: "demo",
                        model: "fixed")
    }

    static func decode<T: Decodable>(_ json: String) throws -> T { try JSONDecoder().decode(T.self, from: Data(json.utf8)) }
}

/// The real screen, with a calm room over the main display when no frame can be captured.
struct DemoScreen: ScreenService {
    let real: MacScreen

    func allowed(ask: Bool) async -> Bool { await real.allowed(ask: ask) }
    func feed(_ sink: ScreenSink?) async { await real.feed(sink) }
    func read() async -> ScreenReading { await real.read() }
    func ground(_ target: Target) async -> Grounded { await real.ground(target) }
    func luma(around rects: [CGRect]) async -> CGFloat? { await real.luma(around: rects) }
    func jpeg() async -> Data? { await real.jpeg() }
    func sketchContext() async -> String { await real.sketchContext() }

    func room() async -> ScreenRoom? {
        if let room = await real.room() { return room }
        return await MainActor.run {
            guard let screen = NSScreen.main, let id = screen.displayID else { return nil }
            let (columns, rows) = (Int(screen.frame.width / BusyGrid.tile), Int(screen.frame.height / BusyGrid.tile))
            return ScreenRoom(displayID: id, frameID: 0,
                              grid: BusyGrid(origin: screen.frame.origin, columns: columns, rows: rows,
                                             busyness: [CGFloat](repeating: 0, count: columns * rows)),
                              avoid: screen.chrome, pointer: NSEvent.mouseLocation)
        }
    }
}

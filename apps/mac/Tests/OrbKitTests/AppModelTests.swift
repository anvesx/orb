import Foundation
import Testing
@testable import OrbKit

final class FakeAPI: AgentAPI, @unchecked Sendable {
    var created: [(topic: String, sources: [Source])] = []
    var missing: Set<String> = []
    var nextID = 0
    var status = VoiceStatus(url: "wss://x", dev: false, local: false, livekit: true, worker: true)

    func health() async throws -> Bool { true }
    func voiceStatus() async throws -> VoiceStatus? { status }
    func gemini() async throws -> GeminiOptions {
        GeminiOptions(available: true, models: ["m"], defaultModel: "m", voices: ["Kore"], defaultVoice: "Kore")
    }
    func createSession(topic: String, config: SessionConfig, sources: [Source]) async throws -> SessionInfo {
        created.append((topic, sources))
        nextID += 1
        return SessionInfo(id: "s\(nextID)", topic: topic, sources: sources.map {
            SourceUse(name: $0.name, kind: $0.kind.rawValue, chars: $0.text.count, used: $0.text.count, whole: true) })
    }
    func saveConfig(session: String, config: SessionConfig) async throws {
        if missing.contains(session) { throw AgentError(status: 404, message: "There is no session \(session).") }
    }
    var tokenError: AgentError?
    func token(session: String) async throws -> VoiceToken {
        if let tokenError { throw tokenError }
        return VoiceToken(url: "wss://x", room: "orb-\(session)", identity: "u", token: "t")
    }
    func state(session: String, since version: Int?) async throws -> [String: JSONValue]? { nil }
    func ground(image: Data, query: String, strict: Bool) async throws -> [GroundBox] { [] }
    var abilities = Capabilities(locate: "google:l", sketch: "google:s")
    var sketches: [SketchRequest] = []
    var sketchAnswer: Result<Sketched, AgentError> = .failure(AgentError(status: 502, message: "no spec"))
    var sketchDelay: Duration = .zero
    func capabilities() async throws -> Capabilities { abilities }
    func sketch(_ request: SketchRequest) async throws -> Sketched {
        sketches.append(request)
        try await Task.sleep(for: sketchDelay)
        return try sketchAnswer.get()
    }
}

final class FakeTransport: VoiceTransport, @unchecked Sendable {
    let levels = AudioLevels()
    var mic: [Bool] = []
    var continuation: AsyncStream<VoiceEvent>.Continuation?

    func connect(url: String, token: String) async throws -> AsyncStream<VoiceEvent> {
        let (stream, c) = AsyncStream<VoiceEvent>.makeStream()
        continuation = c
        return stream
    }
    var served: [String: @Sendable (String) async -> String] = [:]
    var told: [String] = []
    var screens = 0

    func setMicrophone(_ on: Bool) async throws { mic.append(on) }
    func serve(_ method: String, _ handler: @escaping @Sendable (String) async -> String) async { served[method] = handler }
    func tellAgent(_ method: String, _ payload: String) async { told.append(payload) }
    func startScreen() async -> ScreenSink? {
        screens += 1
        return { _ in }
    }
    func disconnect() async { continuation?.finish() }
}

final class FakeScreen: ScreenService, @unchecked Sendable {
    var allow = true
    var fed: [Bool] = []
    var reading = ScreenReading(app: "Preview", window: "pricing.pdf", screenText: "Launch on the third of March")
    var grounded: Grounded = .found(anchor: .screen(displayID: 1, rects: [CGRect(x: 1, y: 2, width: 30, height: 10)], frameID: 3),
                                    by: .text, matches: 1, confidence: nil)
    var asked: [Target] = []
    var missing: Set<String> = []
    var around: CGFloat?
    var prepared = 0

    func allowed(ask: Bool) async -> Bool { allow }
    func prepare() async { prepared += 1 }
    func feed(_ sink: ScreenSink?) async { fed.append(sink != nil) }
    func read() async -> ScreenReading { reading }
    func ground(_ target: Target) async -> Grounded {
        asked.append(target)
        return missing.contains(target.what) ? .notFound("\"\(target.what)\" is not on the screen.") : grounded
    }

    func luma(around rects: [CGRect]) async -> CGFloat? { around }
    var calm: ScreenRoom?
    func room() async -> ScreenRoom? { calm }
    func jpeg() async -> Data? { Data([0xFF, 0xD8]) }
}

@MainActor
func waitFor(_ ok: () -> Bool) async {
    for _ in 0..<200 where !ok() { try? await Task.sleep(for: .milliseconds(5)) }
}

@MainActor @Suite struct AppModelTests {
    let api = FakeAPI(), transport = FakeTransport(), screen = FakeScreen()

    func model(screenOn: Bool = true) -> AppModel {
        var settings = Settings()
        settings.idleMinutes = 10
        settings.screen = screenOn
        return AppModel(transport: transport, screen: screen, settings: settings, microphone: { true },
                        makeAPI: { [api] _ in api })
    }

    /// docs/design/file-reading.md: the app answers the file tools in every call; off says so, on reads and shows it.
    @Test func theFileToolsAreAnsweredOnlyWhenThePersonTurnedThemOn() async throws {
        let home = try TempHome()
        defer { home.remove() }
        let off = model()
        off.talkDown()
        await waitFor { transport.served[FileOps.method] != nil }
        let refused = await transport.served[FileOps.method]!(#"{"op":"read","path":"~/Desktop/notes.md"}"#)
        #expect(refused == FileOps.refusal(.off))
        #expect(off.settings.config.files == nil)

        var settings = Settings()
        settings.files = true
        settings.fileRoots = [home.root.path]
        let other = FakeTransport()
        let on = AppModel(transport: other, screen: screen, settings: settings, microphone: { true }, makeAPI: { [api] _ in api })
        #expect(on.settings.config.files == true)
        on.talkDown()
        await waitFor { other.served[FileOps.method] != nil }
        let read = await other.served[FileOps.method]!(#"{"op":"read","path":"\#(home.path("Desktop/notes.md"))"}"#)
        #expect(read.contains("Call the bank"))
        #expect(on.reading == "notes.md" && on.events.contains { $0.hasSuffix("read " + home.path("Desktop/notes.md")) })
        let secret = await other.served[FileOps.method]!(#"{"op":"read","path":"~/.ssh/id_rsa"}"#)
        #expect(secret.contains(#""code":"private""#))
    }

    @Test func settingsSavedBeforeFileReadingStillLoad() throws {
        let old = #"{"serviceURL":"http://127.0.0.1:8100","screen":true,"webSearch":false}"#
        let s = try JSONDecoder().decode(Settings.self, from: Data(old.utf8))
        #expect(!s.files && s.fileRoots.isEmpty && s.filePrivate.isEmpty && s.filePages == FileOps.pagesPerCall)
        #expect(!s.webSearch)
    }

    /// The agent service learns the switch from the call's config: without it the worker gives Gemini no file tools.
    @Test func theCallsConfigCarriesTheFileSwitch() throws {
        var s = Settings()
        s.files = true
        let body = String(decoding: try JSONEncoder().encode(s.config), as: UTF8.self)
        #expect(body.contains(#""files":true"#))
        s.files = false
        #expect(!String(decoding: try JSONEncoder().encode(s.config), as: UTF8.self).contains("files"))
    }

    @Test func aPressMakesASessionJoinsAndOpensTheMic() async {
        let m = model()
        m.talkDown()
        await waitFor { m.call.phase == .live }
        #expect(api.created.map(\.topic) == ["Open discussion"] && api.created[0].sources.isEmpty)
        #expect(m.sessionID == "s1")
        await waitFor { transport.mic == [true] }
        transport.continuation?.yield(.orbWords(segment: "r1", chunk: "Hello."))
        await waitFor { m.captions.orb == "Hello." }
        #expect(m.captions.orb == "Hello.")
    }

    @Test func aForgottenSessionIsMadeAgain() async {
        let m = model()
        m.talkDown(); m.talkUp()
        await waitFor { m.call.phase == .live }
        m.hangUp()
        api.missing = ["s1"]  // the service restarted
        m.talkDown()
        await waitFor { m.sessionID == "s2" }
        #expect(api.created.count == 2)
    }

    @Test func aBlockedVoiceIsAFailureWithWhatToDo() async {
        api.status.worker = false
        let m = model()
        m.talkDown()
        await waitFor { m.call.failure != nil }
        #expect(m.call.phase == .idle && m.call.failure?.code == "worker_down" && m.call.failure?.actions == [.tryAgain])
    }

    @Test func aServiceThatDoesNotAnswerOrRefusesTheCallIsAFailure() async {
        api.tokenError = AgentError(status: 503, message: "The voice worker is not running.", code: "worker_down")
        let m = model()
        m.talkDown()
        await waitFor { m.call.failure != nil }
        #expect(m.call.failure?.code == "worker_down" && m.call.failure?.detail == "The voice worker is not running.")
        api.tokenError = AgentError(status: 0, message: "The orb service does not answer.")
        m.dismissFailure()
        m.retry()
        await waitFor { m.call.failure != nil }
        #expect(m.call.failure?.code == "service_down" && m.serviceUp == false)
    }

    @Test func aCallSharesTheScreenAndAnswersTheScreenTools() async throws {
        let m = model()
        m.talkDown()
        await waitFor { m.sharing }
        #expect(transport.screens == 1 && screen.fed == [true] && m.screenAllowed == true)
        let read = await transport.served[ScreenRPC.read]!("{}")
        #expect(read.contains("\"app\":\"Preview\"") && m.seeing == "Preview · pricing.pdf")
        let marked = await transport.served[CanvasOp.method]!(
            #"{"v":2,"op":"mark","opId":"a1","target":"third of March","kind":"text","style":"box","note":"date"}"#)
        #expect(marked == #"{"by":"text","found":true,"id":"a1","matches":1}"#)
        #expect(screen.asked == [Target("third of March", kind: .text)])
        #expect(m.canvas.focus?.kind == .mark(.box) && m.canvas.focus?.note == "date")
        screen.grounded = .notFound("\"refund policy\" is not on the screen.")
        let missed = await transport.served[CanvasOp.method]!(#"{"v":2,"op":"mark","opId":"a2","target":"refund policy","kind":"text"}"#)
        #expect(missed.contains("\"found\":false") && m.canvas.annotations.count == 1)
        #expect(await transport.served[CanvasOp.method]!(#"{"v":2,"op":"erase","opId":"a3","id":"all"}"#) == #"{"erased":1}"#)
        #expect(await transport.served[CanvasOp.method]!(#"{"v":2,"op":"undo","opId":"a4"}"#) == #"{"undone":"erase all"}"#)
        for op in [#"{"v":2,"op":"explain","opId":"b1","about":"a","title":"t","beats":["x y","z w"]}"#,
                   #"{"v":2,"op":"revise","opId":"b2","id":"c1","change":"c"}"#,
                   #"{"v":2,"op":"erase","opId":"b4","id":"m1"}"#] {
            #expect(await transport.served[CanvasOp.method]!(op).contains("\"error\""))
        }
        #expect(await transport.served[CanvasOp.method]!("nonsense").contains("did not understand"))
        m.hangUp()
        await waitFor { screen.fed == [true, false] }
        #expect(m.canvas.annotations.isEmpty && !m.sharing)
    }

    @Test func everyStyleDrawsAndAConnectGroundsBothEndsOnTheLumaAroundThem() async {
        let m = model()
        m.talkDown()
        await waitFor { m.sharing }
        screen.around = 0.9
        let spot = await transport.served[CanvasOp.method]!(#"{"v":2,"op":"mark","opId":"a0","target":"robot","kind":"visual","style":"spotlight"}"#)
        #expect(spot.contains("\"found\":true") && m.canvas.focus?.kind == .mark(.spotlight))
        let linked = await transport.served[CanvasOp.method]!(
            #"{"v":2,"op":"mark","opId":"a1","target":"Price","kind":"text","style":"connect","to":"Total","toKind":"text"}"#)
        #expect(linked.contains("\"found\":true"))
        #expect(screen.asked.suffix(2) == [Target("Price", kind: .text), Target("Total", kind: .text)])
        guard case .found(let anchor, _, _, _) = screen.grounded else { return }
        #expect(m.canvas.focus?.kind == .mark(.connect, to: anchor) && m.canvas.focus?.luma == 0.9)
        let loose = await transport.served[CanvasOp.method]!(#"{"v":2,"op":"mark","opId":"a2","target":"Price","kind":"text","style":"connect"}"#)
        #expect(loose.contains("\"error\"") && loose.contains("second target"))
        screen.missing = ["Total"]
        let half = await transport.served[CanvasOp.method]!(
            #"{"v":2,"op":"mark","opId":"a3","target":"Price","kind":"text","style":"connect","to":"Total","toKind":"text"}"#)
        #expect(half.contains("\"found\":false") && half.contains("The second end"))
        #expect(await transport.served[CanvasOp.method]!(#"{"v":2,"op":"erase","opId":"a4","id":"a1"}"#) == #"{"erased":1}"#)
        #expect(m.canvas.annotations.map(\.id) == ["a0"])
    }

    @Test func withTheScreenOffNothingIsSharedAndTheToolsSaySo() async {
        let m = model(screenOn: false)
        m.talkDown()
        await waitFor { transport.served[CanvasOp.method] != nil }
        #expect(transport.screens == 0 && screen.fed.isEmpty)
        #expect(await transport.served[ScreenRPC.read]!("{}").contains("turned off screen sharing"))
        #expect(await transport.served[CanvasOp.method]!(#"{"v":2,"op":"undo","opId":"x"}"#).contains("turned off screen sharing"))
    }

    @Test func withoutThePermissionTheCallGoesOnWithVoiceOnly() async {
        screen.allow = false
        let m = model()
        m.talkDown()
        await waitFor { m.screenAllowed == false }
        #expect(m.call.phase == .live && transport.screens == 0 && !m.sharing)
    }

    @Test func marksGoWhenYouTalkButNotOnOrbsOwnEcho() async {
        let m = model()
        m.talkDown()
        await waitFor { transport.served[CanvasOp.method] != nil }
        _ = await transport.served[CanvasOp.method]!(#"{"v":2,"op":"mark","opId":"a1","target":"robot","kind":"visual","style":"circle"}"#)
        #expect(m.canvas.annotations.count == 1)
        transport.continuation?.yield(.agentState(.speaking))
        transport.continuation?.yield(.youSpeaking(true))
        await waitFor { m.call.agent == .speaking && m.youSpeaking }
        #expect(m.canvas.annotations.count == 1 && m.canvas.expires == .distantFuture)
        transport.continuation?.yield(.agentState(.listening))
        transport.continuation?.yield(.youSpeaking(true))
        await waitFor { m.canvas.annotations.isEmpty }
        #expect(m.canvas.annotations.isEmpty)
    }

    @Test func orbsWordsAndSpeechPaceTheCardAndNoCardMeansIdle() async {
        let m = model()
        m.talkDown()
        await waitFor { m.call.phase == .live }
        transport.continuation?.yield(.agentState(.speaking))
        transport.continuation?.yield(.orbWords(segment: "r1", chunk: "Sure, "))
        await waitFor { m.captions.orb == "Sure, " }
        #expect(m.reveals.isEmpty)
        let beats = [PacerBeat(cue: "first the request", natural: ["a": Timing(start: 0, duration: 1)]),
                     PacerBeat(cue: "then the cache", natural: ["b": Timing(start: 0, duration: 1)])]
        m.cardReady(id: "c1", beats: beats)
        #expect(m.reveals.map(\.beat) == [0])
        transport.continuation?.yield(.orbWords(segment: "r1", chunk: "then the cache"))
        await waitFor { m.reveals.count == 2 }
        #expect(m.reveals.map(\.how) == [.cue, .cue])
        #expect(m.pacer.waiting == 0)
    }
}

@MainActor @Suite struct CardFlowTests {
    let api = FakeAPI(), transport = FakeTransport(), screen = FakeScreen()
    static let spec = DiagramSpec(layout: .row,
                                  nodes: [.init(id: "req", label: "Request"), .init(id: "cache", label: "Cache", tone: .accent),
                                          .init(id: "db", label: "Database", shape: .drum)],
                                  edges: [.init(from: "req", to: "cache"), .init(from: "cache", to: "db", label: "miss")],
                                  beats: [.init(reveals: ["req"]), .init(reveals: ["cache", "req>cache"]),
                                          .init(reveals: ["db", "cache>db"])])
    static let explain = #"{"v":2,"op":"explain","opId":"c1","about":"how a read goes through the cache","title":"Read path","beats":["a request comes in","the cache answers hits","misses go to the database"],"layout":"row"}"#

    init() {
        screen.calm = ScreenRoom(displayID: 1, frameID: 3,
                           grid: BusyGrid(columns: 60, rows: 40, busyness: [CGFloat](repeating: 0.1, count: 2400)),
                           avoid: [CGRect(x: 0, y: 936, width: 1440, height: 24)], pointer: CGPoint(x: 1300, y: 100))
        api.sketchAnswer = .success(Sketched(spec: Self.spec, ms: 2100, provider: "google", model: "flash"))
    }

    func live() async -> AppModel {
        var settings = Settings()
        settings.screen = true
        let m = AppModel(transport: transport, screen: screen, settings: settings, microphone: { true },
                         makeAPI: { [api] _ in api })
        m.talkDown()
        await waitFor { transport.served[CanvasOp.method] != nil && m.call.phase == .live && m.canSketch != nil }
        return m
    }

    func op(_ json: String) async -> String { await transport.served[CanvasOp.method]!(json) }

    @Test func theScreensTextIsReadAheadWhenYouStopSpeaking() async {
        let m = await live()
        await waitFor { m.sharing }
        transport.continuation?.yield(.youSpeaking(true))
        await waitFor { m.youSpeaking }
        #expect(screen.prepared == 0)
        transport.continuation?.yield(.youSpeaking(false))
        await waitFor { screen.prepared == 1 }
        #expect(screen.prepared == 1 && m.youStoppedAt != nil)
        transport.continuation?.yield(.agentState(.speaking))
        await waitFor { m.youStoppedAt == nil }
        #expect(m.youStoppedAt == nil)  // the wait was logged once
    }

    @Test func explainPutsThePaperDownAtOnceThenTheDiagramPacedToOrbsWords() async {
        api.sketchDelay = .milliseconds(150)
        let m = await live()
        #expect(await op(Self.explain) == #"{"beats":3,"id":"c1","started":true}"#)
        let paper = m.canvas.focus!
        #expect(paper.card?.body == .pending(about: "how a read goes through the cache") && paper.card?.title == "Read path")
        #expect(paper.anchor.bounds.size == CalmSpace.paper(beats: 3) && !paper.anchor.bounds.intersects(screen.calm!.avoid[0]))
        transport.continuation?.yield(.agentState(.speaking))
        transport.continuation?.yield(.orbWords(segment: "r1", chunk: "So a request comes in"))
        await waitFor { m.canvas.focus?.card?.revealed == 1 }
        #expect(m.canvas.focus?.card?.spec == Self.spec && m.reveals.map(\.beat) == [0])
        #expect(api.sketches.first?.beats.count == 3 && api.sketches.first?.image != nil && api.sketches.first?.previous == nil)
        transport.continuation?.yield(.orbWords(segment: "r1", chunk: ", and the cache answers hits"))
        await waitFor { m.canvas.focus?.card?.revealed == 2 }
        #expect(m.reveals.map(\.how) == [.late, .cue])
        transport.continuation?.yield(.agentState(.listening))
        await waitFor { m.canvas.focus?.card?.revealed == 3 }
        #expect(m.reveals.last?.how == .end)
        transport.continuation?.yield(.youSpeaking(true))
        await waitFor { m.youSpeaking }
        #expect(m.canvas.annotations.map(\.id) == ["c1"])
    }

    /// The voice core (voice-core.md sections 4, 5): the brain wrote the spec, so no writer is called; the card and
    /// each beat wait for orb's words; a reply that never plays draws nothing.
    @Test func anInlineCardWaitsForItsWordsAndNoWriterIsCalled() async {
        let m = await live()
        let card = #"{"v":2,"op":"explain","opId":"c1","title":"Read path","layout":"row","reply":"speech_a","atWord":3,"beatWords":[3,8],"spec":{"layout":"row","nodes":[{"id":"req","label":"Request","shape":"box","tone":"plain","detail":""},{"id":"cache","label":"Cache","shape":"box","tone":"accent","detail":""}],"edges":[{"from":"req","to":"cache","label":""}],"beats":[{"reveals":["req"]},{"reveals":["cache","req>cache"]}]}}"#
        let dropped = #"{"v":2,"op":"mark","opId":"m9","target":"Total","kind":"text","style":"box","note":"","reply":"speech_early","atWord":0}"#
        #expect(await op(card) == #"{"beats":2,"id":"c1","started":true}"#)
        _ = await op(dropped)
        #expect(m.canvas.annotations.isEmpty)  // nothing shows before its reply plays
        _ = await op(#"{"v":2,"op":"play","opId":"p1","reply":"speech_a"}"#)
        transport.continuation?.yield(.agentState(.speaking))
        transport.continuation?.yield(.orbWords(segment: "s1", chunk: "Here is how it goes. "))
        await waitFor { m.canvas.focus?.card?.revealed == 1 }
        #expect(m.canvas.annotations.map(\.id) == ["c1"] && api.sketches.isEmpty)
        transport.continuation?.yield(.orbWords(segment: "s1", chunk: "The cache answers the request first."))
        await waitFor { m.canvas.focus?.card?.revealed == 2 }
        #expect(m.canvas.annotations.map(\.id) == ["c1"])  // the early reply's mark never drew
    }

    @Test func aCutReplyDrawsNothingMore() async {
        let m = await live()
        _ = await op(#"{"v":2,"op":"play","opId":"p1","reply":"speech_a"}"#)
        _ = await op(#"{"v":2,"op":"mark","opId":"m1","target":"Total","kind":"text","style":"box","note":"","reply":"speech_a","atWord":6}"#)
        _ = await op(#"{"v":2,"op":"cut","opId":"x1","reply":"speech_a"}"#)
        transport.continuation?.yield(.orbWords(segment: "s1", chunk: "one two three four five six seven"))
        transport.continuation?.yield(.agentState(.listening))
        try? await Task.sleep(for: .seconds(WordGate.grace + 0.2))
        #expect(m.canvas.annotations.isEmpty)
    }

    @Test func aNodeOfTheCardOnScreenIsWhatAMarkFinds() async {
        let m = await live()
        _ = await op(Self.explain)
        await waitFor { m.canvas.focus?.card?.spec != nil }
        m.draw(.reveal("c1", upTo: 2))
        let circled = await op(#"{"v":2,"op":"mark","opId":"a1","target":"the cache","kind":"visual","style":"circle"}"#)
        #expect(circled.contains(#""by":"card""#) && screen.asked.isEmpty)
        let node = m.canvas.annotations[0].card!.layout(on: m.canvas.annotations[0].anchor.bounds)!.diagram.nodes[1]
        #expect(m.canvas.focus?.anchor.rects == [node.frame])
        _ = await op(#"{"v":2,"op":"mark","opId":"a2","target":"Database","kind":"text","style":"box"}"#)
        #expect(screen.asked == [Target("Database", kind: .text)])  // not drawn yet: the screen is asked
    }

    @Test func reviseSendsTheDiagramAndTheChangeAndShowsTheNewOneWhole() async {
        let m = await live()
        _ = await op(Self.explain)
        await waitFor { m.canvas.focus?.card?.spec != nil }
        #expect(await op(#"{"v":2,"op":"revise","opId":"r1","id":"c9","change":"x"}"#).contains("no card c9"))
        var cdn = Self.spec
        cdn.nodes.insert(.init(id: "cdn", label: "CDN"), at: 1)
        cdn.beats[0].reveals.append("cdn")
        api.sketchAnswer = .success(Sketched(spec: cdn))
        #expect(await op(#"{"v":2,"op":"revise","opId":"r2","id":"c1","change":"put a CDN first"}"#) == #"{"id":"c1","started":true}"#)
        await waitFor { m.canvas.focus?.card?.spec == cdn }
        #expect(m.canvas.focus?.card?.revealed == 3)
        #expect(api.sketches.last?.previous == Self.spec && api.sketches.last?.change == "put a CDN first")
        #expect(await op(#"{"v":2,"op":"undo","opId":"u1"}"#) == #"{"undone":"revise c1"}"#)
        #expect(m.canvas.focus?.card?.spec == Self.spec)
    }

    @Test func eraseAndUndoGoThroughTheCanvasHistory() async {
        let m = await live()
        _ = await op(Self.explain)
        #expect(await op(#"{"v":2,"op":"erase","opId":"x1","id":"last"}"#) == #"{"erased":1}"#)
        #expect(m.canvas.annotations.isEmpty)
        #expect(await op(#"{"v":2,"op":"undo","opId":"x2"}"#) == #"{"undone":"erase c1"}"#)
        #expect(m.canvas.annotations.map(\.id) == ["c1"])
        #expect(await op(#"{"v":2,"op":"undo","opId":"x3"}"#) == #"{"undone":"explain c1"}"#)
        #expect(await op(#"{"v":2,"op":"undo","opId":"x4"}"#).contains("nothing to undo"))
    }

    @Test func aWriterThatFailsTakesThePaperAwayAndNoKeySaysSoAtOnce() async {
        api.sketchAnswer = .failure(AgentError(status: 502, message: "The sketch model failed."))
        let m = await live()
        #expect(await op(Self.explain).contains("\"started\":true"))
        await waitFor { m.canvas.annotations.isEmpty }
        #expect(m.canvas.annotations.isEmpty && m.canvas.history.count == 1)
        api.abilities.sketch = nil
        m.hangUp()
        await waitFor { m.call.phase == .idle }
        m.talkDown()
        await waitFor { m.call.phase == .live && m.canSketch == false }
        #expect(await op(Self.explain) == #"{"error":"Explanations need a model key in the agent service."}"#)
        #expect(await op(#"{"v":2,"op":"explain","opId":"e3","about":"a","beats":["one"]}"#).contains("error"))
    }

    @Test func withoutAFrameThereIsNowhereToPutTheCard() async {
        screen.calm = nil
        let m = await live()
        #expect(await op(Self.explain).contains("can't see the screen"))
        #expect(m.canvas.annotations.isEmpty)
    }
}

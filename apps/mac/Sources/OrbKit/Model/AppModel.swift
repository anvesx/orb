import AVFoundation
import Foundation
import Observation
import os

let trace = Logger(subsystem: "ai.anvesx.orb", category: "call")

/// The one model that the UI reads. It runs the call machine's effects and talks to the service, the voice
/// transport and the context providers. The UI calls its intents only.
@MainActor @Observable
public final class AppModel {
    public struct Timing: Sendable {
        public var tail: Duration = .milliseconds(300)
        public var agentJoin: Duration = .seconds(15)
        /// An agent that left may come back: LiveKit sends the job again after its process crashed (about 1 s).
        public var agentGone: Duration = .seconds(6)
        /// The longest "thinking" after the person's turn before orb says no answer came.
        public var reply: Duration = .seconds(25)
        /// How long a degraded failure stays on screen.
        public var failureShown: Duration = .seconds(8)
        public init() {}
    }

    public private(set) var call = CallState()
    public private(set) var captions = Captions()
    /// What orb has drawn on the screen (screen-canvas.md section 4); the companion goes to its focus.
    public private(set) var canvas = CanvasState()
    /// Where orb's words have got the card being drawn (drawing-engine.md section 8); idle while there is no card.
    public private(set) var pacer = PacerState()
    /// The beats of the current card to reveal, in order, with the time each starts.
    public private(set) var reveals: [BeatReveal] = []
    /// The voice core's drawings, each held until orb says its word.
    public private(set) var gate = WordGateState()
    /// The caption segment of the reply that plays; nil until its first words arrive.
    @ObservationIgnored var gateSegment: String?
    @ObservationIgnored var lastPlayedSegment: String?
    @ObservationIgnored var cardReadyAt: Date?
    /// Whether the agent service has a model to write diagrams (nil: not known yet), read at the call's start.
    public private(set) var canSketch: Bool?
    /// "Preview · pricing.pdf": what orb last read on the screen in this call.
    public private(set) var seeing: String?
    /// "notes.md": the file orb last read in this call (docs/design/file-reading.md); the inspector's events list them all.
    public private(set) var reading: String?
    @ObservationIgnored var fileOps: FileOps?
    /// Whether orb may capture the screen (nil: not asked yet).
    public private(set) var screenAllowed: Bool?
    /// Whether the call's screen track is on.
    public private(set) var sharing = false
    public private(set) var sessionID: String?
    public private(set) var serviceUp: Bool?
    public private(set) var gemini: GeminiOptions?
    /// The voices the service offers, for the voice picker.
    public private(set) var voices: VoiceCatalog?
    public private(set) var youSpeaking = false
    /// When you last stopped speaking, until orb's reply starts: the person's side of each turn's wait.
    public private(set) var youStoppedAt: Date?
    /// A problem that does not end the call (a worker error, a reply with no words).
    public private(set) var notice: String?
    public private(set) var events: [String] = []
    /// The inspector's view of the session (polled while the inspector is open) and the call's latency table.
    public private(set) var engine: EngineView?
    public private(set) var turnLog = TurnLog()
    @ObservationIgnored var engineSession: String?
    public var settings: Settings { didSet { settings.save() } }
    /// How the talk shortcut reads, for the hints (the app sets it).
    public var talkShortcut = "⌥ Space"
    /// Why the double tap of ⌥ cannot work, or nil (the app sets it: it needs the Accessibility permission).
    public var doubleTapBlocked: String?

    public let screen: ScreenService?
    public var levels: AudioLevels { transport.levels }
    public var warning: String? { call.warning ?? notice }

    let transport: VoiceTransport
    let makeAPI: @Sendable (URL) -> AgentAPI
    let timing: Timing
    let microphone: @Sendable () async -> Bool
    @ObservationIgnored var tasks: [String: Task<Void, Never>] = [:]
    /// The frame of the display each card is on: a card's layout stays inside it (CalmSpace.inner).
    @ObservationIgnored var cardDisplays: [String: CGRect] = [:]
    @ObservationIgnored var micChain: Task<Void, Never>?
    /// Says a failure with the Mac's own voice (the app's FailureVoice); the backend that failed can't speak.
    @ObservationIgnored let announce: @MainActor (Failure) -> Void

    public init(transport: VoiceTransport, screen: ScreenService? = nil, settings: Settings = .load(),
                timing: Timing = Timing(), microphone: @escaping @Sendable () async -> Bool = AppModel.askMicrophone,
                makeAPI: @escaping @Sendable (URL) -> AgentAPI = { AgentClient(base: $0) },
                announce: @escaping @MainActor (Failure) -> Void = { _ in }) {
        self.announce = announce
        self.transport = transport
        self.screen = screen
        self.settings = settings
        self.timing = timing
        self.makeAPI = makeAPI
        self.microphone = microphone
    }

    var api: AgentAPI { makeAPI(settings.serviceBase) }

    // MARK: - Intents

    /// A failure's "Try again": a new hands-free call.
    public func retry() {
        guard call.phase == .idle else { return }
        send(.toggleHandsFree)
    }

    /// A failure's "Use Core": the voice core, then a new call.
    public func useCore() {
        settings.engine = .core
        retry()
    }

    public func dismissFailure() { send(.failureDismissed) }

    public func talkDown() { send(.talkDown) }
    public func talkUp() { send(.talkUp) }
    public func hangUp() { send(.hangUp) }
    public func toggleHandsFree() { send(.toggleHandsFree) }
    public func newSession() { send(.newSession) }

    /// Is the service up, which Gemini options does it have, and may orb see the screen.
    public func refresh() {
        tasks["refresh"]?.cancel()
        tasks["refresh"] = Task {
            let api = self.api
            serviceUp = (try? await api.health()) ?? false
            gemini = try? await api.gemini()
            if let catalog = try? await api.voices(), !catalog.voices.isEmpty { voices = catalog }
            if let screen { screenAllowed = await screen.allowed(ask: false) }
        }
    }

    /// A voice's sample WAV, or nil when the service can't make one.
    public func sample(_ voice: VoiceInfo) async -> Data? {
        try? await api.voiceSample(voice)
    }

    /// Polls the session's state every 0.7 s while `on` (the web page's rate on this machine).
    public func inspect(_ on: Bool) {
        cancel("poll")
        guard on else { return }
        tasks["poll"] = Task { [weak self] in
            while !Task.isCancelled {
                await self?.poll()
                try? await Task.sleep(for: .milliseconds(700))
            }
        }
    }

    func poll() async {
        guard let sid = sessionID else { return }
        if engineSession != sid { engine = nil; engineSession = sid }
        do {
            if let state = try await api.state(session: sid, since: engine?.version), sid == sessionID {
                engine = EngineView(state: state)
            }
        } catch let e as AgentError where e.isMissingSession && sid == sessionID {
            run(.forgetSession)  // the service restarted: the next call makes the session again
        } catch {}
    }

    // MARK: - The machine

    public func send(_ event: CallEvent) {
        let (next, effects) = CallMachine.reduce(call, event)
        trace.debug("event \(String(describing: event), privacy: .public) -> \(String(describing: next.phase), privacy: .public) mic \(next.micOn) hands-free \(next.handsFree) effects \(String(describing: effects), privacy: .public)")
        call = next
        effects.forEach(run)
    }

    func run(_ effect: CallEffect) {
        switch effect {
        case .prepare:
            notice = nil
            captions = Captions()
            turnLog = TurnLog()
            seeing = nil
            reading = nil
            canSketch = nil
            tasks["prepare"] = Task { await prepare() }
            tasks["capabilities"] = Task { [api] in canSketch = (try? await api.capabilities()).map { $0.sketch != nil } }
        case .cancelPrepare:
            cancel("prepare")
        case .connect(let token):
            tasks["call"] = Task { await connect(token) }
        case .disconnect:
            (["call", "tail", "join", "idle", "pacer", "gate", "gone", "reply", "failure"]
             + tasks.keys.filter { $0.hasPrefix("sketch:") }).forEach(cancel)
            youSpeaking = false
            draw(.callEnded)
            pacer = PacerState()
            gate = WordGateState()
            cardDisplays = [:]
            reveals = []
            sharing = false
            Task { [screen] in
                await screen?.feed(nil)
                await transport.disconnect()
            }
        case .setMic(let on):
            micChain = Task { [previous = micChain, transport] in
                await previous?.value
                try? await transport.setMicrophone(on)
            }
        case .turn(let signal):
            Task { [transport] in await transport.tellAgent("orb.turn", #"{"turn":"\#(signal.rawValue)"}"#) }
        case .startTail:
            after("tail", timing.tail) { $0.send(.tailElapsed) }
        case .startAgentJoinTimer:
            after("join", timing.agentJoin) { $0.send(.agentJoinTimeout) }
        case .cancelAgentJoinTimer:
            cancel("join")
        case .restartIdleTimer:
            after("idle", .seconds(settings.idleMinutes * 60)) { $0.send(.idleTimeout) }
        case .forgetSession:
            sessionID = nil
        case .announce(let f):
            Telemetry.voice.event("call.failure", ["code": .name(f.code), "severity": .name(f.severity.rawValue),
                                                   "detail": .name(f.detail ?? "")])
            if settings.speakFailures { announce(f) }
        case .startFailureTimer:
            after("failure", timing.failureShown) { $0.send(.failureTimeout) }
        case .startAgentGoneTimer:
            after("gone", timing.agentGone) { $0.send(.agentGoneTimeout) }
        case .cancelAgentGoneTimer:
            cancel("gone")
        case .startReplyTimer:
            after("reply", timing.reply) { $0.send(.replyTimeout) }
        case .cancelReplyTimer:
            cancel("reply")
        }
    }

    func after(_ name: String, _ delay: Duration, _ then: @escaping @MainActor (AppModel) -> Void) {
        tasks[name]?.cancel()
        tasks[name] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            then(self)
        }
    }

    func cancel(_ name: String) {
        tasks[name]?.cancel()
        tasks[name] = nil
    }

    // MARK: - Effects

    func prepare() async {
        guard await microphone() else { return send(.micDenied) }
        do {
            let api = self.api
            if let block = try await voiceBlock(api) { return send(.failure(block)) }
            let sid = try await session(api)
            let token = try await api.token(session: sid)
            try Task.checkCancellation()
            send(.prepared(token))
        } catch is CancellationError {
        } catch let e as AgentError where e.status == 0 {
            serviceUp = false
            send(.failure(.named("service_down", detail: e.message)))
        } catch let e as AgentError where e.code != nil {
            send(.failure(.named(e.code!, detail: e.message)))
        } catch {
            send(.prepareFailed(error.localizedDescription))
        }
    }

    /// Why a call cannot start (docs/design/failures.md), or nil.
    func voiceBlock(_ api: AgentAPI) async throws -> Failure? {
        guard let status = try await api.voiceStatus() else {
            return .named("voice_failed", detail: "Voice is off: the orb service has no LiveKit settings (LIVEKIT_URL and its keys).")
        }
        serviceUp = true
        if status.livekit == false {  // LiveKit Cloud unreachable is the internet; a local server is orb's own
            return .named(status.local ? "worker_down" : "network_lost", detail: "The voice server (LiveKit) does not answer.")
        }
        if status.worker == false { return .named("worker_down", detail: "The voice worker is not running. Start it with make dev-gemini.") }
        if (try? await api.gemini())?.available == false {
            return .named("key_missing", detail: "orb's voice needs GOOGLE_API_KEY in the orb repo's .env.")
        }
        return nil
    }

    /// The session of this context: the current one with the current config, or a new one with the sources.
    /// A 404 means the service restarted and forgot it, so a new one gets the sources again.
    func session(_ api: AgentAPI) async throws -> String {
        if let sid = sessionID {
            do {
                try await api.saveConfig(session: sid, config: settings.config)
                return sid
            } catch let e as AgentError where e.isMissingSession {
                sessionID = nil
            }
        }
        let info = try await api.createSession(topic: "Open discussion", config: settings.config, sources: [])
        sessionID = info.id
        return info.id
    }

    func connect(_ token: VoiceToken) async {
        let stream: AsyncStream<VoiceEvent>
        do {
            stream = try await transport.connect(url: token.url, token: token.token)
        } catch {
            return send(.connectFailed(Self.explain(error, url: token.url)))
        }
        guard !Task.isCancelled else { return }
        send(.joined)
        await serveFiles()
        await shareScreen()
        for await event in stream { handle(event) }
        send(.disconnected(nil))
    }

    /// The screen tools are always answered (a call with the screen off says so); the track starts when the setting
    /// is on and macOS allows it.
    func shareScreen() async {
        guard let screen else { return }
        await transport.serve(ScreenRPC.read) { [weak self] _ in await self?.answerRead() ?? "{}" }
        await transport.serve(CanvasOp.method) { [weak self] payload in await self?.answerCanvas(payload) ?? "{}" }
        guard settings.screen else { return }
        screenAllowed = await screen.allowed(ask: true)
        guard screenAllowed == true, call.phase == .live, let sink = await transport.startScreen() else { return }
        guard call.phase == .live else { return }
        sharing = true
        await screen.feed(sink)
        trace.debug("screen shared")
    }

    /// The file tools are answered in every call (a call with them off says so), with a new page budget each call.
    func serveFiles() async {
        let s = settings
        fileOps = s.files ? FileOps(access: FileAccess(roots: s.fileRoots, deny: s.filePrivate), pageBudget: s.filePages) : nil
        await transport.serve(FileOps.method) { [weak self] payload in await self?.answerFiles(payload) ?? "{}" }
    }

    func answerFiles(_ payload: String) async -> String {
        guard settings.files, let ops = fileOps else { return FileOps.refusal(.off) }
        let t0 = Date.now
        let (answer, done) = await ops.answer(payload)
        if let done {
            if done.ok, done.op == "read" { reading = URL(fileURLWithPath: done.path).lastPathComponent }
            log("\(done.op) \(done.ok ? "" : "refused ")\(done.path)")
        }
        // the path stays on this Mac: the inspector's events and the local log, never telemetry's attributes
        Telemetry.voice.event("files.op", ["op": .name(done?.op ?? "bad"), "ok": .name("\(done?.ok ?? false)"),
                                           "bytes": .int(answer.utf8.count),
                                           "ms": .int(Int(Date.now.timeIntervalSince(t0) * 1000))])
        return answer
    }

    func answerRead() async -> String {
        guard let screen, settings.screen else { return CanvasAnswer.failed(Self.screenOff).json }
        let (answer, reading) = await ScreenRPC.answerRead(screen)
        seeing = reading.seeing
        trace.debug("screen read: \(answer.utf8.count) bytes")
        return answer
    }

    static let screenOff = "The person turned off screen sharing in orb."

    func answerCanvas(_ payload: String) async -> String {
        guard let screen, settings.screen else { return CanvasAnswer.failed(Self.screenOff).json }
        guard let op = CanvasOp.decode(payload) else { return CanvasAnswer.failed("orb did not understand the op.").json }
        Telemetry.draw.event("draw.op", ["op": .name(op.op.rawValue), "opId": .name(op.opId),
                                         "style": .name(op.style?.rawValue ?? op.layout ?? ""),
                                         "beats": .int(op.beats?.count ?? 0), "id": .name(op.id ?? "")])
        let answer = switch op.op {
        case .mark:
            if let reply = op.reply {
                await mark(op, on: screen) { [weak self] a in
                    self?.gated(.hold(reply: reply, [Held(at: op.atWord ?? 0, item: .add(a, opID: op.opId))]))
                }
            } else {
                await mark(op, on: screen)
            }
        case .explain:
            if let reply = op.reply, let spec = op.spec { await card(op, spec: spec, reply: reply, on: screen) }
            else { await explain(op, on: screen) }
        case .revise: revise(op, on: screen)
        case .erase where op.reply != nil, .undo where op.reply != nil: held(op)
        case .erase: erase(op)
        case .undo: undo()
        case .play: played(op.reply ?? "")
        case .cut: cut(op.reply ?? "")
        }
        if let error = answer.error {
            Telemetry.draw.event("draw.error", ["op": .name(op.op.rawValue), "opId": .name(op.opId), "error": .name(error)])
        }
        return answer.json
    }

    func erase(_ op: CanvasOp) -> CanvasAnswer {
        guard let id = op.id else { return .failed("Erase needs an id, \"last\" or \"all\".") }
        let ids = canvas.ids([id])
        guard !ids.isEmpty || id == "all" else { return .failed("There is nothing called \(id) on the screen.") }
        draw(.erase([id]))
        Telemetry.draw.event("draw.erase", ["ids": .name(ids.joined(separator: ",")), "removed": .int(ids.count)])
        return .erased(ids.count)
    }

    func undo() -> CanvasAnswer {
        guard let edit = canvas.undoable else { return .failed("There is nothing to undo.") }
        draw(.undo(at: .now))
        Telemetry.draw.event("draw.undo", ["undone": .name(edit.what), "left": .int(canvas.history.count)])
        return .undone(edit.what)
    }

    static let noSketchModel = "Explanations need a model key in the agent service."

    /// Paper and title down at once, in the calmest place near the topic; the diagram is written in the background.
    func explain(_ op: CanvasOp, on screen: ScreenService) async -> CanvasAnswer {
        guard canSketch != false else { return .failed(Self.noSketchModel) }
        let cues = (op.beats ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let about = op.about, !about.isEmpty, (2...6).contains(cues.count) else {
            return .failed("An explanation needs what it is about and 2 to 6 phrases you will say.")
        }
        guard let room = await screen.room() else { return .failed("orb can't see the screen yet.") }
        guard call.phase == .live else { return .failed("The call ended.") }
        let id = op.opId  // the worker's id, so its tool answers before the card exists (voice-latency.md LAT-2)
        let title = op.title.flatMap { $0.isEmpty ? nil : $0 } ?? about
        let size = op.size.flatMap(Card.Size.init(rawValue:)) ?? .normal
        draw(.add(Annotation(id: id, kind: .card(.pending(title: title, about: about, cues: cues, size: size)),
                             anchor: place(id, beats: cues.count, size: size, in: room)),
                  opID: op.opId, at: .now))
        write(id, on: screen) { jpeg, context in
            SketchRequest(image: jpeg, about: about, title: title, beats: cues, layout: op.layout ?? "auto", context: context)
        }
        return .explaining(id: id, beats: cues.count)
    }

    /// The room card `a` may use: its display less the margins (CalmSpace.inner), as the renderer uses it.
    func cardRoom(_ a: Annotation) -> CGRect? { cardDisplays[a.id].map(CalmSpace.inner) }

    /// The paper of card `id`: the calmest place on the display, near the newest mark.
    func place(_ id: String, beats: Int, size: Card.Size = .normal, in room: ScreenRoom) -> Anchor {
        let marks = canvas.annotations.filter { $0.card == nil && $0.anchor.displayID == room.displayID }
        let topic = marks.last.map { CGPoint(x: $0.anchor.bounds.midX, y: $0.anchor.bounds.midY) }
        let (placed, ms) = Telemetry.draw.interval("card.place") {
            CalmSpace.place(beats: beats, size: size, in: room, marks: marks.flatMap(\.anchor.rects), topic: topic)
        }
        cardDisplays[id] = room.grid.bounds
        let p = placed.paper.integral
        Telemetry.draw.event("draw.card.placed", [
            "id": .name(id), "display": .int(Int(room.displayID)), "rect": .name("\(Int(p.minX)),\(Int(p.minY)) \(Int(p.width))x\(Int(p.height))"),
            "size": .name(size.rawValue), "busyness": .number(Double(placed.busyness)), "scale": .number(Double(placed.scale)),
            "fallback": .name("\(placed.fallback)"), "ms": .number(ms),
        ])
        return .screen(displayID: room.displayID, rects: [placed.paper], frameID: room.frameID)
    }

    /// A voice core card: the brain wrote its spec, so it is laid out now and held, with its beats, until orb says
    /// their words (voice-core.md section 4). No writer is called.
    func card(_ op: CanvasOp, spec: DiagramSpec, reply: String, on screen: ScreenService) async -> CanvasAnswer {
        let count = max(1, spec.beats.count)
        guard let fixed = spec.repaired(beats: count) else { return .failed("A card needs 2 to 12 nodes.") }
        guard let room = await screen.room() else { return .failed("orb can't see the screen yet.") }
        guard call.phase == .live else { return .failed("The call ended.") }
        let card = Card(title: op.title ?? "", body: .diagram(fixed), beats: fixed.beats.map { Beat(cue: "", reveals: $0.reveals) })
        let at = op.atWord ?? 0
        let starts = op.beatWords ?? []
        let annotation = Annotation(id: op.opId, kind: .card(card), anchor: place(op.opId, beats: count, in: room))
        gated(.hold(reply: reply, [Held(at: at, item: .add(annotation, opID: op.opId))] + (0..<count).map { k in
            Held(at: max(at, k < starts.count ? starts[k] : at), item: .reveal(card: op.opId, upTo: k + 1))
        }))
        Telemetry.draw.event("draw.card.inline", ["id": .name(op.opId), "nodes": .int(fixed.nodes.count),
                                                  "edges": .int(fixed.edges.count), "beats": .int(count),
                                                  "repaired": .name("\(fixed != spec)"), "at_word": .int(at)])
        return .explaining(id: op.opId, beats: count)
    }

    /// The voice core's erase or undo: applied at its word, after the drawings of the reply before it.
    func held(_ op: CanvasOp) -> CanvasAnswer {
        guard let reply = op.reply else { return .failed("orb did not understand the op.") }
        if op.op == .erase, op.id == nil { return .failed("Erase needs an id, \"last\" or \"all\".") }
        let event: CanvasEvent = op.op == .erase ? .erase([op.id!]) : .undo(at: .now)
        gated(.hold(reply: reply, [Held(at: op.atWord ?? 0, item: .edit(event))]))
        return CanvasAnswer()
    }

    func played(_ reply: String) -> CanvasAnswer {
        // the captions may already hold this reply's first words, or still the last reply's
        let fresh = captions.orbSegment != lastPlayedSegment && !captions.orbSegment.isEmpty
        gateSegment = fresh ? captions.orbSegment : nil
        lastPlayedSegment = gateSegment ?? captions.orbSegment
        gated(.play(reply, words: fresh ? WordGate.words(captions.orb) : 0))
        Telemetry.draw.event("draw.play", ["reply": .name(reply), "held": .int(gate.held[reply]?.count ?? 0)])
        return CanvasAnswer()
    }

    func cut(_ reply: String) -> CanvasAnswer {
        let dropped = gate.held[reply]?.count ?? 0
        gated(.cut(reply))
        Telemetry.draw.event("draw.cut", ["reply": .name(reply), "dropped": .int(dropped)])
        return CanvasAnswer()
    }

    func gated(_ event: WordGateEvent) {
        let (next, items) = WordGate.reduce(gate, event)
        gate = next
        for item in items {
            switch item {
            case .add(let a, let opID):
                draw(.add(a, opID: opID, at: .now))
                if a.isMark, call.agent == .speaking { draw(.orbSpeaking) }  // it stays while orb talks about it
            case .reveal(let card, let upTo): draw(.reveal(card, upTo: upTo))
            case .edit(let event): draw(event)
            }
        }
        guard let deadline = gate.deadline else { return cancel("gate") }
        after("gate", .seconds(max(0, deadline.timeIntervalSinceNow))) { $0.gated(.tick(.now)) }
    }

    func revise(_ op: CanvasOp, on screen: ScreenService) -> CanvasAnswer {
        guard let id = op.id, let card = canvas.annotations.first(where: { $0.id == id })?.card else {
            return .failed("There is no card \(op.id ?? "") on the screen.")
        }
        guard let change = op.change, !change.isEmpty else { return .failed("Say what to change on the card.") }
        guard let previous = card.spec else { return .failed("Card \(id) is still being drawn. Revise it once it is up.") }
        guard canSketch != false else { return .failed(Self.noSketchModel) }
        write(id, on: screen) { jpeg, context in
            SketchRequest(image: jpeg, about: card.title.isEmpty ? change : card.title, title: card.title,
                          beats: card.beats.map(\.cue), layout: previous.layout.rawValue, context: context,
                          previous: previous, change: change)
        }
        return .revising(id: id)
    }

    static let sketchBudget: Duration = .seconds(12)

    /// Asks the writer for card `id`'s diagram with the frame and the text around the pointer, then draws it.
    func write(_ id: String, on screen: ScreenService,
               _ request: @escaping @Sendable (Data?, String) -> SketchRequest) {
        let api = self.api
        tasks["sketch:\(id)"] = Task { [weak self] in
            async let jpeg = screen.jpeg()
            async let context = screen.sketchContext()
            let asked = request(await jpeg, await context)
            let t0 = Date.now
            let outcome = await within(Self.sketchBudget) { try await api.sketch(asked) }
            guard !Task.isCancelled, let self else { return }
            self.drew(id, outcome, ms: Date.now.timeIntervalSince(t0) * 1000)
        }
    }

    func drew(_ id: String, _ outcome: Result<Sketched, Error>?, ms: Double) {
        tasks["sketch:\(id)"] = nil
        guard let annotation = canvas.annotations.first(where: { $0.id == id }), let card = annotation.card else {
            return Telemetry.draw.event("draw.sketch", ["id": .name(id), "ms": .number(ms), "error": .name("the card is gone")])
        }
        let revising = card.spec != nil
        func fail(_ why: String) {
            Telemetry.draw.event("draw.sketch", ["id": .name(id), "ms": .number(ms), "revise": .name("\(revising)"),
                                                 "error": .name(why)])
            if !revising { draw(.withdraw(id)) }
        }
        let sketched: Sketched
        switch outcome {
        case nil: return fail("no answer in \(Self.sketchBudget)")
        case .failure(let error): return fail(error.localizedDescription)
        case .success(let s): sketched = s
        }
        guard let spec = sketched.spec.repaired(beats: card.beats.count) else { return fail("fewer than 2 nodes") }
        let drawn = card.drawing(spec)
        Telemetry.draw.event("draw.sketch", [
            "id": .name(id), "ms": .number(ms), "ms_writer": .int(sketched.ms), "provider": .name(sketched.provider),
            "model": .name(sketched.model), "nodes": .int(spec.nodes.count), "edges": .int(spec.edges.count),
            "repaired": .name("\(sketched.repaired || spec != sketched.spec)"), "revise": .name("\(revising)"),
        ])
        // the anchor stays: the renderer redraws a card whose anchor moves. Every layout of the card (the ink, these
        // beats, a mark on its node) uses the same anchor and room, so they agree
        let (layout, msLayout) = Telemetry.draw.interval("sketch.layout") {
            drawn.layout(on: annotation.anchor.bounds, within: cardRoom(annotation))!
        }
        Telemetry.draw.event("draw.layout", [
            "id": .name(id), "template": .name(layout.diagram.layout.rawValue), "asked": .name(spec.layout.rawValue),
            "scale": .number(Double(layout.diagram.scale)),
            "min_font": .number(Double(Lettering.label.size * layout.diagram.scale)), "ms": .number(msLayout),
            "problems": .int(layout.problems.count), "first_problem": .name(layout.problems.first.map { "\($0)" } ?? ""),
            "paper": .name("\(Int(layout.paper.minX)),\(Int(layout.paper.minY)) \(Int(layout.paper.width))x\(Int(layout.paper.height))"),
        ])
        draw(.revise(id, spec: spec))
        if revising {
            let (before, after) = (Set(card.spec?.parts ?? []), Set(spec.parts))
            Telemetry.draw.event("draw.revise", ["id": .name(id), "added": .int(after.subtracting(before).count),
                                                 "removed": .int(before.subtracting(after).count),
                                                 "kept": .int(after.intersection(before).count)])
        } else {
            cardReady(id: id, beats: PacerBeat.beats(of: drawn, plan: CardInk.plan(layout, card: id), id: id))
        }
    }

    /// The node of a card on the screen, else wherever the screen's grounders find it.
    func ground(_ target: Target, on screen: ScreenService) async -> Grounded {
        if let anchor = canvas.cardPart(target.what, within: cardRoom) { return .found(anchor: anchor, by: .card, matches: 1, confidence: nil) }
        return await screen.ground(target)
    }

    /// `show` takes the mark when it is held for orb's words (the voice core); without it the mark draws at once.
    func mark(_ op: CanvasOp, on screen: ScreenService, show: ((Annotation) -> Void)? = nil) async -> CanvasAnswer {
        guard let what = op.target, !what.isEmpty, let kind = op.kind else {
            return .failed("A mark needs a target and its kind.")
        }
        let style = op.style ?? .underline
        let second = style == .connect ? op.to.flatMap { to in op.toKind.map { Target(to, kind: $0) } } : nil
        if style == .connect, second == nil || second?.what.isEmpty == true {
            return .failed("A connect mark needs a second target, `to`, and its kind.")
        }
        let t0 = Date.now
        let found = await ground(Target(what, kind: kind), on: screen)
        guard case .found(let anchor, let by, let matches, let confidence) = found else {
            guard case .notFound(let why) = found else { return .failed("orb lost the target.") }
            return .notFound(second == nil ? why : "The first end, \"\(what)\": \(why)")
        }
        var to: Anchor?
        if let second {
            switch await ground(second, on: screen) {
            case .notFound(let why):
                return .notFound("The second end, \"\(second.what)\": \(why)")
            case .found(let other, _, _, _):
                guard other.displayID == anchor.displayID else {
                    return .notFound("\"\(what)\" and \"\(second.what)\" are on different displays.")
                }
                to = other
            }
        }
        let grounded = Date.now.timeIntervalSince(t0) * 1000
        guard call.phase == .live else { return .notFound("The call ended.") }
        let rects = anchor.rects + (to?.rects ?? [])
        let luma = by == .card ? Contrast.luma(CardInk.Palette.standard.paper) : await screen.luma(around: rects)
        let note = op.note ?? ""
        let annotation = Annotation(id: op.opId, kind: .mark(style, to: to), anchor: anchor, note: note, luma: luma)
        if let show { show(annotation) } else { draw(.add(annotation, opID: op.opId, at: .now)) }
        Telemetry.draw.event("draw.mark", [
            "id": .name(op.opId), "style": .name(style.rawValue), "by": .name(by.rawValue), "rects": .int(rects.count),
            "ms_ground": .number(grounded), "luma": .number(Double(luma ?? -1)),
            "ground": .name(luma.map { "\(Contrast.ground($0))" } ?? "unknown"), "note": .words(note),
        ])
        return .found(id: op.opId, by: by, matches: matches, confidence: confidence)
    }

    func draw(_ event: CanvasEvent) {
        canvas = Canvas.reduce(canvas, event)
        guard let expires = canvas.expires, expires != .distantFuture else { return cancel("canvas") }
        after("canvas", .seconds(max(0, expires.timeIntervalSinceNow))) { $0.draw(.tick(.now)) }
    }

    /// A card is laid out and its beats are ready to be paced to orb's words.
    public func cardReady(id: String, beats: [PacerBeat]) {
        reveals = []
        cardReadyAt = .now
        pace(.cardReady(id: id, beats: beats, at: .now))
    }

    func pace(_ event: PacerEvent) {
        let (next, effects) = Pacer.reduce(pacer, event)
        pacer = next
        for case .reveal(let beat) in effects {
            reveals.append(beat)
            draw(.reveal(beat.card, upTo: beat.beat + 1))
            let sinceCard = Int((cardReadyAt.map { beat.at.timeIntervalSince($0) } ?? 0) * 1000)
            Telemetry.draw.event("draw.beat", ["id": .name(beat.card), "k": .int(beat.beat), "how": .name(beat.how.rawValue),
                                               "ms_since_card": .int(sinceCard),
                                               "cue_offset_ms": .int(beat.cueOffset.map { Int($0 * 1000) } ?? -1)])
        }
        guard let deadline = pacer.deadline else { return cancel("pacer") }
        after("pacer", .seconds(max(0, deadline.timeIntervalSinceNow))) { $0.pace(.tick(.now)) }
    }

    func handle(_ event: VoiceEvent) {
        switch event {
        case .agentJoined: send(.agentJoined)
        case .agentLeft: send(.agentLeft)
        case .agentState(let a):
            if a == .speaking, let stopped = youStoppedAt {
                Telemetry.voice.event("turn.wait", ["ms": .int(Int(Date.now.timeIntervalSince(stopped) * 1000))])
                youStoppedAt = nil
            }
            send(.agentState(a))
            draw(a == .speaking ? .orbSpeaking : .orbStopped(at: .now))
            pace(a == .speaking ? .orbSpeaking(at: .now) : .orbStopped(at: .now))
            if a != .speaking { gated(.stopped(.now)) }
        case .youSpeaking(let on):
            youSpeaking = on
            if !on, call.agent != .speaking {
                youStoppedAt = .now
                if sharing { Task { [screen] in await screen?.prepare() } }
            }
            if on {
                send(.youSpeaking)
                if call.agent != .speaking {  // the speakers' echo is not you
                    draw(.youSpoke)
                    pace(.youSpoke)
                }
            }
        case .yourWords(let segment, let text, let final):
            trace.debug("you said (\(final ? "final" : "interim", privacy: .public)): \(text, privacy: .private)")
            captions.yourWords(segment: segment, text: text, final: final)
        case .orbWords(let segment, let chunk):
            if segment != captions.orbSegment { trace.debug("orb starts a reply") }
            captions.orbWords(segment: segment, chunk: chunk)
            pace(.orbWords(captions.orb, at: .now))
            if gate.playing != nil, gateSegment == nil || gateSegment == segment {
                gateSegment = segment
                lastPlayedSegment = segment
                gated(.words(WordGate.words(captions.orb)))
            }
        case .bench(let e):
            bench(e)
        case .reconnecting: send(.reconnecting)
        case .reconnected: send(.reconnected)
        case .disconnected(let why): send(.disconnected(why))
        }
    }

    func bench(_ e: BenchEvent) {
        log(e.summary)
        turnLog.add(e)
        switch e.type {
        case "polished":
            if e["applied"]?.bool == true, let heard = e["heard"]?.string, let text = e["text"]?.string {
                captions.polished(heard: heard, text: text)
            }
        case "error", "stt_error":
            notice = e["error"]?.string
        case "failure":
            if let f = Failure(e) { send(.failure(f)) }
        case "status":
            if let code = e["code"]?.string { send(.status(code)) }
        case "agent_reply":
            notice = e["chars"]?.number == 0 ? "orb wrote no words for this turn. Say it again." : nil
        default: break
        }
    }

    func log(_ line: String) {
        events.insert(Date.now.formatted(date: .omitted, time: .standard) + "  " + line, at: 0)
        if events.count > 200 { events.removeLast() }
    }

    public nonisolated static func askMicrophone() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
        default: false
        }
    }

    static func explain(_ error: Error, url: String) -> String {
        let text = error.localizedDescription
        if text.lowercased().contains("pc connection") || text.lowercased().contains("peer connection") {
            return "The voice signal works, but the audio could not reach the computer that runs orb."
        }
        return "Voice did not start: \(text). The voice server is \(url); check that it and the voice worker run."
    }
}

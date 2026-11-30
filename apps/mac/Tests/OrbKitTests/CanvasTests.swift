import CoreGraphics
import Foundation
import Testing
@testable import OrbKit

struct FakeGrounder: Grounder {
    let source: GroundSource
    var budget: Duration = .seconds(1)
    var answer: [Candidate] = []
    var delay: Duration = .zero
    var fails = false

    func candidates(_ target: Target, in frame: Frame) async throws -> [Candidate] {
        try await Task.sleep(for: delay)
        if fails { throw CocoaError(.featureUnsupported) }
        return answer
    }
}

@Suite struct GroundingTests {
    let frame = Frame(id: 7, displayID: 1, bounds: CGRect(x: 0, y: 0, width: 1500, height: 1000),
                      excluded: [CGRect(x: 650, y: 950, width: 200, height: 40)])
    let here = [CGRect(x: 100, y: 500, width: 200, height: 18)]

    func ground(_ target: Target, _ grounders: [any Grounder], pointer: CGPoint = .zero) async -> Grounded {
        await Grounding(grounders).ground(target, in: frame, pointer: pointer)
    }

    @Test func eachKindGoesToItsGroundersInOrder() {
        #expect(Grounding.route(.text) == [.text, .sight])
        #expect(Grounding.route(.ui) == [.element, .text, .sight])
        #expect(Grounding.route(.visual) == [.sight])
    }

    @Test func aMissFallsThroughToTheNextGrounder() async {
        let result = await ground(Target("Export", kind: .ui), [
            FakeGrounder(source: .element), FakeGrounder(source: .text, fails: true),
            FakeGrounder(source: .sight, answer: [Candidate(rects: here, confidence: 0.8)])])
        #expect(result == .found(anchor: .screen(displayID: 1, rects: here, frameID: 7), by: .sight, matches: 1, confidence: 0.8))
    }

    @Test func aPictureNeverWaitsForText() async {
        let result = await ground(Target("the blue robot", kind: .visual), [
            FakeGrounder(source: .text, answer: [Candidate(rects: here)]), FakeGrounder(source: .sight)])
        #expect(result == .notFound("\"the blue robot\" is not on the screen."))
    }

    @Test func twoEqualMatchesAreCountedAndTheOneNearThePointerWins() async {
        let far = [CGRect(x: 1200, y: 100, width: 100, height: 18)]
        let result = await ground(Target("Save", kind: .text),
                                  [FakeGrounder(source: .text, answer: [Candidate(rects: here), Candidate(rects: far)])],
                                  pointer: CGPoint(x: 1250, y: 110))
        #expect(result == .found(anchor: .screen(displayID: 1, rects: far, frameID: 7), by: .text, matches: 2, confidence: nil))
    }

    @Test func aBetterScoreWinsOverNearness() async {
        let far = [CGRect(x: 1200, y: 100, width: 100, height: 18)]
        let result = await ground(Target("Save", kind: .ui), [FakeGrounder(source: .element, answer: [
            Candidate(rects: far, score: 0.6), Candidate(rects: here, score: 1)])], pointer: CGPoint(x: 1250, y: 110))
        #expect(result == .found(anchor: .screen(displayID: 1, rects: here, frameID: 7), by: .element, matches: 1, confidence: nil))
    }

    @Test func implausibleSightAnswersAreRefused() async {
        let outside = Candidate(rects: [CGRect(x: 1400, y: 900, width: 300, height: 300)])
        let most = Candidate(rects: [CGRect(x: 0, y: 0, width: 1400, height: 900)])
        let island = Candidate(rects: [CGRect(x: 700, y: 955, width: 60, height: 20)])
        let result = await ground(Target("zoom button", kind: .visual), [FakeGrounder(source: .sight, answer: [outside, most, island])])
        #expect(result == .notFound("\"zoom button\" is not on the screen."))
    }

    @Test func aGrounderPastItsBudgetIsNotFoundInTime() async {
        let result = await ground(Target("robot", kind: .visual), [
            FakeGrounder(source: .sight, budget: .milliseconds(20), answer: [Candidate(rects: here)], delay: .seconds(2))])
        #expect(result == .notFound("orb could not find \"robot\" in time."))
    }
}

@Suite struct CanvasReducerTests {
    let t0 = Date(timeIntervalSince1970: 1_000)

    func mark(_ id: String) -> Annotation {
        Annotation(id: id, kind: .mark(.box), anchor: .screen(displayID: 1, rects: [CGRect(x: 0, y: 0, width: 9, height: 9)], frameID: 1))
    }

    @Test func aMarkStaysWhileOrbTalksAndGoesSixSecondsAfter() {
        var s = Canvas.reduce(CanvasState(), .add(mark("a"), opID: "o1", at: t0))
        s = Canvas.reduce(s, .orbSpeaking)
        s = Canvas.reduce(s, .tick(t0 + 60))
        #expect(s.annotations.map(\.id) == ["a"])
        s = Canvas.reduce(s, .orbStopped(at: t0 + 61))
        #expect(Canvas.reduce(s, .tick(t0 + 66)).annotations.count == 1)
        #expect(Canvas.reduce(s, .tick(t0 + 67)).annotations.isEmpty)
    }

    @Test func aMarkOrbNeverTalksAboutGoesAfterTwelveSeconds() {
        var s = Canvas.reduce(CanvasState(), .add(mark("a"), opID: "o1", at: t0))
        s = Canvas.reduce(s, .orbStopped(at: t0 + 1))  // a state change before orb spoke does not shorten it
        #expect(Canvas.reduce(s, .tick(t0 + 11)).annotations.count == 1)
        #expect(Canvas.reduce(s, .tick(t0 + 12)).annotations.isEmpty)
    }

    @Test func theSameOpTwiceDrawsOnceAndTheNewestIsTheFocus() {
        var s = Canvas.reduce(CanvasState(), .add(mark("a"), opID: "o1", at: t0))
        s = Canvas.reduce(s, .add(mark("b"), opID: "o2", at: t0))
        s = Canvas.reduce(s, .add(mark("a2"), opID: "o1", at: t0))
        #expect(s.annotations.map(\.id) == ["a", "b"] && s.focus?.id == "b")
        #expect(Canvas.reduce(s, .erase(["b"])).focus?.id == "a")
    }

    @Test func talkingOrTheCallEndingWipesTheMarks() {
        let s = Canvas.reduce(CanvasState(), .add(mark("a"), opID: "o1", at: t0))
        #expect(Canvas.reduce(s, .youSpoke).annotations.isEmpty && Canvas.reduce(s, .callEnded).expires == nil)
    }

    // MARK: - Cards

    static let spec = DiagramSpec(layout: .row,
                                  nodes: [.init(id: "req", label: "Request"), .init(id: "cache", label: "Cache"),
                                          .init(id: "db", label: "Database", shape: .drum)],
                                  edges: [.init(from: "req", to: "cache"), .init(from: "cache", to: "db")],
                                  beats: [.init(reveals: ["req"]), .init(reveals: ["cache", "req>cache"]),
                                          .init(reveals: ["db", "cache>db"])])

    func card(_ id: String, display: UInt32 = 1) -> Annotation {
        Annotation(id: id, kind: .card(.pending(title: "Read path", about: "a cached read",
                                                cues: ["a request comes in", "the cache answers", "misses go on"])),
                   anchor: .screen(displayID: display, rects: [CGRect(x: 100, y: 100, width: 360, height: 240)], frameID: 1))
    }

    func cardIn(_ s: CanvasState, _ id: String) -> Card? {
        guard case .card(let c) = s.annotations.first(where: { $0.id == id })?.kind else { return nil }
        return c
    }

    @Test func aCardOutlivesTalkingAndTheMarkTimers() {
        var s = Canvas.reduce(CanvasState(), .add(card("c1"), opID: "o1", at: t0))
        s = Canvas.reduce(s, .add(mark("a"), opID: "o2", at: t0))
        s = Canvas.reduce(s, .youSpoke)
        #expect(s.annotations.map(\.id) == ["c1"] && s.expires == nil)
        s = Canvas.reduce(s, .add(mark("b"), opID: "o3", at: t0))
        s = Canvas.reduce(s, .tick(t0 + 60))
        #expect(s.annotations.map(\.id) == ["c1"])
        #expect(Canvas.reduce(s, .callEnded).annotations.isEmpty && Canvas.reduce(s, .callEnded).history.isEmpty)
    }

    @Test func theNextCardOnADisplayReplacesItsCardAndUndoBringsItBack() {
        var s = Canvas.reduce(CanvasState(), .add(card("c1"), opID: "o1", at: t0))
        s = Canvas.reduce(s, .add(card("c2", display: 2), opID: "o2", at: t0))
        s = Canvas.reduce(s, .add(card("c3"), opID: "o3", at: t0))
        #expect(s.annotations.map(\.id) == ["c2", "c3"])
        #expect(s.history.last?.what == "explain c3")
        s = Canvas.reduce(s, .undo(at: t0))
        #expect(Set(s.annotations.map(\.id)) == ["c1", "c2"])
    }

    @Test func theSpecArrivingFillsTheBeatsAndRevealOnlyMovesForward() {
        var s = Canvas.reduce(CanvasState(), .add(card("c1"), opID: "o1", at: t0))
        s = Canvas.reduce(s, .revise("c1", spec: Self.spec))
        let c = cardIn(s, "c1")
        #expect(c?.spec == Self.spec && c?.beats.map(\.cue) == ["a request comes in", "the cache answers", "misses go on"])
        #expect(c?.beats.map(\.reveals) == [["req"], ["cache", "req>cache"], ["db", "cache>db"]])
        #expect(s.history.map(\.what) == ["explain c1"])  // the writer finishing is not an edit to undo
        s = Canvas.reduce(s, .reveal("c1", upTo: 2))
        s = Canvas.reduce(s, .reveal("c1", upTo: 1))
        #expect(cardIn(s, "c1")?.revealed == 2)
    }

    @Test func aRevisionSwapsTheDiagramShowsItWholeAndUndoes() {
        var s = Canvas.reduce(CanvasState(), .add(card("c1"), opID: "o1", at: t0))
        s = Canvas.reduce(s, .revise("c1", spec: Self.spec))
        s = Canvas.reduce(s, .reveal("c1", upTo: 1))
        var cdn = Self.spec
        cdn.nodes.insert(.init(id: "cdn", label: "CDN"), at: 1)
        cdn.beats[0].reveals.append("cdn")
        s = Canvas.reduce(s, .revise("c1", spec: cdn))
        #expect(cardIn(s, "c1")?.spec == cdn && cardIn(s, "c1")?.revealed == 3)
        #expect(s.history.last?.what == "revise c1")
        s = Canvas.reduce(s, .undo(at: t0))
        #expect(cardIn(s, "c1")?.spec == Self.spec && cardIn(s, "c1")?.revealed == 1)
        #expect(Canvas.reduce(s, .revise("nope", spec: cdn)) == s)
    }

    @Test func eraseTakesIdsTheLastOrAllAndUndoRestoresThem() {
        var s = Canvas.reduce(CanvasState(), .add(mark("m1"), opID: "o1", at: t0))
        s = Canvas.reduce(s, .add(card("c1"), opID: "o2", at: t0))
        s = Canvas.reduce(s, .add(mark("m2"), opID: "o3", at: t0))
        #expect(s.ids(["last"]) == ["m2"] && s.ids(["all"]) == ["m1", "c1", "m2"] && s.ids(["c1", "zz"]) == ["c1"])
        s = Canvas.reduce(s, .erase(["last"]))
        #expect(s.annotations.map(\.id) == ["m1", "c1"] && s.history.last?.what == "erase m2")
        s = Canvas.reduce(s, .erase(["all"]))
        #expect(s.annotations.isEmpty && s.expires == nil && s.history.last?.what == "erase all")
        s = Canvas.reduce(s, .undo(at: t0 + 1))
        #expect(s.annotations.map(\.id) == ["m1", "c1"] && s.expires == t0 + 1 + Canvas.unspoken)
        s = Canvas.reduce(s, .undo(at: t0 + 1))
        #expect(s.annotations.map(\.id) == ["m1", "c1", "m2"])
        #expect(Canvas.reduce(s, .erase(["zz"])) == s)
    }

    @Test func undoSkipsWhatIsAlreadyGoneAndStopsWhenNothingIsLeft() {
        var s = Canvas.reduce(CanvasState(), .add(card("c1"), opID: "o1", at: t0))
        s = Canvas.reduce(s, .add(mark("m1"), opID: "o2", at: t0))
        s = Canvas.reduce(s, .youSpoke)  // m1 went by itself: undoing its add changes nothing
        #expect(s.undoable?.what == "explain c1")
        s = Canvas.reduce(s, .undo(at: t0))
        #expect(s.annotations.isEmpty && s.history.isEmpty && s.undoable == nil)
        #expect(Canvas.reduce(s, .undo(at: t0)) == s)
    }

    @Test func aCardWhoseWriterFailedGoesAndUndoSkipsIt() {
        var s = Canvas.reduce(CanvasState(), .add(mark("m1"), opID: "o1", at: t0))
        s = Canvas.reduce(s, .add(card("c1"), opID: "o2", at: t0))
        s = Canvas.reduce(s, .withdraw("c1"))
        #expect(s.annotations.map(\.id) == ["m1"] && s.undoable?.what == "mark m1")
    }

    @Test func historyKeepsTheNewestTwenty() {
        var s = CanvasState()
        for k in 0..<25 { s = Canvas.reduce(s, .add(mark("m\(k)"), opID: "o\(k)", at: t0)) }
        #expect(s.history.count == Canvas.historyLimit && s.history.first?.what == "mark m5")
    }
}

@Suite struct CanvasContractTests {
    struct Contract: Decodable {
        var ops: [CanvasOp]
        var answers: [CanvasAnswer]
        var voiceCore: [CanvasOp]

        enum CodingKeys: String, CodingKey { case ops, answers, voiceCore = "voice_core" }
    }

    /// The voice core's ops, as the worker's script parser makes them (test_script.py checks the same fixture).
    @Test func theVoiceCoresOpsDecode() throws {
        let contract = try JSONDecoder().decode(Contract.self, from: Data(contentsOf: Self.url))
        let ops = contract.voiceCore
        #expect(ops.map(\.op) == [.mark, .explain, .play, .cut])
        #expect(ops.allSatisfy { $0.reply == "speech_a" } && ops[0].atWord == 6)
        let spec = try #require(ops[1].spec)
        #expect(spec.nodes.map(\.id) == ["req", "cache"] && spec.nodes[1].tone == .accent && spec.beats.count == 2)
        #expect(ops[1].beatWords == [10, 14] && spec.repaired(beats: 2) != nil)
    }

    static let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../contracts/canvas-ops.json").standardized

    @Test func theSharedFixtureDecodesAndEncodesTheSame() throws {
        let data = try Data(contentsOf: Self.url)
        let contract = try JSONDecoder().decode(Contract.self, from: data)
        #expect(contract.ops.map(\.op) == [.mark, .mark, .mark, .mark, .explain, .explain, .revise, .erase, .erase, .undo])
        #expect(contract.ops[1].kind == .visual && contract.ops[1].style == .circle)
        #expect(contract.ops[3].style == .connect && contract.ops[3].to == "Total" && contract.ops[3].toKind == .text)
        #expect(contract.ops[4].beats?.count == 3 && contract.ops[4].layout == "row" && contract.ops[4].size == nil)
        #expect(contract.ops[5].size == "full" && Card.Size(rawValue: contract.ops[5].size!) == .full)
        #expect(contract.ops[6].id == "c1")
        #expect(contract.answers[1] == .found(id: "a2", by: .sight, matches: 1, confidence: 0.9))
        #expect(contract.answers[3] == .explaining(id: "c1", beats: 3) && contract.answers[4] == .revising(id: "c1"))
        #expect(contract.answers[5] == .erased(2) && contract.answers[6] == .undone("erase m2"))
        #expect(contract.answers[7].error?.contains("model key") == true)
        let raw = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        for (op, json) in zip(contract.ops, raw["ops"] as! [[String: Any]]) {
            let back = try JSONSerialization.jsonObject(with: JSONEncoder().encode(op)) as! [String: Any]
            #expect(NSDictionary(dictionary: back).isEqual(to: json))
        }
    }

    @Test func anOpOfAnotherVersionOrShapeIsRefused() {
        #expect(CanvasOp.decode(#"{"v":1,"op":"mark","opId":"x"}"#) == nil)
        #expect(CanvasOp.decode(#"{"v":2,"op":"clear","opId":"x"}"#) == nil)
        #expect(CanvasOp.decode(#"{"v":2,"op":"erase","opId":"x","id":"all"}"#)?.op == .erase)
    }

    @Test func everyMarkStyleOfTheVocabularyDecodes() {
        let names = ["underline", "box", "marker", "circle", "strike", "arrow", "connect", "number", "check", "cross",
                     "frame", "spotlight"]
        for name in names {
            let op = CanvasOp.decode(#"{"v":2,"op":"mark","opId":"x","style":""# + name + #""}"#)
            #expect(op?.style?.rawValue == name)
        }
        #expect(names == Mark.allCases.map(\.rawValue))
    }
}

@Suite struct GroundingPartsTests {
    @Test func everyOccurrenceOfAQuoteIsFound() {
        let lines = ["Save", "File  Save As…", "save"]
        #expect(TextMatch.all("save", in: lines).map(\.spans.first?.line) == [0, 1, 2])
        #expect(TextMatch.all("save as", in: lines).count == 1 && TextMatch.all("export", in: lines).isEmpty)
    }

    @Test func controlNamesScoreExactThenPrefixThenContains() {
        let q = ElementMatch.query("the Export button")
        #expect(q == "export")
        #expect(ElementMatch.score(q, name: "Export") == 1)
        #expect(ElementMatch.score(q, name: "Export as PDF…") == 0.8)
        #expect(ElementMatch.score(q, name: "Quick Export Options") == 0.6)
        #expect(ElementMatch.score(q, name: "Exporter") == nil && ElementMatch.score("save", name: "Save As…") == 0.8)
        #expect(ElementMatch.query("the button") == "the button")
    }

    @Test func aVisionBoxAndAnAccessibilityFrameMapToAppKitPoints() {
        let display = CGRect(x: -1920, y: -100, width: 1920, height: 1080)
        #expect(ScreenMap.rect(box2d: [500, 250, 600, 500], display: display)?.integral == CGRect(x: -1440, y: 332, width: 480, height: 108))
        #expect(ScreenMap.rect(box2d: [1, 2], display: display) == nil)
        #expect(ScreenMap.rect(accessibility: CGRect(x: 10, y: 20, width: 30, height: 40), mainHeight: 982) == CGRect(x: 10, y: 922, width: 30, height: 40))
    }
}

@Suite struct CardPartTests {
    /// A mark on a card's node must land where the node is drawn: the card is kept inside the screen, so its layout
    /// is not centred on the anchor any more when the anchor is at an edge.
    @Test func aNodeIsFoundWhereTheCardDrawsIt() throws {
        let nodes = (1...8).map { DiagramSpec.Node(id: "n\($0)", label: $0 == 8 ? "Database" : "Service \($0)") }
        let spec = DiagramSpec(layout: .grid, nodes: nodes, edges: [], beats: [.init(reveals: nodes.map(\.id))])
        var card = Card(title: "Services", body: .diagram(spec), beats: [Beat(cue: "all", reveals: nodes.map(\.id))])
        card.revealed = 1
        let screen = CGRect(x: 0, y: 0, width: 1200, height: 720)
        let anchor = Anchor.screen(displayID: 1, rects: [CGRect(x: 24, y: 300, width: 360, height: 240)], frameID: 1)
        var canvas = CanvasState()
        canvas.annotations = [Annotation(id: "c1", kind: .card(card), anchor: anchor)]
        let within = CalmSpace.inner(screen)
        let found = try #require(canvas.cardPart("Database", within: { _ in within }))
        let drawn = try #require(card.layout(on: anchor.bounds, within: within)?.diagram.nodes.first { $0.id == "n8" })
        #expect(found.bounds == drawn.frame)
        #expect(within.contains(found.bounds))
    }
}

import CoreGraphics
import Foundation
import Testing
@testable import OrbKit

@Suite struct CueMatchTests {
    func find(_ cue: String, _ heard: String, after cursor: Int = 0) -> Int? {
        CueMatch.find(CueMatch.tokens(cue), in: CueMatch.tokens(heard), after: cursor)
    }

    @Test func tokensIgnoreCasePunctuationAndAccents() {
        #expect(CueMatch.tokens("The Cache, it's — café!") == ["the", "cache", "its", "cafe"])
    }

    @Test func digitsBecomeWords() {
        #expect(CueMatch.tokens("3 steps, 42 files, 100") == ["three", "steps", "forty", "two", "files", "one", "hundred"])
        #expect(CueMatch.tokens("step 2b") == ["step", "two", "b"])
    }

    @Test func aCueIsHeardAsItsFirstTwoWordsAppear() {
        #expect(find("the cache sits between them", "so, The cache") == 3)
        #expect(find("the cache sits between them", "so the") == nil)
    }

    @Test func aShortCueNeedsItsWholeText() {
        #expect(find("requests", "first requests arrive") == 2)
        #expect(find("then done", "then") == nil)
    }

    @Test func aLongWordMayBeOneSlipAway() {
        #expect(find("database layer", "the databse layer") != nil)
        #expect(find("database layer", "the databases layer") != nil)
        #expect(find("big cat", "big cut") == nil)
    }

    @Test func aPartialLastWordDoesNotMatchUntilItIsNearlyWhole() {
        #expect(find("the cache", "so the ca") == nil)
        #expect(find("the cache", "so the cach") != nil)
        #expect(find("the cache", "so the cache") == 3)
    }

    @Test func repeatedWordsTryEveryOccurrence() {
        #expect(find("the cache holds", "the user asks the cache") == 5)
        #expect(find("the cache holds", "the the the cache") == 4)
    }

    @Test func onlyWordsAfterTheCursorCount() {
        #expect(find("the cache", "the cache then the cache", after: 2) == 5)
        #expect(find("the cache", "the cache again", after: 2) == nil)
    }

    @Test func fillerBetweenTheTwoWordsIsAllowedButNotMore() {
        #expect(find("write path", "write the data path") == 4)
        #expect(find("write path", "write one two three path") == nil)
    }
}

@Suite struct PacerTests {
    let t0 = Date(timeIntervalSinceReferenceDate: 1_000)

    func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    func near(_ a: Date?, _ b: Date) -> Bool { a.map { abs($0.timeIntervalSince(b)) < 1e-6 } ?? false }

    func beat(_ cue: String, _ part: PartID, _ length: TimeInterval = 1.5) -> PacerBeat {
        PacerBeat(cue: cue, natural: [part: Timing(start: 0, duration: length)])
    }

    var three: [PacerBeat] {
        [beat("first the request", "a"), beat("then the cache", "b"), beat("finally the database", "c")]
    }

    func run(_ events: [PacerEvent], from state: PacerState = PacerState()) -> (PacerState, [PacerEffect]) {
        events.reduce((state, [])) { acc, event in
            let (next, out) = Pacer.reduce(acc.0, event)
            return (next, acc.1 + out)
        }
    }

    func reveals(_ effects: [PacerEffect]) -> [BeatReveal] {
        effects.compactMap { if case .reveal(let r) = $0 { r } else { nil } }
    }

    func started() -> PacerState {
        run([.orbSpeaking(at: at(0)), .cardReady(id: "c1", beats: three, at: at(0.1))]).0
    }

    @Test func withoutACardNothingHappens() {
        let (state, out) = run([.orbSpeaking(at: at(0)), .orbWords("the cache", at: at(1)), .orbStopped(at: at(2)), .tick(at(9))])
        #expect(out.isEmpty)
        #expect(state.deadline == nil)
    }

    @Test func beatZeroRevealsAtOnceWhenOrbIsSpeaking() {
        let (_, out) = run([.orbSpeaking(at: at(0)), .cardReady(id: "c1", beats: three, at: at(0.1))])
        let r = reveals(out)
        #expect(r.map(\.beat) == [0])
        #expect(near(r[0].at, at(0.1)))
        #expect(r[0].how == .cue)
    }

    @Test func beatZeroWaitsForOrbToSpeak() {
        let (state, quiet) = run([.cardReady(id: "c1", beats: three, at: at(0))])
        #expect(quiet.isEmpty)
        let (_, out) = Pacer.reduce(state, .orbSpeaking(at: at(3)))
        #expect(reveals(out).map(\.at) == [at(3)])
    }

    @Test func aHeardCueRevealsItsBeatAsTheWordsArrive() {
        let (_, out) = run([.orbWords("first the request comes in", at: at(0.5))], from: started())
        #expect(reveals(out).isEmpty)
        let (_, more) = run([.orbWords("first the request comes in then", at: at(2)),
                             .orbWords("first the request comes in then the cache", at: at(2.4))], from: started())
        let r = reveals(more)
        #expect(r.map(\.beat) == [1])
        #expect(near(r[0].at, at(2.4)))
        #expect(r[0].how == .cue)
    }

    @Test func aStreamedCueRevealsOnce() {
        let (_, out) = run([.orbWords("then the", at: at(1)), .orbWords("then the cache", at: at(1.2)),
                            .orbWords("then the cache stores", at: at(1.4))], from: started())
        #expect(reveals(out).map(\.beat) == [1])
    }

    @Test func theCueOffsetIsMeasuredFromTheTurnStart() {
        let (_, out) = run([.orbWords("then the cache", at: at(3))], from: started())
        #expect(reveals(out)[0].cueOffset == 3)
    }

    @Test func aBeatIsPacedToItsWindowWithinTheClamp() {
        var state = PacerState()
        let slow = PacerBeat(cue: "a b c d e", natural: ["x": Timing(start: 0.2, duration: 0.8)])
        (state, _) = run([.orbSpeaking(at: at(0))], from: state)
        let (_, out) = run([.cardReady(id: "c", beats: [slow, beat("next one", "y")], at: at(0))], from: state)
        let r = reveals(out)[0]
        let scale = (5 / 2.6) / 1.0
        #expect(abs((r.timings["x"]?.duration ?? 0) - 0.8 * min(scale, 1.4)) < 1e-9)
        #expect(abs((r.timings["x"]?.start ?? 0) - 0.2 * min(scale, 1.4)) < 1e-9)
    }

    @Test func aParaphrasedCueRevealsAtTheFallbackDeadline() {
        let state = started()
        #expect(near(state.deadline, at(0.1 + 2.5)))
        let (_, early) = Pacer.reduce(state, .tick(at(2.5)))
        #expect(early.isEmpty)
        let (next, out) = Pacer.reduce(state, .tick(at(2.7)))
        let r = reveals(out)
        #expect(r.map(\.beat) == [1])
        #expect(r[0].how == .fallback)
        #expect(near(next.deadline, at(2.7 + 2.5)))
    }

    @Test func aLongBeatPushesTheDeadlineToItsNaturalLengthPlusOneSecond() {
        let long = [beat("start here", "a", 3.0), beat("then there", "b")]
        let state = run([.orbSpeaking(at: at(0)), .cardReady(id: "c", beats: long, at: at(0))]).0
        #expect(near(state.deadline, at(4.0)))
    }

    @Test func noFallbackWhileOrbIsQuiet() {
        let state = run([.orbStopped(at: at(1))], from: started()).0
        #expect(state.deadline == nil)
    }

    @Test func anEarlyCueRushesTheBeatStillDrawing() {
        let (_, out) = run([.orbWords("then the cache", at: at(0.6))], from: started())
        #expect(out.contains(.rush(card: "c1", beat: 0, at: at(0.6))))
    }

    @Test func aCueAfterTheBeatSettledNeedsNoRush() {
        let (_, out) = run([.orbWords("then the cache", at: at(5))], from: started())
        #expect(!out.contains { if case .rush = $0 { true } else { false } })
    }

    @Test func youSpokeHoldsFurtherBeats() {
        let held = run([.youSpoke], from: started()).0
        #expect(held.deadline == nil)
        let (_, out) = run([.orbWords("then the cache", at: at(1)), .tick(at(9))], from: held)
        #expect(out.isEmpty)
    }

    @Test func heldBeatsFollowCuesInOrbsNextTurn() {
        let held = run([.youSpoke, .orbStopped(at: at(1))], from: started()).0
        #expect(reveals(Pacer.reduce(held, .tick(at(20))).1).isEmpty)
        let (_, out) = run([.orbSpeaking(at: at(10)), .orbWords("okay so then the cache", at: at(11))], from: held)
        let r = reveals(out)
        #expect(r.map(\.beat) == [1])
        #expect(r[0].cueOffset == 1)
    }

    @Test func trailingWordsOfTheInterruptedTurnStayHeldButANewTurnReleases() {
        let held = run([.youSpoke], from: started()).0
        let (still, quiet) = run([.orbWords("first the request then the cache", at: at(2))], from: held)
        #expect(reveals(quiet).isEmpty)
        let (_, out) = run([.orbWords("okay then the cache", at: at(8))], from: still)
        #expect(reveals(out).map(\.beat) == [1])
    }

    @Test func whenOrbStopsTheRestRevealInSequenceAtOneAndAHalfTimesSpeed() {
        let (state, out) = run([.orbStopped(at: at(1))], from: started())
        let r = reveals(out)
        #expect(r.map(\.beat) == [1, 2])
        #expect(r.map(\.how) == [.end, .end])
        #expect(near(r[0].at, at(1.6)))
        #expect(abs(r[1].at.timeIntervalSince(r[0].at) - 1.5 / 1.5) < 1e-9)
        #expect(abs((r[0].timings["b"]?.duration ?? 0) - 1.0) < 1e-9)
        #expect(state.waiting == 0)
    }

    @Test func aBeatStillDrawingFinishesBeforeTheEndRush() {
        let drawing = run([.orbSpeaking(at: at(0)), .cardReady(id: "c", beats: [beat("a b", "a", 3.0), beat("c d", "b")], at: at(0))]).0
        let r = reveals(run([.orbStopped(at: at(0.5))], from: drawing).1)
        #expect(near(r[0].at, at(2.4)))
    }

    @Test func aLateSpecRevealsHeardBeatsAtOnceInSequenceAtOneAndAHalfTimes() {
        let (state, quiet) = run([.orbSpeaking(at: at(0)),
                                  .orbWords("first the request then the cache and more", at: at(3))])
        #expect(quiet.isEmpty)
        let (after, out) = Pacer.reduce(state, .cardReady(id: "c1", beats: three, at: at(4)))
        let r = reveals(out)
        #expect(r.map(\.beat) == [0, 1])
        #expect(r.map(\.how) == [.late, .late])
        #expect(r[0].at == at(4))
        #expect(abs(r[1].at.timeIntervalSince(r[0].at) - 1.0) < 1e-9)
        #expect(after.waiting == 1)
    }

    @Test func aLateSpecRevealsBeatZeroEvenIfItsCueWasNotHeard() {
        let (state, _) = run([.orbSpeaking(at: at(0)), .orbWords("something else entirely", at: at(1))])
        let r = reveals(Pacer.reduce(state, .cardReady(id: "c1", beats: three, at: at(2))).1)
        #expect(r.map(\.beat) == [0])
    }

    @Test func aParaphrasedBeatFallsBackThenTheNextCueCatchesUp() {
        let (state, quiet) = run([.orbWords("so finally the database", at: at(1))], from: started())
        #expect(reveals(quiet).isEmpty)
        let r = reveals(Pacer.reduce(state, .tick(at(3))).1)
        #expect(r.map(\.beat) == [1, 2])
        #expect(r.map(\.how) == [.fallback, .cue])
    }

    @Test func aFinishedCardIgnoresFurtherEvents() {
        let done = run([.orbStopped(at: at(1))], from: started()).0
        let (_, out) = run([.orbSpeaking(at: at(5)), .orbWords("then the cache", at: at(6)), .tick(at(30)), .orbStopped(at: at(8))], from: done)
        #expect(out.isEmpty)
    }

    @Test func aCardWithNoBeatsIdles() {
        let (state, out) = run([.orbSpeaking(at: at(0)), .cardReady(id: "c", beats: [], at: at(0)), .orbStopped(at: at(1))])
        #expect(out.isEmpty)
        #expect(state.waiting == 0)
    }

    @Test func aBeatMergesItsPlanPiecesIntoPartSpans() {
        let path = CGPath(rect: .zero, transform: nil)
        func piece(_ part: PartID, _ reveal: InkPiece.Reveal) -> InkPiece {
            InkPiece(part: part, outline: path, centreline: [], brush: .pen, colour: InkColour(red: 0, green: 0, blue: 0),
                     layer: .ink, reveal: reveal, glow: nil)
        }
        let plan = InkPlan(pieces: [piece("a", .fade), piece("a", .wipe(width: 4)), piece("b", .fade)])
        let beat = PacerBeat(cue: "x y", plan: plan)
        #expect(Set(beat.natural.keys) == ["a", "b"])
        #expect(beat.natural["a"]?.start == 0)
        #expect(beat.duration > 0)
    }
}

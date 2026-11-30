import CoreGraphics
import Foundation
import Testing
@testable import OrbKit

@Suite struct WordGateTests {
    let t0 = Date(timeIntervalSince1970: 1000)

    func mark(_ id: String) -> Held.Item {
        .add(Annotation(id: id, kind: .mark(.underline), anchor: .screen(displayID: 1, rects: [.zero], frameID: 0)),
             opID: id)
    }

    func run(_ events: [WordGateEvent], from start: WordGateState = WordGateState()) -> (WordGateState, [Held.Item]) {
        events.reduce((start, [Held.Item]())) { acc, e in
            let (s, out) = WordGate.reduce(acc.0, e)
            return (s, acc.1 + out)
        }
    }

    @Test func aDrawingShowsWhenOrbReachesItsWord() {
        let (_, shown) = run([.hold(reply: "r1", [Held(at: 4, item: mark("m1"))]), .play("r1", words: 0),
                              .words(3)])
        #expect(shown.isEmpty)
        let (_, later) = run([.hold(reply: "r1", [Held(at: 4, item: mark("m1"))]), .play("r1", words: 0),
                              .words(3), .words(4)])
        #expect(later == [mark("m1")])
    }

    @Test func aDrawingThatComesAfterItsWordShowsAtOnce() {
        let (_, shown) = run([.play("r1", words: 0), .words(9), .hold(reply: "r1", [Held(at: 4, item: mark("m1"))])])
        #expect(shown == [mark("m1")])
    }

    @Test func aReplyThatNeverPlaysNeverDraws() {
        // LiveKit wrote r1 early, then threw it away: r2 is what the person hears
        let (s, shown) = run([.hold(reply: "r1", [Held(at: 0, item: mark("m1"))]),
                              .hold(reply: "r2", [Held(at: 0, item: mark("m2"))]), .play("r2", words: 0)])
        #expect(shown == [mark("m2")])
        #expect(s.held["r1"] == nil)
    }

    @Test func aCutReplyDropsWhatWasNotShownAndWhatComesLater() {
        let (s, shown) = run([.hold(reply: "r1", [Held(at: 0, item: mark("m1")), Held(at: 8, item: mark("m2"))]),
                              .play("r1", words: 0), .words(3), .cut("r1"),
                              .hold(reply: "r1", [Held(at: 1, item: mark("m3"))]), .stopped(t0), .tick(t0 + 5)])
        #expect(shown == [mark("m1")])
        #expect(s.held.isEmpty)
    }

    @Test func whenOrbStopsTheRestShowsAfterAGraceUnlessCut() {
        let held = WordGateEvent.hold(reply: "r1", [Held(at: 50, item: mark("m1"))])
        let (s, early) = run([held, .play("r1", words: 0), .stopped(t0), .tick(t0 + 0.3)])
        #expect(early.isEmpty && s.deadline == t0 + WordGate.grace)
        let (_, shown) = run([held, .play("r1", words: 0), .stopped(t0), .tick(t0 + WordGate.grace)])
        #expect(shown == [mark("m1")])
        let (_, cut) = run([held, .play("r1", words: 0), .stopped(t0), .cut("r1"), .tick(t0 + 1)])
        #expect(cut.isEmpty)
    }

    @Test func aCardShowsThenEachBeatAtItsWord() {
        let card = mark("c1")
        let (_, shown) = run([.hold(reply: "r1", [Held(at: 2, item: card), Held(at: 2, item: .reveal(card: "c1", upTo: 1)),
                                                  Held(at: 9, item: .reveal(card: "c1", upTo: 2))]),
                              .play("r1", words: 0), .words(5)])
        #expect(shown == [card, .reveal(card: "c1", upTo: 1)])
    }

    @Test func aDrawingForAFinishedReplyShowsAtOnce() {
        let (_, shown) = run([.play("r1", words: 0), .stopped(t0), .tick(t0 + 1),
                              .hold(reply: "r1", [Held(at: 30, item: mark("m1"))])])
        #expect(shown == [mark("m1")])
    }

    @Test func aSecondPlayOfTheSameReplyKeepsItsPlace() {
        // orb resumes after a false interruption: the worker says play again for the same reply
        let (s, shown) = run([.hold(reply: "r1", [Held(at: 6, item: mark("m1"))]), .play("r1", words: 0), .words(4),
                              .stopped(t0), .play("r1", words: 0), .tick(t0 + 5)])
        #expect(shown.isEmpty && s.words == 4 && s.held["r1"]?.count == 1 && s.deadline == nil)
    }

    @Test func dueItemsShowInTheOrderOfTheirWords() {
        let (_, shown) = run([.hold(reply: "r1", [Held(at: 5, item: mark("m2"))]),
                              .hold(reply: "r1", [Held(at: 2, item: mark("m1"))]), .play("r1", words: 0), .words(9)])
        #expect(shown == [mark("m1"), mark("m2")])
    }

    @Test func anEraseWaitsForItsWordsLikeADrawing() {
        let (_, shown) = run([.hold(reply: "r1", [Held(at: 0, item: mark("m1")), Held(at: 3, item: .edit(.erase(["m1"])))]),
                              .play("r1", words: 0), .words(3)])
        #expect(shown == [mark("m1"), .edit(.erase(["m1"]))])
    }

    @Test func wordsCountLikeTheWorker() {
        #expect(WordGate.words("Hi - there, 42 apples!") == 4)
        #expect(WordGate.words("नमस्ते दुनिया") == 2)
        #expect(WordGate.words("") == 0)
    }
}

@Suite struct VoiceEngineTests {
    @Test func theCoreSendsTheCascadeModeWithoutTheLiveModelsOptions() {
        var s = Settings()
        #expect(s.config.voiceMode == "gemini-live")
        s.engine = .core
        s.voiceModel = "gemini-3.8-live"
        s.voice = "Puck"
        #expect(s.config.voiceMode == "cascade" && s.config.geminiModel == nil && s.config.geminiVoice == "Puck")
        #expect(s.config.geminiPersonas == nil && s.config.geminiSearch == nil && s.config.geminiScreen == true)
        s.brain = "claude"
        #expect(s.config.brain == "claude")
        let saved = try! JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s))
        #expect(saved.engine == .core && saved.brain == "claude")
    }
}

import Testing
@testable import OrbKit

/// How a call fails honestly (docs/design/failures.md): told, spoken when the backend can't, and never left
/// pretending to listen.
@Suite struct CallFailureTests {
    /// A live call with the agent in and the key released.
    var live: CallState { run([.talkDown, .talkUp, .prepared(token), .joined, .tailElapsed, .agentJoined]).0 }

    @Test func aFatalFailureFromTheWorkerEndsTheCallSaysItAndStaysOnScreen() {
        let f = Failure.named("key_rejected")
        let (s, fx) = run([.failure(f)], from: live)
        #expect(s.phase == .idle && s.failure == f)
        #expect(fx == [.disconnect, .announce(f)])
        #expect(run([.talkDown], from: s).0.failure == nil)  // the next call starts clean
    }

    @Test func onlyAFatalFailureEndsACallThatIsConnecting() {
        let connecting = run([.talkDown, .prepared(token)]).0
        #expect(run([.failure(.named("words_lost"))], from: connecting).0.phase == .connecting)
        #expect(run([.failure(.named("quota"))], from: connecting).0.phase == .idle)
    }

    @Test func aFailureCanBeDismissed() {
        let ended = run([.failure(.named("quota"))], from: live).0
        #expect(run([.failureDismissed], from: ended).0.failure == nil)
    }

    @Test func aDegradedFailureFromTheWorkerIsShownTheModelSaysItItself() {
        let f = Failure.named("words_lost")
        let (s, fx) = run([.failure(f)], from: live)
        #expect(s.phase == .live && s.failure == f && fx == [.startFailureTimer])
        #expect(run([.failureTimeout], from: s).0.failure == nil)
    }

    @Test func theWorkerSaysWhileItReconnects() {
        #expect(run([.status("model_reconnecting")], from: live).0.reconnecting)
        #expect(!run([.status("model_reconnecting"), .status("model_recovered")], from: live).0.reconnecting)
    }

    /// It used to be a warning only, and the call stayed up "Connecting…" until the idle timeout.
    @Test func anAgentThatNeverJoinsEndsTheCall() {
        let (s, fx) = run([.talkDown, .prepared(token), .joined, .agentJoinTimeout])
        #expect(s.phase == .idle && s.failure?.code == "no_agent" && fx.suffix(2) == [.disconnect, .announce(.named("no_agent"))])
        #expect(run([.agentJoinTimeout], from: live).0.phase == .live)  // it had joined
    }

    /// The agent's process can crash (a native crash, 2026-11-30); LiveKit sends the job again within a second or so,
    /// to a fresh process that never heard the person's last words.
    @Test func anAgentThatLeavesHasAMomentToComeBackThenTheCallEnds() {
        let (gone, fx) = run([.agentLeft], from: run([.youSpeaking], from: live).0)  // it left while the person talked
        #expect(gone.phase == .live && !gone.agentJoined && fx == [.startAgentGoneTimer])
        let (back, fx2) = run([.agentJoined], from: gone)
        #expect(back.agentJoined && back.failure?.code == "words_lost")
        #expect(fx2.contains(.cancelAgentGoneTimer) && fx2.contains(.announce(.named("words_lost"))))
        let (quiet, fx4) = run([.agentLeft, .agentJoined], from: run([.agentState(.speaking), .agentState(.listening)], from: live).0)
        #expect(quiet.agentJoined && quiet.failure == nil && !fx4.contains(.announce(.named("words_lost"))))  // nobody mid-turn
        let (ended, fx3) = run([.agentGoneTimeout], from: gone)
        #expect(ended.phase == .idle && ended.failure?.code == "agent_left" && fx3 == [.disconnect, .announce(.named("agent_left"))])
        #expect(run([.agentGoneTimeout], from: back).0.phase == .live)  // late: it came back
    }

    /// A frozen "thinking" kept a dead call open forever: the idle timeout waits while orb thinks.
    @Test func aTurnThatGetsNoReplyIsSaidAndNoLongerHoldsTheCallOpen() {
        let (thinking, fx) = run([.agentState(.thinking)], from: live)
        #expect(fx.contains(.startReplyTimer))
        #expect(run([.agentState(.speaking)], from: thinking).1.contains(.cancelReplyTimer))
        let (stuck, fx2) = run([.replyTimeout], from: thinking)
        #expect(stuck.phase == .live && stuck.failure?.code == "no_reply" && fx2.contains(.announce(.named("no_reply"))))
        #expect(run([.idleTimeout], from: stuck).0.phase == .idle)
        #expect(run([.agentState(.speaking), .replyTimeout], from: thinking).0.failure == nil)  // late: it replied
    }
}

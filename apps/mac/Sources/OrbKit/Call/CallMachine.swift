/// The state machine of one call: a pure function of (state, event) to (state, effects). `AppModel` runs the effects.
///
///  idle ─talk─▶ preparing ─prepared─▶ connecting ─joined─▶ live ─hang up, idle timeout, disconnected─▶ idle
///
/// Hold to talk: key down opens the mic, key up starts a short tail, then the mic closes. A press while the call is
/// preparing or connecting is pending: when the key is still held at the join, the mic opens then; when it was
/// released before, nothing is sent and the call stays up for the next press. The call stays up (warm) until no one
/// has spoken for the idle timeout.
///
/// Hands-free (a double tap of ⌥): the mic stays open without a key; the model's own turn detection decides when you
/// finished. Another double tap closes it. A hands-free call also ends after the idle timeout with no speech.
public enum CallPhase: Equatable, Sendable { case idle, preparing, connecting, live }

public struct CallState: Equatable, Sendable {
    public var phase: CallPhase = .idle
    public var keyDown = false
    public var handsFree = false
    public var micOn = false
    public var agent: AgentState?
    public var agentJoined = false
    public var reconnecting = false
    /// The agent was in the call and left; it has a moment to come back (LiveKit sends the job again after a crash).
    public var agentGone = false
    /// The person's turn ended and orb is thinking: the reply timer runs.
    public var awaitingReply = false
    /// The person spoke since orb last did; when the agent leaves then, their words are lost with it.
    public var heardYou = false
    public var lostTurn = false
    public var warning: String?
    /// What went wrong, with what to say and do (docs/design/failures.md): kept on screen after a fatal one ends the
    /// call, shown for a moment while a degraded one lets it go on.
    public var failure: Failure?

    public init() {}
}

public enum CallEvent: Equatable, Sendable {
    case talkDown, talkUp, tailElapsed, toggleHandsFree
    case prepared(VoiceToken), prepareFailed(String)
    case joined, connectFailed(String)
    case agentJoined, agentState(AgentState), agentJoinTimeout
    case youSpeaking
    case reconnecting, reconnected
    case disconnected(String?)
    case idleTimeout, hangUp, newSession, micDenied
    /// The worker's failure or status (bench channel), and the app's own watchdogs.
    case failure(Failure), failureTimeout, failureDismissed, status(String)
    case agentLeft, agentGoneTimeout, replyTimeout
}

/// Who ends the person's turn, told to the worker (voice-core.md): `hold` while the key is held (the release ends
/// it, `end`), `free` in hands-free (the worker's end-of-turn model decides).
public enum TurnSignal: String, Equatable, Sendable { case hold, free, end }

public enum CallEffect: Equatable, Sendable {
    case prepare, cancelPrepare
    case turn(TurnSignal)
    case connect(VoiceToken), disconnect
    case setMic(Bool), startTail
    case startAgentJoinTimer, cancelAgentJoinTimer
    case restartIdleTimer
    case forgetSession
    /// Say the failure with the Mac's own voice: the backend that failed can't speak.
    case announce(Failure)
    case startFailureTimer
    case startAgentGoneTimer, cancelAgentGoneTimer
    case startReplyTimer, cancelReplyTimer
}

public enum CallMachine {
    public static let micWarning = "orb can't use the microphone. Allow it in System Settings › Privacy & Security › Microphone."

    public static func reduce(_ s: CallState, _ event: CallEvent) -> (CallState, [CallEffect]) {
        var s = s
        switch (s.phase, event) {
        case (.idle, .talkDown), (.idle, .toggleHandsFree):
            let handsFree = event == .toggleHandsFree
            s = CallState()
            s.phase = .preparing
            s.keyDown = !handsFree
            s.handsFree = handsFree
            return (s, [.prepare])
        case (.live, .toggleHandsFree):
            s.handsFree.toggle()
            let mic = s.handsFree || s.keyDown
            let turn = CallEffect.turn(s.handsFree ? .free : .hold)
            guard mic != s.micOn else { return (s, [turn]) }
            s.micOn = mic
            return (s, [.setMic(mic), turn, .restartIdleTimer])
        case (_, .toggleHandsFree):  // preparing or connecting: decided at the join
            s.handsFree.toggle()
            return (s, [])
        case (_, .talkDown):
            s.keyDown = true
            guard s.phase == .live, !s.micOn else { return (s, []) }  // pending, or the tail is still open
            s.micOn = true
            return (s, [.setMic(true)] + (s.handsFree ? [] : [.turn(.hold)]) + [.restartIdleTimer])
        case (_, .talkUp):
            s.keyDown = false
            return (s, s.phase == .live && s.micOn && !s.handsFree ? [.startTail] : [])
        case (.live, .tailElapsed):
            guard !s.keyDown, !s.handsFree, s.micOn else { return (s, []) }
            s.micOn = false
            return (s, [.setMic(false), .turn(.end), .restartIdleTimer])

        case (.preparing, .prepared(let token)):
            s.phase = .connecting
            return (s, [.connect(token)])
        case (.preparing, .prepareFailed(let why)), (.connecting, .connectFailed(let why)):
            return (ended(why), [])
        case (.connecting, .joined):
            s.phase = .live
            s.micOn = s.keyDown || s.handsFree
            return (s, (s.micOn ? [.setMic(true)] : []) + [.startAgentJoinTimer, .restartIdleTimer])

        case (.live, .agentJoined):
            s.agentJoined = true
            let turn = CallEffect.turn(s.handsFree ? .free : .hold)
            guard s.agentGone else { return (s, [.cancelAgentJoinTimer, turn]) }
            s.agentGone = false
            guard s.lostTurn else { return (s, [.cancelAgentGoneTimer, turn]) }  // nobody was mid-turn: back quietly
            // back after it left mid-turn: a fresh process that never heard the person's last words
            s.lostTurn = false
            s.failure = .named("words_lost")
            return (s, [.cancelAgentGoneTimer, turn, .announce(.named("words_lost")), .startFailureTimer])
        case (.live, .agentState(let a)):
            s.agent = a
            if a == .speaking { s.heardYou = false }
            var reply: [CallEffect] = []
            if a == .thinking, !s.awaitingReply { s.awaitingReply = true; reply = [.startReplyTimer] }
            if a != .thinking, s.awaitingReply { s.awaitingReply = false; reply = [.cancelReplyTimer] }
            return (s, (a == .speaking || a == .thinking ? [.restartIdleTimer] : []) + reply)
        case (.live, .agentJoinTimeout):
            guard !s.agentJoined, !s.agentGone else { return (s, []) }
            return fail(.named("no_agent"))
        case (.live, .agentLeft):
            guard s.agentJoined else { return (s, []) }
            s.agentJoined = false
            s.agentGone = true
            s.lostTurn = s.awaitingReply || s.heardYou
            s.agent = nil
            let waiting = s.awaitingReply
            s.awaitingReply = false
            return (s, [.startAgentGoneTimer] + (waiting ? [.cancelReplyTimer] : []))
        case (.live, .agentGoneTimeout):
            guard s.agentGone else { return (s, []) }
            return fail(.named("agent_left"))
        case (.live, .replyTimeout):
            guard s.agent == .thinking, s.awaitingReply else { return (s, []) }
            s.agent = .listening  // given up waiting: a frozen "thinking" no longer holds the call open
            s.awaitingReply = false
            s.failure = .named("no_reply")
            return (s, [.announce(.named("no_reply")), .startFailureTimer])
        case (.preparing, .failure(let f)), (.connecting, .failure(let f)):  // the call could not start
            guard f.fatal else { return (s, []) }
            var ended = CallState()
            ended.failure = f
            return (ended, s.phase == .connecting ? [.disconnect, .announce(f)] : [.announce(f)])
        case (.live, .failure(let f)):
            if f.fatal { return fail(f) }
            s.failure = f  // the model says a degraded one itself (words_lost): shown only
            return (s, [.startFailureTimer])
        case (_, .failureDismissed):
            s.failure = nil
            return (s, [])
        case (.live, .failureTimeout):
            if s.failure?.fatal == false { s.failure = nil }
            return (s, [])
        case (.live, .status(let code)):
            if code == "model_reconnecting" { s.reconnecting = true }
            if code == "model_recovered" { s.reconnecting = false }
            return (s, [])
        case (.live, .youSpeaking):
            s.heardYou = true
            return (s, [.restartIdleTimer])
        case (.live, .idleTimeout):
            let busy = s.keyDown || (s.micOn && !s.handsFree) || s.agent == .speaking || s.agent == .thinking
            if busy { return (s, [.restartIdleTimer]) }
            return (ended(nil), [.disconnect])
        case (.live, .reconnecting):
            s.reconnecting = true
            return (s, [])
        case (.live, .reconnected):
            s.reconnecting = false
            return (s, [])
        case (.connecting, .disconnected(let why)), (.live, .disconnected(let why)):
            return (ended(why), [])

        case (.preparing, .hangUp):
            return (ended(nil), [.cancelPrepare])
        case (.connecting, .hangUp), (.live, .hangUp):
            return (ended(nil), [.disconnect])
        case (let phase, .newSession):
            let stop: [CallEffect] = phase == .preparing ? [.cancelPrepare] : phase == .idle ? [] : [.disconnect]
            return (ended(nil), stop + [.forgetSession])
        case (let phase, .micDenied):
            return (ended(micWarning), phase == .idle ? [] : phase == .preparing ? [.cancelPrepare] : [.disconnect])

        default:  // a late event of a call that has ended, or one that does not apply in this phase
            return (s, [])
        }
    }

    static func ended(_ warning: String?) -> CallState {
        var s = CallState()
        s.warning = warning
        return s
    }

    /// A fatal failure: the call ends, the failure stays on screen and is said.
    static func fail(_ f: Failure) -> (CallState, [CallEffect]) {
        var s = CallState()
        s.failure = f
        return (s, [.disconnect, .announce(f)])
    }
}

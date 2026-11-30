# Failures in a voice call

A call that broke used to look alive. On 2026-11-29 Gemini Live dropped (1006), refused the resume (1008) and the
session closed, but the room lived on for about 5 minutes: the app showed a call, nothing answered. Startup errors
(no key, a brain that does not start) were sent before the room was connected, so they never arrived either.

The rule now: **every failure is found, said in plain words with what to do next, and a fatal one ends the call.**
orb never pretends to listen.

## 1. What can fail

| Where | Failures | Found by |
|---|---|---|
| Before the call | agent service down, voice worker down, no key, microphone refused | the app (`voiceBlock`), the worker |
| Joining | no worker takes the job, the job fails on start, the agent never listens | the worker; the app's watchdog |
| The model | drop and resume (1006, 1011, GoAway), "already connected" (1008), context full (1007), quota, key refused | the worker |
| The voice core | ears (STT), brain, mouth (TTS) | the worker |
| The network | the person's internet, the worker's LiveKit connection | LiveKit; the app |
| Silence | a turn that gets no reply, a state stuck in "thinking" | the app's watchdog |
| A crash | the job process dies (a native crash in `liblivekit_ffi`, 2026-11-30); LiveKit sends the job again | the app sees the agent leave and come back |

## 2. The contract

`contracts/failures.json` lists each failure code with its severity (`fatal` ends the call, `degraded` goes on),
a title of five words at most, one sentence to say, and the actions the app offers (`try_again`, `use_core`,
`open_settings`). The worker sends

```json
{"type": "failure", "code": "key_rejected", "severity": "fatal", "title": "Gemini key not working",
 "say": "Your Gemini key isn't working. You can fix it in settings.", "actions": ["open_settings"],
 "detail": "Gemini Live refused the API key."}
```

on the bench topic `orb.bench`, and `{"type": "status", "code": "model_reconnecting"}` while it recovers. The detail
is for the log and the inspector; it never holds a key. The worker's catalogue (`orb_voice/failures.py`) and the
app's are checked against the contract by tests.

## 3. The worker (`orb_voice/main.py`)

- `failures.classify(error)` gives the code: what the person can act on first (key, quota, internet, context), then
  the part that failed (`stt_error` ears, `llm_error` brain, `tts_error` mouth, realtime model).
- `end_call` connects the room if it is not yet (a failure before `session.start` was lost), sends the failure,
  waits for it to go out, then `delete_room`.
- `delete_room` checks the room is gone and tries again: LiveKit's API often does not find a room made a second
  before, and `ctx.delete_room()` says nothing on NOT_FOUND (4 of 8 early failures stayed open). Past the tries the
  agent leaves the room, so the app sees it go.
- Every mode registers `end_on_close`: a session that closes on an error ends the call. A session that closes
  because the person left ends quietly.
- The agent service down (`ensure_session`), a Gemini session that can't be made (no key), and a brain that does not
  open all go through `end_call`.

## 4. Proving it

`apps/voice-agent/scripts/failure_matrix.sh` joins a call per fault and checks the code and that the call ends
within 5 s. Faults are named by the caller in a data message on `orb.fault` and honoured only by a worker started
with `ORB_FAULTS=1` (`orb_voice/faults.py`); each goes through the path a real failure takes (the model fault calls
LiveKit's own `_on_error`).

| Fault | Code | Result (2026-11-30) |
|---|---|---|
| service_down | service_down | ended in 2–5 s |
| no_key | key_missing | ended in 2–3 s |
| model_error | model_lost | ended in 4–5 s |
| brain_fail (voice core) | brain_failed | ended in 2–3 s |

## 5. Gemini's resume (`gemini_live._PatientLive`)
After a drop the plugin reconnects 0.1 s later with its resume handle; Google may still hold the old socket and
refuse with 1008 "already connected", and the plugin took a failed connect as fatal. The session's client now has a
patient `connect`: that refusal is tried again after 0.5, 1 and 2 s (with jitter), then once without the handle (the
plugin then sends the conversation again from LiveKit's history). Any other connect error fails as before. The app
gets `model_reconnecting` and `model_recovered`. Back after a drop while the person's turn had no answer yet, the
worker sends `words_lost` and Gemini asks them to say it again: their words were lost with the socket.

Proved with the `gemini_drop` fault (the socket cut without a goodbye, 1006): 4 of 4 calls reconnected, asked to
repeat and went on (2026-11-30). Google accepted every resume in 8 drops, so the 1008 retry itself is covered by
unit tests only.

## 6. The app
- `Failure` (OrbKit/Call/Failure.swift) is the catalogue, checked against the contract by a test.
- `CallMachine` takes the worker's `failure` and `status`:
  - a fatal failure ends the call, stays on screen and is said (`announce`);
  - a degraded one is shown for 8 s, and the model says it itself.
- Its watchdogs, all in the pure machine:
  - **no agent in 15 s:** the call ends with `no_agent`. It was only a warning, with the call up until the idle
    timeout.
  - **the agent leaves:** `agentLeft`, not "idle". It has 6 s to come back (LiveKit sends the job again after a
    crash), then `words_lost` is said, else the call ends with `agent_left`.
  - **thinking with no reply for 25 s:** `no_reply` is said, and the stuck "thinking" no longer holds the idle
    timeout.
- `FailureVoice` (OrbApp) plays a short sound and says the line with the Mac's voice (setting `speakFailures`, on).
- The notch opens to the peek by itself for 10 s with a failure card: the line, the actions (Try again starts a
  hands-free call, Use Core switches the engine and calls, Settings opens the voice settings) and ×.

Checked in the real app on 2026-11-30, with the worker under `ORB_FAULT=model_error`: the notch opened with "Lost
connection to Gemini", "I lost my connection to Gemini, so I've ended the call.", Try again and Use Core, and the
Mac said the line.

## 7. Before the call
- The agent service asks the voice worker's health page (`worker_ready`), not only its port: a worker that lost
  LiveKit keeps its port and answers 503. The status says `worker: false`, and the token is refused at once with
  `{"error": ..., "code": "worker_down"}` instead of a call that waits 15 s for no agent.
- The app maps its checks to failures with the same card:
  - the worker not ready, or LiveKit on this Mac down: `worker_down`;
  - LiveKit Cloud unreachable: `network_lost`;
  - no key: `key_missing`;
  - a service that does not answer: `service_down`;
  - a refused token: its `code`.
- `scripts/dev.sh` starts the worker again when it exits (`keep`: 2 s, doubling to 30 s). Checked: the worker killed,
  back in 4 s, the next call answered; stopping the stack leaves no worker behind.

## 8. Still to do
- An upgrade of LiveKit's native library (rtc 1.1.21, a segfault seen once in about 30 calls; known on macOS arm64,
  livekit/rust-sdks #1465): the env is shared with another checkout, so it waits for a decision.

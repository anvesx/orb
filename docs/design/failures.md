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

## 6. Still to do
- **The app:**
  - a failure card in the notch (visible, not on hover) with the actions;
  - the `say` line spoken by the Mac's own voice, since a dead backend can't speak;
  - watchdogs: no agent in 15 s, not listening in 10 s, no reply 25 s after a turn;
  - the agent leaving waits about 5 s for LiveKit to send the job again, then `words_lost` or `agent_left`.
- **The token:** refuse it with `worker_down` when the worker's health page is not OK.

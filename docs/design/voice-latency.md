# Voice latency: measure every turn, then remove the waits

Status: in progress (2026-11-26). Tickets LAT-1 to LAT-5.

## 1. What the test call showed (2026-11-25, Gemini Live, screen on)

The person waited about 2 to 3 s for every reply. The logs of that call:

| Step | Time | Owner |
|---|---|---|
| Gemini waits for silence before it ends the turn | 700 ms on every turn (`silence_duration_ms`) | Gemini setting |
| Tool answered | explain 0.22 s, mark 0.64 to 0.76 s, read_screen 0.79 s (OCR 0.6 to 1.6 s) | app |
| Tool call to orb's first sound | 1.0 to 2.7 s | Gemini, because of BLOCKING |
| Diagram writer | 2.4 to 3.7 s, in the background | agent service |
| Gemini input per reply | 2.5k tokens, then 11k two minutes later | screen frames |

The causes:
1. **Every tool blocked the reply.** We set `tool_behavior=BLOCKING` for all tools. Gemini stopped, waited for the
   answer, then generated a new reply. `gemini-3.8-live` supports non-blocking tools (Google: "Asynchronous function
   calling is supported on gemini-3.8-live and required on gemini-3.8-live-extended-thinking"). So the BLOCKING
   setting was also wrong for the extended-thinking model.
2. **No end-of-speech signal.** With Gemini's server VAD, LiveKit only learns that the person spoke when Gemini starts
   a reply. So `user_state` was almost never "speaking":
   - LiveKit's frame sampler sent the screen at its "silent" rate (0.3 fps) all the time;
   - no turn had `e2e_latency`, so nothing could be measured.
3. **Screen frames filled the context** (about 36 frames in 2 minutes). Their JPEG encoding also ran on the event loop
   ("event loop blocked for 113ms ... PIL resize"). That delays audio.
4. **700 ms of silence** before every turn ends. Google's recommended range is 500 to 800 ms, and its own default is
   about 800 ms.

The drawing engine itself is not on the speech path. The diagram is written in the background, and the canvas
answers in 0.06 ms (placement) to 6 ms (layout).

## 2. Design

### Measure (LAT-1)
`TurnClock` (`orb_voice/turn_clock.py`) writes one log line, `turn timing`, per reply, in every voice mode. A
barge-in's stop starts the next turn. A drawing that lands after its reply is logged on its own, as `late tool`. So the
Gemini path and a cascaded STT, LLM and TTS path compare on the same numbers.
- **wait_ms:** the person stopped speaking → orb's first audio. This is the number to lower.
- **heard_ms:** the stop → the final transcript.
- **tools:** each tool's name, its start after the stop, its duration and whether it worked.
- **after_tool_ms:** the last tool's answer → orb's first audio.
- **tokens:** the model's input tokens of the turn, by kind (audio, image, text, cached).

The stop comes from a local Silero VAD that only observes. In Gemini mode:
- `turn_detection` stays `realtime_llm`, so Gemini still ends turns and handles barge-in;
- the local VAD sets `user_state`, and with it the frame sampler and LiveKit's own `e2e_latency`;
- the pause on overlapping speech is off, so the local VAD can never stop or pause Gemini.

The app logs the person-side number, `turn.wait`: the person's speech ends (active speaker) → orb's state is speaking.
That number includes the network.

### Non-blocking draw tools (LAT-2)
- **Blocking, per function:** read_screen and the persona note. Gemini needs their answer before it can speak.
  - The extended-thinking model accepts only non-blocking tools, so there every tool is non-blocking.
- **Non-blocking:** mark, explain, revise, erase and undo. Gemini speaks while orb draws.
  - **Each answers at once.** The answer is `{"drawing": true, "id": <opId>}`. The worker can give the id up front
    because the app now uses the op's id for cards too, as it already did for marks.
  - **mark and explain want a reply unless orb is speaking** (`reply_required`). A `SILENT` answer to a model that
    ended its turn on the call left it quiet for good: 24 s and 18 s on 2026-11-29 with gemini-3.8-live. While orb
    speaks the answer stays `SILENT`, since Gemini goes on by itself. revise, erase and undo stay `SILENT`.
    `scripts/join_check.py --screen --expect-tool explain --max-silence 3` checks it in a real call.
  - **Why the tool must not wait for the app:** when Gemini's next words start a new generation, LiveKit interrupts
    the speech that runs the tool. It then waits for the running tool to finish (`generation.py`, "waiting for
    function call to finish before fully cancelling"). So a tool that waited on the RPC would hold Gemini's words back
    for the whole drawing.
  - **Ops reach the app in order:** one canvas op at a time, so "erase last" means the newest drawing.
  - **A failed drawing** (`found: false` or `error`) calls `session.generate_reply` with the reason. Gemini then says
    it in a reply of its own, after its current one. This works even when the turn was interrupted (an interrupted
    turn's tool results are always sent silently).
- **The diagram wording.** explain's description and the screen rules no longer ask Gemini to say the beats "in those
  words". They asked for it before, and the replies sounded robotic. Gemini now explains in its own sentences and works
  each beat's phrase in when it reaches that part.

### Turn end (LAT-3)
`silence_duration_ms` changes from 700 to 500, the low end of Google's recommended range. The start sensitivity stays
LOW: that is the setting that stops a short "Mhm" from cutting orb off.

Hybrid VAD comes next, after LAT-1 has data. In hybrid mode the local VAD sends `audio_stream_end` at the end of
speech, and the server's VAD stays as a fallback. It can cut off a person who pauses mid-thought, so it needs measured
pauses first.

### Screen frames (LAT-4)
- **Frames only while the person speaks:** 1 fps when speaking, 0 fps when silent. With a real `user_state`
  (from LAT-1), this is what LiveKit's sampler was meant to do.
- **JPEG encoding runs in a thread,** not on the event loop.

### Read ahead (LAT-5)
When the person stops speaking, the app runs OCR on the latest frame, which is cached by frame. read_screen then
answers from that cache: OCR was 0.6 to 1.6 s of read_screen's 0.8 to 1.6 s.

## 3. Tickets

| # | Ticket | Done when |
|---|---|---|
| LAT-1 | TurnClock, observer VAD, per-modality tokens, `turn_timing` bench event; app `turn.wait` | tests green; one line per reply in voice.log |
| LAT-2 | Per-tool behaviour; draw tools answer at once with the op id (cards use it too); ordered canvas queue; failures said through a reply of their own; explain wording | tests green |
| LAT-3 | `silence_duration_ms` 500 | test green |
| LAT-4 | Frames only while speaking, encoding off the loop | tests green |
| LAT-5 | App OCR read-ahead when the person stops speaking | Swift tests green |

After these, the person makes one test call. Its `turn timing` lines are the baseline that the cascaded voice core
must beat.

# The voice core: ears, brain and mouth, with drawing in the brain's own words

Status: in progress (2026-11-27). Tickets VC-0 to VC-7.

## 1. Why a new core

Gemini Live hears, thinks and speaks in one model. The test calls of 2026-11-26 (`turn timing` lines, voice-latency.md)
showed where that stops:

| Turn | Time to orb's first sound (`lk_e2e_ms`) | Why |
|---|---|---|
| Plain talk | 844 to 2204 ms, typical 1.6 s | one model, server silence timer 500 ms |
| Reads the screen | 3.8 s | `read_screen` round trip (0.8 s), then 1.7 s more before speech |
| Draws a diagram | 4.5 to 7.9 s waits; often only the title appeared | the diagram is written by a second model (`/v1/sketch`, about 2 s) and arrives after orb has stopped talking |
| Input tokens | 2.6k, then 13.7k, `in_cached` 0 on every turn | screen frames and history, never cached |

The brain is also fixed: a voice model, not the strongest text model. The core splits the work so each part is the
best at one thing:

- **Ears** turn speech into text while the person talks.
- **Brain** (Claude) writes what orb says and what it draws, as **one stream**.
- **Mouth** speaks each line as soon as it is written, in the voice the person picked.
- **The app** draws each mark while orb says the words it belongs to.

Gemini Live stays as a mode. Nothing that works today is removed.

## 2. The picture

```
 MAC APP (Swift)                          VOICE WORKER (Python, LiveKit Agents)
 mic ─ AEC ─▶ audio track ═════════════▶ Ears (streaming STT: interim + final words)
                                             │
                                          turn end: Silero VAD + LiveKit turn detector (local, CPU)
                                             │      preemptive: the brain starts on the stable words
 screen ─▶ read-ahead (OCR) ─RPC─────────▶ Brain (one stream, see section 4)
                                             │   "Mango is a stone fruit. <mark …/> Apple is a pome. …"
                                             ▼
                                          Script parser (pure)
                                         ┌───┴──────────────────────┐
                                         ▼                          ▼
                                      Mouth (TTS per line)       canvas ops, each with the exact words
                                         │                       it belongs to (cue) ──RPC──▶ app:
 speaker ◀══════ audio + lk.transcription ┘                       grounds marks, lays out cards now,
 Pacer: reveals a mark or beat when its cue is heard ◀═══════════ reveals them when orb says the cue
```

Every step reports to `TurnClock`: one `turn timing` line per reply, as today, with `ears_final_ms`, `brain_first_ms`,
`mouth_first_ms` added (section 7).

## 3. Parts and choices

Each part is a seam with a provider-neutral name. Only adapter files name a vendor.

| Part | Seam (LiveKit type) | Now | Fallback | Why |
|---|---|---|---|---|
| Ears | `stt.STT`, streaming | Gemini Live transcription (`gemini-3.5-transcribe-live`, LiveKit's `google.beta.gemini_stt`) | the orb speech service (local, off by default) | streams interim words; Hindi and code-switching; custom vocabulary up to 1000 terms; the client ends the audio, so there is no server silence timer |
| Turn end | LiveKit turn handling | Silero VAD + `TurnDetector("v1-mini")`, local, already used by the orb pipeline | VAD silence only | already in the worker; small; `min_delay` / `max_delay` bound the wait |
| Brain | `llm.LLM` | Claude through the person's own Claude login (Agent SDK, one session kept open for the whole call) | Gemini Flash text (the key we have) | the strongest text model; one stream for speech and drawing |
| Mouth | `tts.TTS`, one call per line | Gemini TTS (`google.beta.gemini_tts`, streams PCM per line) | the orb speech service (Kokoro, local) | the 30 voices of the voice picker, unchanged; a TTS model only reads what it is given |

Not chosen, and why (research notes are outside the repo):
- **Apple speech**: no Hindi.
- **Wispr Flow's model**: closed, no API.
- **OpenAI transcription**: needs a key we don't have and has no published Hindi accuracy.
- **Gemini Live as the mouth**: it cannot be told to read text exactly; it adds and drops words.
- **A new end-of-turn model** (for example Smart Turn): LiveKit's detector is already in the worker. VC-1 measures it on
  Hinglish first; a second model comes only if the numbers ask for it.
- **The Agent SDK per turn**: a new CLI process per question costs 1 to 2 s. One session per call pays it once, when the
  call starts.

## 4. The script: one stream for speech and drawing

The brain writes plain sentences. Drawing is a tag between them, placed **right before the words it belongs to**:

```
Mango and apple are different kinds of fruit.
<explain title="Mango vs apple" layout="row">{"nodes": [...], "edges": [...]}</explain>
<beat/>A mango is a stone fruit, with one big seed.
<beat/>An apple is a pome: the seeds sit in a core.
<mark kind="text" style="underline" target="seven grams of fibre"/>And look here: seven grams of fibre.
```

| Tag | Becomes | Cue (what the app waits for) |
|---|---|---|
| `<mark kind style target [note] [to to_kind]/>` | canvas op `mark` (same fields as the tool) | the first words spoken after the tag |
| `<explain title layout>spec</explain>` | canvas op `explain` **with the diagram spec inside**: the app lays it out at once, with no `/v1/sketch` call | — |
| `<beat/>` | beat k of the last card | the first words spoken after it |
| `<erase id/>`, `<undo/>` | the canvas ops of the same names | — |

Rules:
- **The tag never reaches the voice or the captions.** The parser takes tags out of the text stream as it streams.
  Text inside a tag is never spoken.
- **A broken tag is dropped, never spoken.** Bad attributes, an unknown name, a spec that fails validation, or a tag that
  is still open when the reply ends: the op is skipped, the log says why, and the speech goes on. A drawing failure can
  never silence orb.
- **Cues are exact.** The cue is the next three words of the brain's own text, and a TTS model speaks exactly that
  text, so the app's Pacer hears the cue word for word. This replaces the beats that Gemini had to "work in" by
  paraphrase.
- **Ops go out as soon as they are parsed**, in order (`ScreenTools.draw`'s queue). The app grounds a mark and lays out
  a card while the words before it are still playing, then reveals each one on its cue. Drawing waits for speech;
  speech never waits for drawing.
- **The first spoken line comes before any spec.** The prompt asks for one short sentence before an `<explain>`, so the
  mouth starts while the spec is still being written.

The spec is the `DiagramSpec` of decision 0023 (`contracts/scene.schema.json`) without `beats`: the k-th `<beat/>`
reveals the parts listed in the spec's k-th beat, and the parser fills `beats[k].cue`. The parser only checks that the
spec is a JSON object with nodes; the app validates and clamps it with the same limits as a `/v1/sketch` answer
(drawing-engine.md section 9.2), so the rules live in one place.

## 5. A turn, step by step

1. The person speaks. Ears stream interim words to LiveKit. When the person stops, the app reads the screen ahead
   (`prepare`, LAT-5); the worker asks for that read with `read_screen` as the turn ends.
2. The turn detector decides the turn has ended. With preemptive generation on, LiveKit has already started the brain
   on the words so far; if the final words differ, it throws that reply away and starts again (LiveKit's own logic).
3. The brain's message for this turn: the person's final words, the screen's text (front app, window, selection, the
   text around the pointer, budgeted to 6 KB), and, when the person refers to something seen, the latest screen frame.
   The history lives in the brain's session; only the new message is sent.
4. The brain streams. The script parser yields speech text to LiveKit's TTS path and sends canvas ops to the app.
5. LiveKit's sentence tokenizer cuts the speech into lines (the first one short, `FirstClauseTokenizer`), and the mouth
   speaks each line. LiveKit publishes the transcription in step with the audio.
6. The app's Pacer hears each cue and reveals that mark or beat.
7. If the person interrupts, LiveKit stops the audio. The next brain message starts with what orb actually said before
   it was cut off, so the brain knows what was heard.

## 6. Context

- **The fixed part is cached.** The system prompt (voice rules, script rules, the person's settings) stays the same for
  the whole call, so every turn after the first reads it from the prompt cache.
- **The screen goes in the message, not through a tool.** There is no `read_screen` round trip in the reply.
- **Screens don't pile up.** Only the newest message carries screen text or a frame; older screens are not resent.
- **Shortening.** When the session's input passes a token budget (measured from the brain's usage, not counted in
  turns), the oldest turns are summarised into one note. Never mid-turn, and only at a turn boundary, so the cache
  stays valid between shortenings.
- **Not used:** models that rewrite their own history every turn (NVIDIA's "Letting Models Manage Their Own Context",
  arXiv 2611.34147). Voice turns are short, and editing history each turn would break the prompt cache. It may suit a
  long-running background agent later.

## 7. Measuring

`TurnClock` gains three marks, all relative to the person's stop:
- `ears_final_ms`: when the final words arrived.
- `brain_first_ms`: the brain's first text token.
- `mouth_first_ms`: the mouth's first audio frame.

The clock also logs `ops` (how many canvas ops the reply made), `ops_dropped` (broken tags) and `cached_tokens` for the
brain. The existing `lk_e2e_ms` stays the one number to compare against Gemini Live.

**Budget for a plain turn** (estimates from vendor docs and third-party tests, measured in VC-1):

| Step | Budget |
|---|---|
| turn end after the person stops | 200 to 400 ms |
| final words | 100 to 200 ms after the turn end, often before it |
| brain's first line | 400 to 700 ms, partly hidden by preemptive generation |
| mouth's first audio | 300 to 500 ms |
| **total** | **about 0.9 to 1.3 s**, against 1.6 s for Gemini Live today |

Screen and drawing turns gain the most: no `read_screen` call, no diagram writer, and the drawing comes with the words.

## 8. Failure

| Failure | What happens |
|---|---|
| Ears socket drops | LiveKit's retry reconnects (the plugin handles the 10-minute session cap); the turn in flight may be lost and the person is told "I missed that" |
| Brain slow (no first token in 4 s) or fails | the fallback brain answers this turn; three failures in a call switch the call to the fallback |
| Mouth fails a line | the line is retried once, then the fallback mouth speaks the rest of the reply |
| A tag is broken | dropped and logged (section 4) |
| The screen changed after the read (scroll, app switch) | the app does not draw stale marks (its grounding already re-checks the target); the brain is told in the next message |

## 9. Code

Python, `apps/voice-agent/src/orb_voice/`:

| File | Holds |
|---|---|
| `script.py` | the streaming script parser: text in, speech text and canvas ops out (pure, no LiveKit) |
| `cascade.py` | builds the call: the `AgentSession` with ears, turn end, brain and mouth; an `Agent` whose `llm_node` runs the parser |
| `brain.py` | `BrainLLM`: LiveKit's `llm.LLM` over a `Brain` protocol (open a session, send one message, stream text and usage, close) |
| `providers/claude_brain.py` | the Claude Agent SDK session (adapter) |
| `providers/gemini_brain.py` | the Gemini text fallback (adapter) |
| `providers/speech.py` | builds ears and mouth from LiveKit's Google plugins (adapter) |

The voice mode `cascade` is added next to `gemini-live` in the session config. The app's model picker lists it; nothing
else in the app changes until VC-5.

Swift, `apps/mac/Sources/OrbKit/`: the `explain` op accepts an inline `spec`; marks and beats carry a `cue`; the Pacer
reveals marks on their cue; a card whose spec is inline skips the sketch call.

## 10. Tickets

| # | Ticket | Done when |
|---|---|---|
| VC-0 | This doc and decision 0024 | committed |
| VC-1 | Bench, cloud only (`apps/voice-agent/scripts/voice_core_bench.py`): ears on the Hinglish clips (script of English words, final latency), brain first-token time (Claude session vs Gemini Flash, with and without a screen frame), mouth first-audio time on our key | numbers in section 7; choices confirmed or changed |
| VC-2 | `script.py`, TDD: tags split from speech across any chunk boundary; cues; broken tags dropped; spec validated | pytest |
| VC-3 | `brain.py` + adapters, TDD with a fake brain: one session per call, only the new message sent, the interrupted-reply note, usage to the clock, fallback on timeout | pytest |
| VC-4 | `cascade.py`: the session, ears, turn end, mouth, the script in `llm_node`, the screen read at turn end, `TurnClock` marks | pytest with fakes |
| VC-5 | App: inline spec, cues on marks and beats, the Pacer for marks, and the late-card fix (a card ready after orb stopped reveals all beats) | swift test |
| VC-6 | Context: cached system prompt, token-budget shortening | pytest |
| VC-7 | Fallbacks wired, docs (LLDs, README), the person's live call | the person's test, `turn timing` lines compared with Gemini Live |

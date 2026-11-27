# The voice core: ears, brain and mouth, with drawing in the brain's own words

Status: in progress (2026-11-27). Tickets VC-0 to VC-7. Revised after the VC-1 bench and a design review.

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
 mic ─ AEC ─▶ audio track ═════════════▶ Silero VAD ── speech start / end ──┐
                                             │                               ▼
                                             └─ audio ─────────────▶ Ears (streaming STT; we send activity start/end)
                                                                             │ final words ~0.5 s after the end
 you stop ─▶ read-ahead (OCR) ─▶ screen text pushed to the worker ──┐        ▼
                                                                    └──▶ Brain (Claude session, one stream)
                                                                             │ "Sure. <mark id=m1 …/>Look at this line. …"
                                                                             ▼
                                                                          Script parser (pure)
                                                                         ┌───┴───────────────────────┐
                                                                         ▼                           ▼
                                                                    Mouth (TTS per line)      canvas ops with reply id
                                                                         │                    and atWord ──RPC──▶ app:  
 speaker ◀════════ audio + aligned lk.transcription ════════════════════┘                    grounds and lays out now,
 WordGate: shows each item when the caption's word count reaches its atWord ◀════════════════ holds it until then
```

Every step reports to `TurnClock`: one `turn timing` line per reply, as today, plus the marks of section 7.

## 3. Parts and choices (measured in VC-1)

Each part is a seam with a provider-neutral name. Only adapter files name a vendor. Numbers are from
`apps/voice-agent/scripts/voice_core_bench.py` on 2026-11-27 (cloud calls from this Mac, one run each).

| Part | Now | Measured | Why |
|---|---|---|---|
| Ears | Gemini live transcription, `gemini-3.5-transcribe-live`, **our adapter** with automatic activity detection off: the worker sends `activity_start` and `activity_end` from Silero VAD | final words **440 to 620 ms** after `activity_end` (5 clips). With Gemini's own silence detection: **1450 to 1670 ms** | the stock LiveKit plugin ignores LiveKit's flush and leaves Gemini's silence detection on, so it costs 1 s more |
| Turn end | Silero VAD + LiveKit `TurnDetector("v1-mini")`, local, as the orb pipeline | measured in the live call (VC-7) | already in the worker |
| Brain | Claude Haiku 5.5 through the person's Claude login: one Agent SDK session per call, thinking off | first token **p50 760 ms, p90 1.2 s** (12 turns); Sonnet p50 1.0 s; session opens in 160 to 400 ms | the strongest model we can use; Haiku for speed |
| Mouth | Gemini TTS `gemini-3.8-flash-tts`, one request per line (LiveKit's `StreamAdapter`, aligned transcript) | first audio **p50 780 ms** (flash-lite 850 ms, the plugin's default 1075 ms) | the 30 voices of the voice picker; reads exactly the text it gets |

**The Agent SDK must be cut off from the person's own Claude Code setup.** The first brain run carried 76k to 95k
tokens of hidden context per turn (the person's MCP servers and plugins), and its first token took 1.3 to 4.9 s. The
session is opened with `tools=[]`, `setting_sources=[]`, `strict_mcp_config=True`, `mcp_servers={}`, `plugins=[]`,
`skills=[]`, a scratch `cwd`, `include_partial_messages=True` and thinking off. A test checks the options.

**Script of the words.** With `hi-IN` or no language, English words in Hinglish come back in Devanagari ("बैश में
नेस्टेड"); with `en-IN` they sometimes come back in Latin script but whole phrases can be lost. The brain reads both
scripts, so v1 uses no language code and keeps the words faithful; the caption's script is a later, separate fix.

Not chosen:
- **Apple speech**: no Hindi.
- **Wispr Flow's model**: closed, no API.
- **OpenAI transcription**: needs a key, and has no published Hindi accuracy.
- **Gemini Live as the mouth**: it can't be held to reading text exactly.
- **A second end-of-turn model**: the worker already has one.
- **Fallback brain, ears and mouth in v1**: no failure rate has been measured yet. A failed turn says "I lost that, say
  it again"; fallbacks come when the logs ask for them.

## 4. The script: one stream for speech and drawing

The brain writes plain sentences. A drawing is a tag **at the start of the sentence it belongs to**:

```
Mango and apple are quite different.
<explain id="c1" title="Mango vs apple" layout="row">
mango: Mango | stone fruit
apple: Apple | pome
mango -> apple: both sweet
</explain>
<beat show="mango"/>A mango is a stone fruit, with one big seed.
<beat show="apple, mango>apple"/>An apple is a pome: the seeds sit in a core.
<mark id="m1" kind="text" style="underline" target="seven grams of fibre"/>And look here, seven grams of fibre.
```

| Tag | Becomes |
|---|---|
| `<mark id kind style target [note] [to to_kind]/>` | canvas op `mark`, fields as the Gemini tool |
| `<explain id title layout>lines</explain>` | canvas op `explain` with an inline spec, so the app lays it out at once and calls no writer |
| `<beat show="ids"/>` | joins the last card: those nodes and edges show from this word |
| `<revise id>change</revise>`, `<erase id/>`, `<undo/>` | the canvas ops of the same names |

**The compact spec.** One line per node, `id: Label | detail`, and one per edge, `from -> to: label`. Shapes and tones
take their defaults; an optional `[shape, tone]` after the label sets them. About 50 tokens for five nodes, against
300 to 600 for the JSON `DiagramSpec`, so speech pauses for well under a second. The parser turns it into the
`DiagramSpec` of decision 0023; the app validates and clamps it with the same limits as a `/v1/sketch` answer.

**Rules of the parser**
- **Only the six tag names are tags.** Any other `<…>` is speech, so "Vec<String>" is still said.
- **A tag never reaches the voice or the captions.** It is removed from the stream as the stream arrives, across any
  chunk boundary.
- **A broken tag is dropped and logged; speech goes on.** This covers bad attributes, an explain with no nodes, and a
  tag still open at the end of the reply. `<explain>` closes at `</explain>` or at 2 KB.
- **The brain chooses the ids** (`m1`, `c1`), so it can later erase or revise what it drew.
- **Each op carries `reply` and `atWord`.** `reply` is the id of the reply's speech (LiveKit's speech handle), and
  `atWord` is the number of spoken words in the reply before the tag. Words are whitespace-separated tokens with a
  letter or a digit, counted the same way by the worker and the app.
- **A mark goes to the app as soon as it is parsed**, so the app grounds it while the words before it play.
- **A card goes once its beats are known**: at the next card or at the end of the reply, with `spec.beats` (the parts
  each beat shows) and `beatWords` (the word each beat starts at). The brain writes faster than orb speaks, so the card
  is usually there before its words are said; when it is late, what is due shows at once.
- **The app shows nothing until its reply plays.** The worker sends `play` when a reply's audio starts and `cut` when
  the person cuts it off. The app's `WordGate` shows each held drawing when the playing reply's captions reach its
  word, drops a reply that never plays (LiveKit threw it away) or is cut, and shows what is left 0.6 s after orb
  stops, so a count that runs short still draws everything.
- **The contract** `contracts/canvas-ops.json` (`voice_core`) is made by the parser from `voice_core_script` and
  decoded by the app; a test on each side keeps them equal.

## 5. A turn, step by step

1. **The person speaks.** Silero VAD sees speech start and the ears get `activity_start`. When VAD sees the end, the
   ears get `activity_end` and the final words arrive about 0.5 s later. At the same moment the app reads the screen
   ahead (LAT-5), and the worker asks for that read at the same moment. The brain's message waits at most 150 ms for it,
   and no `read_screen` happens during a reply.
2. **The turn ends** when LiveKit's turn detector agrees. With preemptive generation on (its audio off), the brain has already started
   on the final words. If the turn goes on and the words change, LiveKit drops that reply. The brain is then told, at
   the head of the next message, "Ignore your last answer: I wasn't done. I said: …". This is one line and keeps the
   session; forking a session would cost a new process.
3. **The brain's message** holds the final words, the screen text (front app, window, selection and the text around
   the pointer, up to 6 KB), what was cut off or failed last time (step 7), and a screen frame only when the person
   asked about something on screen that is not text. The session keeps the history, so only the new message is sent.
4. **The brain streams.** The parser yields speech text and sends ops.
5. **The mouth speaks.** LiveKit's sentence tokenizer cuts the speech into lines (the first one short), and the mouth
   speaks each line. `use_tts_aligned_transcript` puts each line's text on `lk.transcription` when its audio starts.
6. **The app reveals** each held item when the caption's word count reaches its `atWord`.
7. **On an interruption** LiveKit stops the audio. The worker sends `cut {reply}`, and the app drops every item of that
   reply that has not been shown yet. The brain session is interrupted and read through to its end
   before the next message goes out, so two replies never mix. The next message starts with what was actually said,
   which drawings were shown, and any marks that could not be found.

## 6. Context

- **The worker keeps the record of the call**: LiveKit's chat context plus the drawings that were shown. The brain
  session is a fast cache of that record. When the session must be rebuilt (shortening, or a broken session), a new
  session starts from a summary of the record and the last few turns.
- **The fixed part is cached.** The system prompt (voice rules, script rules, the person's settings) is the same for
  the whole call; measured cache reads grew 1.9k → 3.1k tokens over six turns with almost nothing written.
- **The screen goes in the message, not through a tool**, and only the newest message carries one.
- **Shortening**: when the session's input passes a token budget (from the brain's usage), the session is rebuilt from
  the record at the next turn boundary. The new session is opened in the background while the old one keeps answering,
  so nobody waits for it.
- **Not used**: models that rewrite their own history every turn (NVIDIA's "Letting Models Manage Their Own Context",
  arXiv 2611.34147). Voice turns are short, and editing history each turn breaks the prompt cache.

## 7. Measuring

`TurnClock` gains these marks, all relative to the end of the person's speech (VAD):

| Mark | Meaning |
|---|---|
| `ears_final_ms` | the final words arrived |
| `screen_ms` | the screen text arrived |
| `brain_first_ms` | the brain's first text token |
| `mouth_first_ms` | the mouth's first audio frame |

It also logs `ops`, `ops_dropped`, `cached_tokens` and `preempt` (whether the preemptive reply was kept). `lk_e2e_ms`
stays the one number to compare with Gemini Live.

**Budget from the measurements**, a plain turn, from the end of speech:

| Step | Time |
|---|---|
| VAD end of speech (`vad_min_silence`) | 0.35 to 0.55 s |
| final words, after `activity_end` | 0.45 to 0.6 s |
| brain's first line | 0.75 to 1.2 s |
| mouth's first audio | 0.75 to 0.85 s |
| **total** | **about 2.3 to 3.2 s in sequence; about 1.8 to 2.4 s** once preemptive generation hides the turn detector's wait |

So the cascade does **not** beat Gemini Live's 1.6 s on plain talk. The plain-turn floor is set by three cloud calls,
each about 0.5 to 0.8 s. What it wins:
- screen turns go from 3.8 s to about 2 s (no `read_screen`);
- drawing turns go from 4.5 to 7.9 s to about 2 s, with the drawing in step with the words;
- the answers come from Claude.

Levers to try in VC-7, in order:
- **The brain starts on the last interim words** at the end of speech, not the final: about −0.5 s if the final
  matches.
- **Hold-to-talk**: release is the end of the turn, with no VAD silence: −0.35 to −0.55 s.
- **The mouth's first request is opened while the brain writes its first words.**

## 8. Failure

| Failure | What happens |
|---|---|
| Ears socket drops | reconnect (the 10-minute session cap is routine); the turn in flight may be lost and orb says "I missed that" |
| Brain: no first token in 5 s, or an error | orb says "I lost that, say it again"; the session is rebuilt from the record in the background |
| Mouth fails a line | retried once, then skipped; the caption still shows it |
| A tag is broken | dropped and logged (section 4) |
| A mark can't be found | the app answers it as today; the next brain message says so, and nothing is said mid-reply |

## 9. Code

Python, `apps/voice-agent/src/orb_voice/`:

| File | Holds |
|---|---|
| `script.py` | the streaming parser and the compact spec: text in, speech text and ops out (pure, no LiveKit) |
| `brain.py` | `BrainLLM`, LiveKit's `llm.LLM` over a `Brain` protocol (open, send one message and stream text and usage, interrupt, close), plus the record and the next-message notes |
| `providers/claude_brain.py` | the Agent SDK session (adapter) |
| `providers/gemini_speech.py` | ears with activity from VAD, and the mouth (adapters over LiveKit's Google plugins) |
| `cascade.py` | builds the call: the `AgentSession` and an `Agent` whose `llm_node` runs the parser |

The voice mode `cascade` joins `gemini-live` in the session config.

Swift, `apps/mac/Sources/OrbKit/`:
- ops carry `reply` and `atWord`;
- `explain` takes an inline spec;
- `WordGate` (`OrbKit/Pacing`) holds the drawings per reply and shows them by word count, and drops them on `cut`;
- the cue-matching Pacer stays for Gemini Live;
- Settings › Voice › Engine: Live (Gemini Live) or Claude (this core), from the next call.

## 10. Tickets

| # | Ticket | Done when |
|---|---|---|
| VC-0 | This doc and decision 0024 | committed |
| VC-1 | Bench (`voice_core_bench.py`): ears, brain, mouth on real services | numbers in section 3 ✓ |
| VC-2 | `script.py`, TDD: tags across chunk boundaries, only known tags, compact spec, `atWord`, broken tags dropped; fuzzed for chunk-invariance and bounded buffers | pytest ✓ |
| VC-3 | `brain.py` + Claude adapter, TDD with a fake session: options isolated, one message per turn, the notes (cut off, ignored, failed marks), one reply at a time, interrupt-and-drain, a dead session opened again | pytest ✓; live check: a cut reply drained, the next one clean |
| VC-4 | ears adapter (activity from LiveKit's flush, reconnect on drops) and mouth, TDD with fakes | pytest ✓; live: finals 423 to 597 ms after the flush, five turns 0.3 s apart |
| VC-5 | `cascade.py` + `cascade_call`: session, turn end, preemptive generation, aligned transcript, ops with `reply`/`atWord`, the screen read at the stop, `play`/`cut`, `TurnClock` marks | pytest ✓ |
| VC-6 | App: ops with `reply`/`atWord`, inline spec, `WordGate`, the engine setting | swift test ✓ |
| VC-7 | Shortening from the record, docs (LLDs, README), the person's live call and the latency levers | the person's test; `turn timing` against Gemini Live |

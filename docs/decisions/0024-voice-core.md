# 0024 · The voice core: separate ears, brain and mouth; drawing written in the brain's stream

Date: 2026-11-27 · Status: proposed

## Decision
- A new voice mode, `cascade`, next to `gemini-live`: streaming speech-to-text (ears), a text model (brain) and a
  text-to-speech model (mouth), joined by LiveKit Agents' pipeline (turn detection, preemptive generation, sentence
  streaming, transcription in step with the audio).
- Now: Gemini live transcription for the ears, with the start and end of speech sent by the worker's VAD (Gemini's own
  silence detection costs about 1 s more); Claude Haiku through the person's own Claude login for the brain (one Agent
  SDK session per call, cut off from the person's Claude Code tools, plugins and settings); Gemini TTS for the mouth.
  Each is an adapter behind a provider-neutral seam. No fallbacks in v1: they come when failure rates are measured.
- The brain writes speech and drawing as one stream: plain sentences, with `<mark/>`, `<explain>`, `<beat/>`,
  `<revise>`, `<erase/>` and `<undo/>` tags at the start of the sentence they belong to. A streaming parser in the
  worker removes the tags from the speech and sends canvas ops, each with its reply id and `at_word`, the number of
  spoken words before it. The app prepares each drawing at once and shows it when the aligned caption reaches that
  word; an interruption drops what was not shown.
- A diagram's spec comes inline, in a compact line syntax (about 50 tokens); the separate diagram writer is not called
  in this mode.
- The worker keeps the record of the call; the brain session is a cache of it, rebuilt from the record when needed.
- Screen text goes in the brain's message at turn end; no `read_screen` round trip during the reply.
The design is `docs/design/voice-core.md`.

## Why
- Measured on Gemini Live: 1.6 s typical to the first sound, 3.8 s with a screen read, 4.5 to 7.9 s with a diagram,
  and diagrams that showed only their title because the spec arrived after orb stopped speaking.
- Measured for the cascade (VC-1): final words 0.45 to 0.6 s after the end of speech, Claude Haiku's first token p50
  0.76 s, Gemini TTS first audio p50 0.78 s. Plain talk will be about as fast as Gemini Live, not faster; screen and
  drawing turns about 2 s.
- A TTS model speaks exactly the text it gets, so cues can be exact words and drawings can land on them.
- Speech and drawing from one writer cannot drift apart; a broken tag is dropped without silencing speech.

## Alternatives
- Keep Gemini Live and tune it: its silence timer, tool round trips and the second model for diagrams are the costs.
- Gemini Live as the mouth only: it cannot be held to reading text exactly.
- A program-like script (code with `say()` calls): one syntax error stops both speech and drawing.
- Cue words matched in the caption: fuzzy, and fires early when the words repeat; a word count is exact.
- The full JSON diagram spec inline: 300 to 600 tokens would hold speech for seconds.
- The Agent SDK per turn: a new CLI process each time costs 1 to 2 s.

## Consequences
- Three vendors in one turn: each gets a timeout, and `TurnClock` logs each part's time, so fallbacks can be added where the logs show failures.
- The Claude login is for the person's own use on their Mac. Shipping orb to others needs an API-key adapter behind
  the same seam.

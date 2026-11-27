# 0024 · The voice core: separate ears, brain and mouth; drawing written in the brain's stream

Date: 2026-11-27 · Status: proposed

## Decision
- A new voice mode, `cascade`, next to `gemini-live`: streaming speech-to-text (ears), a text model (brain) and a
  text-to-speech model (mouth), joined by LiveKit Agents' pipeline (turn detection, preemptive generation, sentence
  streaming, transcription in step with the audio).
- Now: Gemini Live transcription for the ears, Claude through the person's own Claude login for the brain (one Agent
  SDK session kept open per call), Gemini TTS for the mouth. Each is an adapter behind a provider-neutral seam, with a
  fallback (Gemini Flash text for the brain; the orb speech service for ears and mouth).
- The brain writes speech and drawing as one stream: plain sentences, with `<mark/>`, `<explain>spec</explain>`,
  `<beat/>`, `<erase/>` and `<undo/>` tags placed before the words they belong to. A streaming parser in the worker
  removes the tags from the speech and sends canvas ops, each with the exact words that follow it as its cue. The app
  reveals each drawing when orb says its cue.
- A diagram's spec comes inline from the brain; the separate diagram writer is not called in this mode.
- Screen text goes in the brain's message at turn end; no `read_screen` round trip during the reply.
The design is `docs/design/voice-core.md`.

## Why
- Measured on Gemini Live: 1.6 s typical to the first sound, 3.8 s with a screen read, 4.5 to 7.9 s with a diagram,
  and diagrams that showed only their title because the spec arrived after orb stopped speaking.
- A TTS model speaks exactly the text it gets, so cues can be exact words and drawings can land on them.
- Speech and drawing from one writer cannot drift apart; a broken tag is dropped without silencing speech.

## Alternatives
- Keep Gemini Live and tune it: its silence timer, tool round trips and the second model for diagrams are the costs.
- Gemini Live as the mouth only: it cannot be held to reading text exactly.
- A program-like script (code with `say()` calls): one syntax error stops both speech and drawing.
- The Agent SDK per turn: a new CLI process each time costs 1 to 2 s.

## Consequences
- Three vendors in one turn: each gets a timeout and a fallback, and `TurnClock` logs each part's time.
- The Claude login is for the person's own use on their Mac. Shipping orb to others needs an API-key adapter behind
  the same seam.

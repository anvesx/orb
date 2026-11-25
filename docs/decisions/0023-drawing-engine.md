# 0023 · The drawing engine: our own ink, cards from a diagram spec, paced to orb's words

Date: 2026-11-25 · Status: proposed

## Decision
- orb draws with its own ink engine in Swift (`OrbKit/Ink`): seeded, bowed centrelines turned into tapered,
  variable-width outlines, filled and revealed by a centreline mask on Core Animation. No Rough.js, perfect-freehand,
  JavaScriptCore or web view.
- Marks over the screen keep the grounding of decision 0022; the vocabulary grows to eleven styles (adds strike, arrow,
  connect, number, check, cross, frame, spotlight) and a note written in ink.
- Explanations are cards on the calmest part of the screen. A writer model returns a **diagram spec**: validated JSON
  (nodes, edges, a layout template, beats), never code, never coordinates. Our layout places it.
- Gemini Live names the beats it will say in `explain`; the app reveals each beat when orb's output transcription says
  its cue, with fallback timers. Erase, undo and revise are reducer events with an undo history.
- The diagram writer and the vision locator are capabilities behind one `JsonModel` interface with vendor adapters
  (Google now, Anthropic designed and optional, OpenAI later), picked by the keys that exist. Core names say what a
  thing does, never which vendor does it.
- An offline gallery (`orb-gallery`) renders every mark and card to PNG and fails on layout problems; it is how ink
  quality is judged and reviewed.
- One telemetry seam (`Telemetry`, os.Logger category `draw`); no sinks are built.
The design is `docs/design/drawing-engine.md`.

## Why
- The look is the product: uniform-width strokes read as a vector tool; a pen swells, tapers and overshoots.
- Model coordinates were 120 to 500 px off (0022); a spec with ids and a template layout cannot misplace a box.
- Structured JSON is validated, diffed by id (so revise redraws only what changed) and portable across providers;
  model-written code needs a sandbox and cannot be diffed.
- Cues chosen by the speaker match the speaker's words; the Live API has no word timestamps.
- Generated ink cannot be reviewed by voice tests alone; a rerunnable gallery makes every change visible.

## Rejected
- **A web view or JavaScriptCore running a drawing library:** a second runtime, a sandbox to maintain, and no gain
  over native Core Animation for vector strokes.
- **The model writes drawing code:** needs a sandbox, cannot be validated or diffed, and ties the prompt to one model.
- **The model gives card coordinates:** it cannot measure text or see calm space as well as the app.
- **Metal for ink now:** rewrites anti-aliasing, fills and text for effects Core Animation already does; revisit only
  for textured brushes or 3D.
- **Local models for writing or locating:** decision 0019.

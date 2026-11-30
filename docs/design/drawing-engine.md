# The drawing engine: ink that looks like a pen, cards that explain, paced to orb's voice

Status: proposed · Branch: `feat/drawing-engine` · Date: 2026-11-25 · Decision: 0023 · Builds on
[screen-canvas.md](screen-canvas.md) (grounding, `Canvas`, `Anchor`, the `orb.canvas` wire format)

## 1. Context
The screen canvas (decision 0022) can find a thing on the screen and put one of four marks on it (underline, box,
marker, circle). The marks are uniform-width `CAShapeLayer` strokes with a live shadow, drawn one after another at fixed
speeds, unrelated to what orb is saying. Three gaps remain:

- **The look.** A uniform stroke reads as a vector tool, not a pen. A real pen swells, tapers, bows, overshoots, and
  leaves a longer tail than it starts with.
- **Explaining.** orb can point but cannot draw a small diagram ("a request hits the cache, a miss goes to the
  database") next to what you are looking at.
- **Timing.** A drawing that appears all at once, or ahead of the words, is a slide. A drawing that grows as orb says
  each part is a teacher.

This design adds an ink engine, a card with a diagram on calm screen space, edits (erase, undo, revise), and pacing to
orb's speech. It extends the canvas; it does not replace it.

## 2. Goals and non-goals
**Goals**
1. Marks and cards that look drawn by a confident hand with a felt pen: tapered, bowed, overshooting, seeded.
2. A full mark vocabulary over the real screen, still grounded by OCR, Accessibility or sight (section 3 of
   screen-canvas.md), so marks land exactly.
3. Explanation cards: the model writes a **diagram spec** (validated JSON), never code and never coordinates; our
   layout places it on the calmest part of the screen.
4. Each part of a card appears while orb says it. Live erase, undo and revise.
5. Provider-neutral producers: the diagram writer and the vision locator are capabilities with adapters (Google now,
   Anthropic designed and optional, OpenAI later). No local models (decision 0019).
6. Every drawing decision is logged under `ai.anvesx.orb`, so a live session can be diagnosed from `log stream`.
7. An offline **drawing gallery** renders every mark and card to PNG, so quality is judged without a voice call.

**Non-goals (this round)**
- 3D. The scene model admits a 3D card body later (section 4.6); nothing 3D is built.
- A web view, JavaScriptCore, Rough.js or perfect-freehand. The ink engine is our own Swift, written from published
  techniques.
- General graph layout. Templates first; a small layered layout is a later ticket.
- Telemetry sinks (Sentry, Datadog), auto-update (Sparkle). One telemetry seam is left (section 12); nothing is wired.
- Anchors that follow a scrolling page or a moving window (screen-canvas.md section 4, still later).

## 3. The picture
```
 Gemini Live (talks)                app (Mac)                                         agent service
 ───────────────────                ─────────                                         ─────────────
 mark(target, style, to?)  ──RPC──▶ Grounding ─▶ Canvas.reduce ─▶ MarkInk ─▶ InkPlan ─▶ InkLayers (CA)
 explain(about, title,     ──RPC──▶ CalmSpace places the paper, answers at once
         beats[])                    └─ POST /v1/sketch {frame JPEG, about, beats, context} ──▶ DiagramWriter
                                                                                            (Google | Anthropic)
                                    DiagramSpec ◀───────────────────────── validated JSON ◀─┘
                                    DiagramLayout ─▶ CardInk ─▶ InkPlan
 orb speaks the beats   ─lk.transcription─▶ Pacer: cue heard → reveal beat k ─▶ InkLayers animates beat k
 erase / undo / revise     ──RPC──▶ Canvas.reduce (history) ─▶ erase backwards / redraw changed parts
```
Gemini Live stays the voice and decides *what* to show. The app decides *where* and *when*. A separate model, behind
the agent service, decides the *diagram's structure*. Keys stay in the agent service.

## 4. Data shapes
Every shape below is a value in `OrbKit` (pure, `Sendable`, tested without UI). The renderer only turns an `InkPlan`
into layers.

### 4.1 Annotation, extended
`Anchor` is unchanged (`.screen(displayID, rects, frameID)`). A card's anchor is the rect that `CalmSpace` chose.
```swift
public struct Annotation: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        case mark(Mark, to: Anchor?)   // `to`: the second target of `connect`
        case card(Card)
    }
    public var id: String              // "m3", "c1": stable, the seed comes from it
    public var kind: Kind
    public var anchor: Anchor
    public var note: String            // written in ink next to a mark; empty for a card
}
```
- **Seeds.** `Seeds.of(id, part)` is FNV-1a of the strings. Today's `id.hashValue` is randomised per process by Swift,
  so the same mark looks different after a restart and the gallery could not be reproduced. A part keyed by a stable id
  redraws identically after an edit.
- **Lifetimes.** Marks keep today's rules (until you talk, 6 s after orb stops, 12 s if never spoken about). A card
  stays until it is erased, replaced by the next `explain`, or the call ends. One card per display.

### 4.2 Mark vocabulary
| `Mark` | For | Ink |
|---|---|---|
| `underline` | a phrase | pen, under each line rect, 2 pt below the baseline |
| `box` | a number, a name, a short block | pen, open rect that overshoots its start |
| `marker` | a sentence to read | highlighter band over each line rect |
| `circle` | a thing, a picture | pen loop, 1.06 turns, drifting out so it does not close |
| `strike` | words that are wrong or old | pen through each line's midline |
| `arrow` | "this one" from calm space | pen, curved shaft from the calm side to the target, chevron head |
| `connect` | "this goes with that" (`to`) | pen arrow between two grounded targets, bend 0.18 |
| `number` | step 1, 2, 3 (note = the digit) | small loop + handwritten digit beside the target |
| `check`, `cross` | right / wrong | pen tick or two crossing strokes at the target's trailing edge |
| `frame` | an area ("this panel") | dashed rounded rect (on 8 pt, off 5 pt, no wobble) + wash tint |
| `spotlight` | "look only here" | dark plate (alpha 0.5) with a rounded hole, padded 10 pt; fades |

A mark's `note` is written in ink beside it (handwriting, 15 pt), placed by the label nudge (section 7.4), not only in
the companion's bubble.

### 4.3 Diagram spec (what the writer model returns)
Flat, enum-driven, every key required, no numeric bounds in the schema (the subset that Google, Anthropic and OpenAI
structured output all accept; bounds are enforced by validation, section 9.3). Lives once in each language:
`contracts/scene.schema.json` (JSON Schema), `DiagramSpec` (Swift `Codable`), `DiagramSpec` (pydantic).
```json
{
  "layout": "row",
  "nodes": [{"id": "req", "label": "Request", "shape": "box", "tone": "plain", "detail": ""},
            {"id": "cache", "label": "Cache", "shape": "box", "tone": "accent", "detail": "hit: answer now"},
            {"id": "db", "label": "Database", "shape": "drum", "tone": "plain", "detail": ""}],
  "edges": [{"from": "req", "to": "cache", "label": ""}, {"from": "cache", "to": "db", "label": "miss"}],
  "beats": [{"reveals": ["req"]}, {"reveals": ["cache", "req>cache"]}, {"reveals": ["db", "cache>db"]}]
}
```
- `layout`: `row`, `column`, `grid`, `cycle`, `hub`, `tree`. `shape`: `box`, `pill`, `ellipse`, `diamond`, `drum`,
  `note`. `tone`: `plain`, `accent`, `good`, `warn`.
- Limits (validated, clamped): 2 to 12 nodes, at most 16 edges, a label at most 4 words and 28 characters, a detail at
  most 8 words, ids `[a-z0-9_]{1,12}`. An edge's id is `from>to`.
- `beats` is aligned by index with the beats Gemini gave in `explain` (section 4.4); the writer only says which parts
  each beat reveals. Every part appears in exactly one beat; parts the writer forgot join the last beat.

### 4.4 Card, beats and cues
```swift
public struct Card: Equatable, Sendable {
    public enum Body: Equatable, Sendable {
        case pending(about: String)    // the paper and title are down, the writer is working
        case diagram(DiagramSpec)
        // later: case figure(FigureSpec), a 3D body (section 4.6)
    }
    public var title: String
    public var body: Body
    public var beats: [Beat]
    public var revealed: Int           // beats 0..<revealed are on screen
}
public struct Beat: Equatable, Sendable {
    public var cue: String             // 2 to 5 words orb will say, from the explain call
    public var reveals: [PartID]       // node ids and edge ids "from>to"; the title is beat 0's
}
```
The cue comes from the speaker, not the writer. Gemini Live says in `explain` the phrases it is about to say; the
answer repeats them ("say these in order"). The words the Pacer listens for are therefore the words Gemini chose.

### 4.5 Ink plan (what the renderer draws)
```swift
public struct InkPiece: Equatable, Sendable {
    public var part: PartID            // "m3", "c1/cache", "c1/cache>db", "c1/title"
    public var outline: CGPath         // the filled shape: a stroke's tapered outline, a wash blob, glyph outlines
    public var centreline: [CGPoint]   // the pen's path: drives the reveal mask and erase
    public var brush: Brush            // pen, felt, highlighter, wash, paper, plate
    public var colour: InkColour       // resolved for the ground under it (section 5.6)
    public var layer: Layer            // .under (wash, paper), .ink, .words
    public var reveal: Reveal          // .pen(length) | .wipe(width) | .fade | .pop
    public var glow: Glow?             // shadowPath glow, marks only
}
public struct InkPlan: Equatable, Sendable { public var pieces: [InkPiece] }   // in draw order
public struct Timing: Equatable, Sendable { public var start: TimeInterval; public var duration: TimeInterval }
```
`MarkInk.plan(mark, rects, to:, seed:)` and `CardInk.plan(card, layout:, seed:)` produce plans. `Pacer` produces
`[PartID: Timing]`. `InkLayers` (OrbUI) turns plan + timings into a layer tree. Nothing in the renderer decides shape,
colour or time.

### 4.6 Why 3D fits later without a rewrite
A 3D figure is another `Card.Body` case with its own spec (parts with ids), revealed by the same `Beat.reveals`, placed
by the same `CalmSpace`, erased and undone by the same reducer events. Only its layer differs (a SceneKit or
RealityKit view hosted in the card's rect instead of `InkLayers`). The spec, the wire op (`explain` with a `kind`) and
the writer capability already have the slot.

### 4.7 Edits and history
New `CanvasEvent` cases, all pure:
| Event | Effect | Undo entry |
|---|---|---|
| `.add(a, opID, at)` | as today | `.remove([a.id])` |
| `.erase(ids)` | removes; `"last"` = the newest, `"all"` = everything | `.restore([Annotation])` |
| `.revise(id, spec, beats)` | swaps a card's body; the renderer diffs parts by id | `.restoreCard(Card)` |
| `.reveal(id, upTo)` | `revealed = max(revealed, upTo)` | none (not an edit) |
| `.undo` | pops one entry and applies it | none |

History is a capped stack (20) of inverse operations as data, so undo is testable and survives anything but a call's
end. `revise` keeps unchanged node ids, so their ink (same seed, same place unless the layout moved them) does not
flicker: removed parts erase backwards, added parts draw, moved parts glide 0.45 s, a relabelled node rewrites only its
words.

### 4.8 Wire format v2 (`contracts/canvas-ops.json`)
`v` becomes 2 on both sides in one change (the worker and the app ship from this repo; there is no v1 client to keep).
`clear` goes; `erase` with `"all"` replaces it.
```json
{"v": 2, "op": "mark", "opId": "a1", "target": "2 Related Work", "kind": "text", "style": "box", "note": "section"}
{"v": 2, "op": "mark", "opId": "a2", "target": "Price", "kind": "text", "style": "connect", "to": "Total",
 "toKind": "text", "note": ""}
{"v": 2, "op": "explain", "opId": "a3", "about": "how a read goes through the cache", "title": "Read path",
 "beats": ["a request comes in", "the cache answers hits", "misses go to the database"], "layout": "row"}
{"v": 2, "op": "revise", "opId": "a4", "id": "c1", "change": "put a CDN before the cache"}
{"v": 2, "op": "erase", "opId": "a5", "id": "m2"}
{"v": 2, "op": "undo", "opId": "a6"}
```
Answers: `mark` as today; `explain` → `{"started": true, "id": "c1", "beats": 3}` at once (section 8.2); `revise` →
`{"started": true, "id": "c1"}`; `erase` → `{"erased": 2}`; `undo` → `{"undone": "erase m2"}`; any failure →
`{"error": "…"}` as a sentence Gemini can say. All ops fit the 15 KB RPC limit (an `explain` is under 1 KB); the
diagram spec itself never crosses LiveKit, it goes app ↔ agent service over HTTP.

## 5. Ink engine (`OrbKit/Ink/`)
Units are points. Backing scale is applied only by the renderer (`contentsScale`). All randomness is `Seeded`
(SplitMix64, kept) from `Seeds.of(id, part)`.

### 5.1 Centrelines
`Centreline` builds the pen's path for each shape, densely sampled (one point per 2 pt):
- **Line.** One bow per segment: a sine hump to one side, peak at the middle, amount 3 % of the length clamped to
  1.5…6 pt, scaled by a random 0.6…1.0 and a random side. Ends jittered ±1 pt along the line; overshoot 0…4 pt at the
  end only (a hand stops late, rarely starts early). Damped on short segments: under 40 pt the bow is halved, under
  12 pt it is zero, so small marks do not look broken.
- **Loop (`circle`, `number`).** Ellipse padded ×1.15 + 8 pt; start angle in the upper-left quadrant (where a
  right-handed loop starts); sweep 1.06 turns; radius modulated by a 2nd harmonic (1.8 %) and a 3rd (1.2 %) with random
  phases; a 2 % outward drift across the sweep so the end passes outside the start. Points: max(28, perimeter / 6).
- **Box.** Four bowed edges, each bowing to its own random side, drawn as one open path that runs past its start by
  min(6 pt, 6 % of the width). Corners keep a 2 pt rounding so the pen does not spike.
- **Arrow.** Shaft as a quadratic through a midpoint offset by `bend × length` (default 0.12, `connect` 0.18,
  alternating sides for parallel edges). Head: one three-point stroke barb → tip → barb, length max(10, 3.2 × pen
  size), half-angle 0.45 rad, drawn after the shaft.
- **Check, cross, strike, dashes.** Built from bowed lines; dashes cut a densified centreline into on/off runs, each its
  own stroke.

### 5.2 Stroke outline (the pen look)
`Stroke.outline(centreline, size, profile) -> CGPath`, our own implementation of variable-width offsetting:
1. Arc length `s` at every sample, total `L`.
2. Width `w(s) = size × pressure(s) × swell(s)`. Pressure rises from 0.35 to 1 over the start ramp
   min(0.2 L, 4 × size) (ease-out quad) and falls to 0.25 over the end ramp min(0.35 L, 7 × size) (ease-in cubic): the
   pen lifts with a longer tail than it lands. Swell = 0.94 + 0.06 sin(s / 7): a faint felt-tip rhythm.
3. Normal at each sample from its neighbours (previous → next). Left offsets forward, right offsets backward.
4. A turn sharper than 90° gets a half-circle fan (6 points) on the outer side, so corners stay round, not mitred.
5. Round caps from half-circle fans at the end widths.
6. Smoothed with quadratic curves through the midpoints of consecutive outline points (no visible facets); filled
   non-zero, so self-overlap at tight turns never darkens.
7. `Stroke.outline(…, upTo: f)` builds the outline of the first `f` of the arc length: the gallery's mid-reveal frames
   use it (section 10.4).

### 5.3 Brushes
| Brush | Size | Alpha | Ends | Used by |
|---|---|---|---|---|
| `pen` | 3.2 pt | 1.0 | tapered | marks over the screen, arrows, loops |
| `felt` | 2.2 pt | 1.0 | tapered, shorter ramps | card node outlines, edges, underline under a title |
| `highlighter` | 0.95 × line height | 0.34 light ground, 0.4 dark | flat, square | `marker` |
| `wash` | fill | 0.14 + 0.08 | soft blob | card `tone` fills, `frame` tint |
| `paper` | fill | 0.96 | crisp, radius 14 | the card's ground |
| `plate` | fill | 0.5 | crisp, even-odd hole | `spotlight` |

- **Highlighter.** A band whose top rises 1 pt and bottom sags 2 pt at the middle, drawn twice ±1 pt apart (0.9 and
  0.7 height) so its edges look dragged. No multiply blend: an overlay window cannot blend into other apps' windows, so
  the colour is chosen against the ground instead: yellow `#FFE066` at 0.34 on light, pink `#FF5FA2` at 0.4 on dark
  (DE-7: any yellow over a dark ground mixes to olive, judged in the gallery at alphas up to 0.55).
- **Wash.** The node's shape rebuilt with half the bow and a different seed (so ink and wash disagree slightly, as a
  real wash does), two glazes (alpha 0.14, then 0.08 offset 1 pt and rotated 1.5°), and a pooled edge (same hue,
  alpha 0.3, 1.2 pt). Fades in over 0.3 s, starting when its outline is 40 % drawn.
- **Glow.** Marks over the screen get a glow in the ink's own colour: `shadowPath` = the outline (blur 6 pt, opacity
  0.5, no offset), set once. Today's shadow without `shadowPath` is recomputed every frame while `strokeEnd` animates.
  Card ink has no glow; the paper separates it from the screen.

### 5.4 Handwriting
- **Font: Kalam** (Indian Type Foundry, SIL OFL 1.1), weights 300/400/700. Chosen for: three real weights (a bold
  title without synthetic bolding), legibility at 13 to 16 pt, and Latin + Devanagari coverage (orb already hears
  Hinglish; Hindi in Devanagari is one setting away). Files in `apps/mac/Resources/Fonts/Kalam/` with `OFL.txt`; the
  licence is listed in Settings → About. Caveat (OFL, `apps/mac/Resources/Fonts/Caveat/`, one variable file 400…700)
  is the runner-up; the choice is one constant, `Lettering.hand`.
- **Choice confirmed in DE-3** from the gallery's `fonts.png` (both faces at 13, 15, 18 and 24 pt, 22 bold,
  Devanagari, step numbers and digits, on the light, dark and photo grounds). Kalam stays, for three reasons seen on
  the page. At the same point size Caveat is about two thirds of Kalam's size, so Caveat at 13 to 15 pt (node labels
  after fitting, details, edge labels) is cramped where Kalam still reads. Kalam's bold is a visibly heavier pen;
  Caveat's 700 is barely heavier than its 400, so a title would need a bigger size to stand out. Caveat has no
  Devanagari, so a Hindi line falls back to the system's upright print face and the card stops looking handwritten;
  Kalam writes both scripts in one hand. Against Kalam: its `1` is a single stroke that reads close to `I` ("I40"),
  where Caveat's `1` is unambiguous; step numbers therefore go inside a drawn loop (`number`), not bare.
- **Registration.** `Fonts.register(at: URL)` with `CTFontManagerRegisterFontsForURL(.process)`. The app passes its
  `Contents/Resources/Fonts`; tests and the gallery pass the repo folder. No `Bundle.module` (the SwiftPM accessor
  does not find bundles inside `Contents/Resources`, see apps/mac/LLD.md "Bundle").
- **Text is ink.** Words are glyph outlines (`CTFontCreatePathForGlyph`) filled like strokes with the `hand` brush, one
  piece per wrapped line on the `words` layer (`Text.ink`), so the gallery and the live renderer share one path, and each glyph gets a seeded baseline wander (±0.6 pt) and rotation (±0.8°) so repeated
  letters do not look stamped. Missing glyphs fall back through the system cascade list.
- **Measuring** uses the same `CTLine`, before layout, so boxes fit their real words (`Text.measure` is the `Measure`
  closure that layout takes).
- **Reveal.** A left-to-right wipe (`InkPiece.Reveal.write(characters:)`): a gradient mask with a 12 pt soft edge,
  tilted 10° with its top ahead, over 0.3 s + 0.028 s per character of the line (0.35…1.4 s). A frozen frame cuts
  at the same slanted edge, without the soft edge. Sizes: title 22 pt bold, node label 16 pt (13 minimum after fitting), detail and edge label
  13 pt, mark note 15 pt.

### 5.5 Pen timing (natural, before pacing)
| Piece | Duration | Next piece may start |
|---|---|---|
| pen / felt stroke of length L | clamp(0.2 + L / 1100, 0.25, 1.1) s | at 75 % of it |
| arrow | shaft + 0.15 s head | at 80 % |
| highlighter band | 0.35 s (left to right) | at 60 % |
| words | section 5.4 | at 70 % |
| wash, paper, plate | 0.3 s fade (paper: + scale 0.97 → 1) | with the next |
| erase (any) | 0.35 s backwards, last drawn first, stagger min(0.04, 0.4 / n) s | — |

Pen easing: `CAMediaTimingFunction(0.3, 0.1, 0.4, 1.0)` (a short press, a long glide, a soft landing); tuned in the
gallery, one constant.

### 5.6 Ink colour on any screen
The companion's colour (`Theme.speak`) is the ink. `Contrast.ink(base, groundLuma)` keeps the hue and darkens or
lightens in 10 % steps until the luminance difference passes 0.2 for strokes and 0.3 (light ground) / 0.45 (dark) for
words; greys go to near-black `#15171C` or white. The ground is the mean luma of an 8 pt ring around the piece's
bounds on the frame (not its inside: a ring around a dark icon is judged against the page). On a card, the ground is
the paper. The app samples (`ScreenFrame.luma(ring:)`); OrbKit decides.

## 6. Renderer (`OrbUI/Ink/InkLayers.swift`, used by `OrbApp/CanvasRenderer.swift`)
- **Tree.** Per annotation: a container; under it three sublayers in z-order `under` (wash, paper, plate), `ink`,
  `words`. Per card beat, one beat container inside each, so a beat can be sped up or erased as a unit.
- **Piece.** One `CAShapeLayer` per piece: `path = outline`, `fillColor = colour`, `strokeColor = nil`,
  `contentsScale = backingScaleFactor`. A stroke with two subpaths of the same brush (a box's four edges) is one layer.
- **Pen reveal.** `mask` = a `CAShapeLayer` with the centreline, `lineWidth = 2 × max width + 2`, round caps,
  `strokeEnd` 0 → 1 with an absolute `beginTime` on one media clock (`cardStart + timing.start`), `fillMode
  .backwards`. Wipes use a `CAGradientLayer` mask whose `locations` animate. All declared up front: no per-frame code.
- **Rushing a beat.** When the next cue arrives early, the running beat's container gets `speed = 2.5` with its
  `timeOffset` re-based to the current local time, so it finishes within about 0.4 s without restarting.
- **Erase.** A fresh mask with `strokeEnd` 1 → 0 per piece, last drawn first; words wipe right to left; fills fade.
  Layers are removed in the completion block.
- **Settle.** When a beat's last animation ends: masks removed, the beat container `shouldRasterize = true` at
  `rasterizationScale = backingScaleFactor`. Never rasterized while animating. No Core Image filters on any ancestor
  (they force local rasterization).
- **Budget.** At most 200 shape layers per screen, at most 40 animating at once, building a 12-node card's plan and
  layers under 12 ms on the main thread (measured with `os_signpost` intervals `ink.plan` and `ink.layers`), no
  dropped frames at 120 Hz with Instruments' Core Animation template on the dev Mac. Past 200 layers, settled cards
  rasterize first and marks older than the newest 8 are dropped.

## 7. Layout (`OrbKit/Layout/`)
### 7.1 Calm space
- **BusyGrid** (app, per frame, cached by frame id): the frame scaled to 1/8, grayscale, mean gradient magnitude per
  24 pt tile, normalised 0…1. About 3 ms for a 5K frame (vImage). OCR line boxes add 0.5 to their tiles (text is busy
  even when low-contrast). orb's own windows are not in the frame, so their tiles read calm: they are added as
  obstacles.
- **CalmSpace.find(size, grid, avoid, near) -> CGRect?** (pure): a summed-area table over tile busyness; every
  placement of the card's size on the tile grid costs mean busyness + 0.15 × (distance to `near` / screen diagonal);
  `avoid` (live marks, the companion, the pointer's 120 pt circle, the menu bar, the Dock) are forbidden. `near` is the
  focus annotation, else the pointer. If no placement under busyness 0.35 exists at scale 1, it tries scale 0.85 and
  0.7, then takes the least busy anyway: the paper is opaque, so the card is always legible; calm space only
  decides what it covers. (It was 0.96 until 2026-11-29; a dark page's text showed through.)
- Placements stay 24 pt inside the display's edges and 40 pt under its top, for the menu bar (`CalmSpace.inner`).
- The paper is placed with the title the moment `explain` arrives, at a size estimated from the beat count (3 beats:
  360 × 240 pt; each more beat + 60 pt on the long side), and grows or shrinks (0.3 s) when the spec is laid out.
  It grows around its centre but never past `CalmSpace.inner`: a card at an edge that grew used to leave the screen.
  The anchor stays where it was placed (the renderer redraws a card whose anchor moves); every layout of the card,
  the ink, the beat timing and a mark on one of its nodes, uses the same anchor and room, so they agree.
- `explain`'s `size`: `normal` (above), `large` (two thirds of the inner screen; the diagram may scale to 1.6) or
  `full` (all of it; up to 2.2), for when the person asks for a big or full-screen diagram.
  A large or full card keeps its paper (`keep`): it does not shrink to hug its diagram, and a row or column turns to
  the room's shape, the arrangement that draws largest winning (`fill`). 2026-11-30: a full card showed the whole
  screen while the diagram was written, then shrank to a 432 pt column of four steps.

### 7.2 Templates
`DiagramLayout.place(spec, measure, bounds) -> Placed` (pure). Node size = measured label (max width 160 pt, two lines)
+ 12 pt × 8 pt padding, detail line under it. Gaps: 28 pt between nodes, 44 pt between ranks.
| `layout` | Placement |
|---|---|
| `row` / `column` | in order; a row wraps to a second row past the card's width |
| `grid` | ⌈√n⌉ columns, row-major |
| `cycle` | on an ellipse fitted to the card, first node at the top, clockwise |
| `hub` | the node with the most edges in the centre, the rest on a ring |
| `tree` | ranks by longest path from the roots (cycles broken by DFS back-edge reversal), in rank order of first appearance, then 4 barycenter sweeps; left-to-right when the card is wider than tall |

Orientation follows the calm rect: a `row` in a tall rect becomes a `column`, a `tree` turns, before any shrinking.

### 7.3 Edges
Centre to centre, clipped to each node's border (rect, ellipse, diamond, drum) and stopped 6 pt short; arrowhead at the
target. Two edges between the same pair bend to opposite sides (0.15). An edge that would cross a third node bends
around it (bend raised in 0.1 steps to 0.5, else drawn straight and logged).

### 7.4 Labels and fit
- **Nudge.** An edge label sits at the edge's midpoint, 8 pt off along the normal. It and a mark's note try 16
  candidates (8 directions × 2 rings, vertical moves weighted 1.5×) and take the nearest that overlaps no node, no other
  label (middle 60 % of the text height counts) and stays inside the card (for notes: the screen, scored by busyness).
- **Fit.** The placed diagram is scaled to the paper's inner rect (padding 20 pt, title 36 pt) by at most 1.0 down
  to the scale where node labels hit 13 pt; past that, the paper grows into busier space. Never upscaled above 1.1.
- **Audit.** `Placed.problems` lists overlaps, clipped labels and edges through nodes. The gallery fails on any; the
  app logs them.

## 8. Speech pacing (`OrbKit/Pacing/`)
### 8.1 Where the words come from
The app already receives orb's spoken words: the worker publishes the realtime model's output transcription on
`lk.transcription` (LiveKit text streams), and `LiveKitTransport` turns them into `captions.orb`. LiveKit's agents
emit that transcription in step with the audio playout (inferred from the plugin's defaults; DE-10 measures the offset
on a live call and logs it). The worker forwards nothing new. `AppModel` feeds each new chunk to the Pacer.

### 8.2 The Pacer
`Pacer.reduce(state, event) -> (state, [reveal])`, pure, like `Canvas`. Events: `.cardReady(id, cues, natural)`,
`.orbWords(text)` (the turn's text so far), `.orbSpeaking`, `.orbStopped(at)`, `.youSpoke`, `.tick(now)`.
- **Matching.** Text is normalised (lowercase, punctuation out, digits to words). A cue is heard when its first two
  tokens (the whole cue if it has two or fewer) appear in order in the words after the last match, a token matching
  exactly or within edit distance 1 if it has five or more letters. Matching on the cue's start lets the pen begin
  as the phrase begins, not after it.
- **Beat 0** (title + first parts) reveals as soon as the spec is laid out, if orb is speaking.
- **Fallback.** If beat k is not heard by `reveal(k−1) + max(2.5 s, natural(k−1) + 1.0 s)` while orb speaks, it
  reveals anyway and the log says `fallback`. Gemini paraphrasing a cue costs at most that delay.
- **Early cue.** A cue heard while the previous beat is still drawing rushes the previous beat (section 6).
- **Barge-in.** `.youSpoke` holds further beats; started strokes finish. Held beats wait for cues in orb's next turn.
- **End of turn.** When orb stops with beats left, they reveal 0.6 s later in sequence at 1.5× speed: a half-drawn card
  is worse than a quick finish.
- **Late spec.** Beats whose cues were already heard before the spec arrived reveal at once in sequence at 1.5×.
- **Pace inside a beat.** Natural timings (section 5.5), scaled by 0.8…1.4 to fill the beat's expected window
  (cue words to the next cue at 2.6 words/s); spare time is a rest after the beat, not gaps inside it.
- **Marks** are not paced by cues: `mark` blocks until grounded and Gemini speaks after the answer, so a mark draws
  as soon as the companion lands (as today).

## 9. Producers
### 9.1 Voice tools (`orb_voice/screen_tools.py`)
| Tool | Arguments | Answer |
|---|---|---|
| `read_screen()` | — | unchanged |
| `mark(target, kind, style, note, to, to_kind)` | styles of section 4.2; `to` only for `connect` | as today |
| `explain(about, title, beats, layout)` | `about`: what to explain, one sentence. `title`: 1 to 4 words. `beats`: 2 to 6 phrases of 2 to 5 words, in the order orb will say them. `layout`: a hint or `"auto"` | `{"started": true, "id": "c1", "beats": n}`, as a silent result: Gemini speaks while it draws (voice-latency.md LAT-2) |
| `revise(id, change)` | a card id and the change in words | `{"started": true, "id": "c1"}` |
| `erase(id)` | an id, `"last"` or `"all"` | `{"erased": n}` |
| `undo()` | — | `{"undone": "…"}` |

`clear_marks` is removed (`erase("all")`). `SCREEN_RULES` in `orb_core/gemini.py` gains: to explain a flow, a
structure or a comparison, call `explain` first with the phrases you will say, then say them in that order and in
those words; never describe a part before you say its phrase; to fix a card, call `revise`, not `explain` again; use
`erase` and `undo` when the person asks. The tool docstrings and `SCREEN_RULES` are the only prompt text in the worker.

### 9.2 The app's side of `explain`
1. Decode the op, look up `sketch` availability (from `/v1/models`, read at the call's start). Unavailable → answer
   `{"error": "Explanations need a model key in the agent service."}`.
2. Place the paper (`CalmSpace`), add `Card(body: .pending)`, write the title, answer `started` (under 150 ms).
3. In the background, `AgentAPI.sketch(…)`: the frame as JPEG (1280 px, quality 70, the one `SightGrounder` makes),
   `about`, `title`, `beats`, `layout`, and `context`: the selected text and the front document's text around the
   pointer from `read_screen`, budgeted to 6 KB.
4. On the spec: validate again in Swift (same limits), lay out, `Canvas.revise`, `Pacer.cardReady`. On failure after
   12 s or an error: the paper erases and the log says why. Gemini is already talking, so nothing is said; the
   failure rate is logged per session for tuning.

`revise` sends the current spec and the change; the writer is told to keep the ids of unchanged parts.

### 9.3 Agent service: `POST /v1/sketch` (`orb_agent/sketch.py`)
In: `{image?, about, title, beats[], layout, context, previous?, change?}`; image ≤ 2 MB JPEG, `about` ≤ 300 chars,
2 to 6 beats, context ≤ 6 KB. Out: `{"spec": DiagramSpec, "ms", "provider", "model"}`.
Validation and repair (pydantic, then `repair()`): unknown edge ends dropped, duplicate ids renamed, counts and label
lengths clamped, missing parts joined to the last beat, `beats` padded or cut to the input count. Zero nodes after
repair → 422 with the reason. No retry: a second model call costs more than a slightly imperfect card.

### 9.4 Capabilities and adapters (`orb_agent/providers/`)
Core code names what a thing does; only adapter files name a vendor.
```python
class JsonModel(Protocol):            # providers/base.py
    name: str                         # "google:gemini-3.5-flash-lite", for logs
    async def ask(self, parts: list[Text | Jpeg], schema: dict, *, max_tokens: int, temperature: float) -> Any: ...
```
| File | Holds |
|---|---|
| `providers/base.py` | `JsonModel`, `Text`, `Jpeg`, `ProviderError` |
| `providers/google.py` | `google.genai`: `response_mime_type="application/json"`, `response_json_schema`, thinking off, `max_output_tokens` |
| `providers/anthropic.py` | `anthropic` SDK, imported inside the factory (optional dependency `orb-agent[anthropic]`): `output_config.format = json_schema`, schema adapted (`additionalProperties: false` everywhere, unsupported keywords moved into descriptions) |
| `providers/select.py` | `pick(capability)`: `ORB_LOCATE_PROVIDER`, `ORB_SKETCH_PROVIDER` = `auto` (default) \| `google` \| `anthropic`; `auto` takes the first of google, anthropic whose key is set. Models: `ORB_GROUND_MODEL` (kept), `ORB_SKETCH_MODEL` |
| `prompts.py` | every prompt the service sends: `LOCATE`, `CONFIRM`, `WRITE_DIAGRAM`, `REVISE_DIAGRAM` |
| `ground.py` | the locator, now on a `JsonModel` (`gemini_model()` becomes `locator(model)`) |
| `sketch.py` | the diagram writer and `/v1/sketch` |

`/v1/models` adds `{"locate": "google:…", "sketch": "google:…"}` (or null). OpenAI later is one more adapter file and
one more name in `select.py`. Default sketch model: `gemini-3.5-flash-lite` with thinking off; DE-6's latency harness
decides between it and `gemini-3.5-flash` on the real schema.

## 10. Testing
### 10.1 Swift, pure (`swift test`)
| Suite | Covers |
|---|---|
| `InkTests` | outlines closed, finite, area > 0; end widths under 40 % of the middle, the end ramp longer than the start; same seed same path, across processes (FNV); loops 1.03 to 1.09 turns and open; arrowhead angle and length; short segments unbowed; `upTo:` monotone |
| `MarkInkTests` | each style's plan: piece count, order, layer, brush; `connect` between two anchors; notes placed off the target |
| `ContrastTests` | hue kept, thresholds for strokes and words, greys, light and dark grounds |
| `LayoutTests` | each template with 2, 6, 12 nodes: no overlaps, inside bounds, labels ≥ 13 pt; orientation flip; edges avoid third nodes; label nudge; `problems` empty |
| `CalmSpaceTests` | synthetic grids: the calm corner wins, `avoid` respected, nearness breaks ties, fallback scales |
| `PacerTests` | exact and fuzzy cues, cue start matching, fallback timing, early cue rush, barge-in hold, end of turn, late spec |
| `CanvasReducerTests` (extended) | cards, one per display, erase ids / last / all, undo of each edit, revise diff (added, removed, moved, relabelled), lifetimes of marks vs cards |
| `CanvasContractTests`, `SceneContractTests` | `contracts/canvas-ops.json` v2 and `contracts/scene-examples.json` (valid and invalid, with reasons) decode and validate the same as in Python |

### 10.2 Python (`pytest`, fake providers, no network)
- `test_providers.py`: selection by env and keys; the Anthropic adapter's schema transform and request body against a
  fake client (no SDK needed); the Google adapter's config.
- `test_sketch.py`: answer shape; repair of every invalid example; 422 on empty; 503 with no provider; provider failure
  → 502 with the reason; limits on input.
- `test_ground.py`: unchanged behaviour on the new `JsonModel`.
- `test_screen_tools.py`: every tool's payload against the v2 fixture; failure sentences.
- `scripts/sketch_latency.py`: 20 real calls per configured provider with the real schema and a fixture frame; prints
  p50/p90 time to first token and total. Run by hand; numbers go into section 11.

### 10.3 Contract fixtures
`contracts/canvas-ops.json` (v2 ops and answers), `contracts/scene.schema.json` (the writer's schema, the one Python
sends to providers), `contracts/scene-examples.json` (`valid[]`, `invalid[{spec, why}]`). Both languages run them.

### 10.4 The drawing gallery (the lever)
`swift run orb-gallery --out build/gallery [--background shot.png]`, an executable target on OrbKit + OrbUI. It
renders with the real `InkLayers` (frozen at a time, `CALayer.render(in:)`; since `render(in:)` ignores masks, a
partly revealed piece uses `Stroke.outline(upTo:)` instead) into PNGs:
- `marks.png`: every style on three grounds (a light document, a dark editor, a photo; synthetic, or `--background`).
- `cards.png`: every template with 3, 6 and 12 nodes, all tones and shapes.
- `film.png`: one card at 25, 50, 75, 100 % of each beat; `timeline.json`: each piece's start and duration.
- `fonts.png`: Kalam and Caveat at 13, 15, 18, 24 pt and 22 bold, Devanagari, step numbers and digits, a wrapped note,
  on the three grounds; and one note frozen at five points of its wipe.
- `seeds.png`: one mark with 12 seeds, to judge variety.
It exits non-zero when any layout audit has problems, so it doubles as a check. Each ticket that touches ink attaches
the gallery to its PR. `ORB_DRAW_DEMO=1` on the app replays the gallery's scenes on the real screen with a scripted
transcript, so animation and pacing are seen live without a voice call.

### 10.5 Live (the user, by voice)
Every mark style on a paper in Preview and on a dark editor; "explain how X works" three times on different screens;
"put a CDN before the cache" (revise); "undo"; "erase that"; interrupting mid-card. The logs (section 12) carry the
timings.

## 11. Latency budget
| Step | Budget | Note |
|---|---|---|
| `explain` tool → paper and title on screen | ≤ 150 ms | RPC + calm space (≤ 5 ms) + paper |
| JPEG of the frame | ≤ 60 ms | reused from grounding when fresh |
| writer call | ≤ 2.5 s p50, 4 s p90 | measured below; `gemini-3.5-flash` meets it |
| validate + layout + plan + layers | ≤ 25 ms | signposts `sketch.layout`, `ink.plan`, `ink.layers` |
| first card stroke after the tool call | ≤ 3 s p50 | orb is already saying beat 0's phrase |
| cue heard → pen down | ≤ 50 ms | Pacer on the main actor |
| `mark` | grounding budgets unchanged; ink ≤ 4 ms | |

**Measured (DE-6, `apps/agent/scripts/sketch_latency.py`, 2026-11-25, one run, whole call, no streaming, one 1280x800 JPEG
and a 3-beat "read path" request with the real `scene.schema.json`, calls in sequence):**
| Model | N | ok | p50 | p90 | min / max |
|---|---|---|---|---|---|
| `gemini-3.5-flash` (thinking budget 0) | 20 | 20, none repaired | 2169 ms | 2591 ms | 1806 / 3262 ms |
| `gemini-3.5-flash-lite` (thinking minimal, after the adapter fix) | 12 | 12, none repaired | 2081 ms | 3112 ms | 1692 / 4256 ms |

The first flash-lite run failed: the model rejects `thinking_budget=0` with an opaque 400. The adapter now retries a 400
with `thinking_level="MINIMAL"`, and the second run above is after that fix. Both models meet the budget at about the
same p50; flash-lite stays the default (cheaper, more headroom per key). The harness reports total time only: the
adapter does not stream, so there is no time to first token.

## 12. Logging and the telemetry seam
`Telemetry` (OrbKit, one struct): `event(_ name: StaticString, _ fields: [String: LogValue])` and
`interval(_ name:, body)`, backed by `os.Logger` (subsystem `ai.anvesx.orb`, category `draw`) and `os_signpost`. Words
are `.private` unless `ORB_LOG_TEXT=1`; ids, counts, ms and scores are public. Every draw path goes through it, so a
later Sentry or Datadog sink is one conformer behind the same calls; none is built. Python keeps `logging` with
`extra=` (decision 0017's OpenTelemetry path).

| Event | Fields |
|---|---|
| `draw.op` | op, opId, style or layout, beats |
| `draw.mark` | id, style, by, rects, ms ground, ms ink, luma, ink colour |
| `draw.card.placed` | id, display, rect, busyness, scale, fallback |
| `draw.sketch` | id, ms, provider, model, nodes, edges, repaired, error |
| `draw.layout` | id, template, orientation, scale, min font, problems |
| `draw.beat` | id, k, how (cue / fallback / end / late), ms since card, cue offset ms |
| `draw.erase`, `draw.undo`, `draw.revise` | ids, parts added / removed / moved |
| `draw.budget` | layers, animating, ms plan, ms layers (signposts) |

`log stream --level debug --predicate 'subsystem == "ai.anvesx.orb" AND category == "draw"'`. The agent service logs
`sketch` with the same id, so one card is traceable across both.

## 13. Failure modes
| Failure | What happens |
|---|---|
| no model key for sketch | `explain` answers an error at once; Gemini says so |
| writer slow (> 4 s) | paper and title stay; heard cues queue; beats catch up at 1.5× |
| writer fails or 12 s pass | paper erases; `draw.sketch error`; nothing is said |
| invalid spec | repaired (section 9.3); empty → 422 → as above |
| cue paraphrased | fallback timer, ≤ 2.5 s late |
| you interrupt | no new beats; started strokes finish; the card stays |
| no calm space | least-busy placement; the paper keeps it legible |
| `connect` target not found | `{"found": false, "why": …}` names which end |
| revise renames every id | correct but heavy (erase all, redraw); `draw.revise` logs the churn |
| layer budget exceeded | settled beats rasterize; oldest marks dropped; `draw.budget` |
| a second display | the card goes on the display of the frame (under the pointer) |

## 14. Code
| Where | What |
|---|---|
| `OrbKit/Ink/` (new) | `Seeds`, `Centreline`, `Stroke`, `Brush`, `InkPlan`, `MarkInk`, `CardInk`, `Text`, `Fonts`, `Contrast` |
| `OrbKit/Scene/` (new) | `Card`, `Beat`, `DiagramSpec` (+ validation) |
| `OrbKit/Layout/` (new) | `BusyGrid` (value), `CalmSpace`, `DiagramLayout`, `Labels` |
| `OrbKit/Pacing/` (new) | `Pacer`, `CueMatch` |
| `OrbKit/Canvas/` | `Canvas` (cards, erase, undo, revise, reveal), `CanvasOp` v2; `Rough.swift` deleted |
| `OrbKit/Agent/` | `AgentAPI.sketch` |
| `OrbKit/Support/Telemetry.swift` (new) | the logging seam |
| `OrbUI/Ink/InkLayers.swift` (new) | plan + timings → layers; live and frozen |
| `OrbApp/` | `CanvasRenderer` on `InkLayers` (`RoughMarkLayer` deleted), `ScreenFrame.busyGrid()` and `.luma(ring:)`, card flow in `MacScreen`, demo mode |
| `OrbGallery/` (new target) | the gallery |
| `apps/mac/Resources/Fonts/` | `Kalam/` and `Caveat/`, each with its `OFL.txt`; `scripts/build_app.sh` copies them |
| `orb_agent/providers/`, `prompts.py`, `sketch.py`, `ground.py`, `server.py` | section 9.3, 9.4 |
| `orb_voice/screen_tools.py`, `orb_core/gemini.py` | tools v2, `SCREEN_RULES` |
| `contracts/` | `canvas-ops.json` v2, `scene.schema.json`, `scene-examples.json` |

## 15. Tickets
Each ticket ends in a check that can be rerun. Tickets marked ∥ run in parallel, at most two at a time, on disjoint
files. TDD: each ticket writes its failing tests first.

| # | Ticket | Files | Done when | Needs |
|---|---|---|---|---|
| DE-0 | This doc, decision 0023 | `docs/` | reviewed and committed | — |
| DE-1 | **Ink geometry**: `Seeds` (FNV), `Centreline` (line, loop, box, arrow, check, cross, dashes), `Stroke` (width profile, outline, fans, caps, midpoint smoothing, `upTo:`), `Brush`, `InkPlan`, `MarkInk` for today's four marks | `OrbKit/Ink/*`, `Tests/InkTests`, `MarkInkTests` | `swift test` green | DE-0 |
| DE-2 | **InkLayers + gallery**: live and frozen layer trees, pen mask reveal, glow via `shadowPath`, settle and rasterize; `OrbGallery` target with `marks.png`, `seeds.png`, `film.png`, `timeline.json` | `OrbUI/Ink/`, `Sources/OrbGallery/`, `Package.swift` | `swift run orb-gallery` writes the PNGs; images attached to the PR and looked at | DE-1 |
| DE-3 | **Handwriting**: Kalam + Caveat files and licences, `Fonts.register`, `Text` (measure, glyph outlines, jitter, wipe), `fonts.png`; choose the font | `OrbKit/Ink/Text.swift`, `Fonts.swift`, `apps/mac/Resources/Fonts/`, gallery page, `build_app.sh` | `TextTests` green; `fonts.png` reviewed; choice recorded in section 5.4 | DE-2 |
| DE-4 ∥ | **Wire v2 + voice tools**: `canvas-ops.json` v2, tools `mark` (new styles, `to`), `explain`, `revise`, `erase`, `undo`; `clear_marks` removed; `SCREEN_RULES` | `contracts/canvas-ops.json`, `orb_voice/screen_tools.py`, `orb_core/gemini.py`, their tests | `pytest apps/voice-agent` green | DE-0 (runs with DE-1) |
| DE-5 ∥ | **Providers + prompts**: `JsonModel`, Google adapter, `select.py`, `prompts.py`; `ground.py` moved onto it (no behaviour change); `/v1/models` lists capabilities | `orb_agent/providers/`, `prompts.py`, `ground.py`, `server.py`, tests | `pytest apps/agent` green, `test_ground.py` unchanged and passing | DE-0 (runs with DE-2) |
| DE-6 ∥ | **Scene contract + `/v1/sketch`**: `scene.schema.json`, `scene-examples.json`, pydantic and Swift `DiagramSpec` with validation, `repair()`, the endpoint, `sketch_latency.py` | `contracts/scene*`, `orb_agent/sketch.py`, `OrbKit/Scene/DiagramSpec.swift`, `SceneContractTests`, `test_sketch.py` | both contract suites green; latency harness run once, numbers in section 11 | DE-5 (runs with DE-3) |
| DE-7 | **Marks v2 in the app**: `CanvasOp` v2, the `Mark` vocabulary in `MarkInk`, `connect` grounding of `to`, notes in ink, `Contrast` + `luma(ring:)`, `CanvasRenderer` on `InkLayers`; delete `Rough`, `RoughMarkLayer`; `Telemetry` | `OrbKit/Canvas/CanvasOp.swift`, `OrbKit/Ink/MarkInk.swift`, `Contrast.swift`, `OrbKit/Support/`, `OrbApp/CanvasRenderer.swift`, `MacScreen.swift` | tests green; `marks.png` shows all 11 styles on 3 grounds; app builds; `ORB_DRAW_DEMO=1` draws them on screen | DE-3, DE-4 |
| DE-10 ∥ | **Pacer**: `CueMatch`, `Pacer` reducer, wired to `captions.orb` in `AppModel`; logs the cue offset | `OrbKit/Pacing/`, `PacerTests`, `AppModel.swift` (pacer feed only) | `PacerTests` green | DE-0 (runs with DE-7) |
| DE-8 ∥ | **Scene in the canvas**: `Card`, `Beat`, reducer events erase / undo / revise / reveal, history, card lifetimes | `OrbKit/Scene/Card.swift`, `OrbKit/Canvas/Canvas.swift`, `CanvasReducerTests` | reducer tests green | DE-6, DE-7 |
| DE-9 ∥ | **Layout**: `BusyGrid` value, `CalmSpace`, templates, edges, label nudge, fit, audit; `CardInk`; `cards.png` | `OrbKit/Layout/`, `OrbKit/Ink/CardInk.swift`, `LayoutTests`, `CalmSpaceTests`, gallery page | tests green; `orb-gallery` exits 0 with every template at 3, 6, 12 nodes | DE-3, DE-6 (runs with DE-8) |
| DE-11 | **Cards live**: `AgentAPI.sketch`, `busyGrid()` from frames, the explain / revise / erase / undo flow, paper first, beat containers, rush, erase backwards, settle; card parts as a grounding source (so "circle the cache" finds the card's node); demo mode with a scripted transcript | `OrbApp/*`, `OrbKit/Agent/`, `OrbKit/Screen/Grounding.swift` | app builds; demo mode draws a 3-beat card paced to the script; `draw.*` logs present | DE-8, DE-9, DE-10 |
| DE-12 ∥ | **Anthropic adapter** (optional, when an `ANTHROPIC_API_KEY` exists): adapter, optional dependency, fake-client tests; one latency harness run when a key exists | `orb_agent/providers/anthropic.py`, `pyproject.toml`, tests | tests green without the SDK installed; `auto` still picks Google when only Google's key is set | DE-6 (runs with DE-11) |
| DE-13 | **Live test, docs, PR to staging**: the user's voice tests (section 10.5), timings into this doc, LLD and screen-canvas.md updated | docs | PR merged into `staging` | DE-11 |

**Waves** (at most two at once): DE-1 ∥ DE-4 → DE-2 ∥ DE-5 → DE-3 ∥ DE-6 → DE-7 ∥ DE-10 → DE-8 ∥ DE-9 →
DE-11 ∥ DE-12 → DE-13. Ink and the gallery land in the first three waves, so every later ticket is judged by eye.

**Later, not ticketed:** a small layered layout for arbitrary DAGs, the 3D card body, the OpenAI adapter, telemetry
sinks, anchors that follow scrolling.

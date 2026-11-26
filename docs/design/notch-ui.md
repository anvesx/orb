# The notch: orb's one surface

Status: in progress (2026-11-26). Tickets UI-0 to UI-7.

## 1. What changes

Today orb has three surfaces:
- a capsule that always hangs under the notch;
- a panel that drops from that capsule;
- a standard macOS settings window.

After this change there is one surface: **the notch itself**. It grows with what you need and shrinks back into the
hardware notch when you don't.

| State | When | Size | What it shows |
|---|---|---|---|
| **closed** | no call, pointer away | exactly the notch (invisible: pure black on black) | nothing |
| **live** | a call is on, pointer away | notch + two wings (≈ 300 × notch height) | left wing: the orb in its state colour; right wing: the level bars or the state word |
| **peek** | pointer touches the notch (dwell 120 ms) | 520 × 196 | the orb, its state line, the last words, what orb can use, hold-to-talk, ⚙ |
| **settings** | click ⚙ in peek, or "Settings…" in the menu bar | 720 × 460 | a sidebar of 4 sections and the chosen section |

How it closes:
- **peek** closes 400 ms after the pointer leaves;
- **settings** stays open until you click outside it or press Esc;
- **both** fall back to live or closed.

A Mac without a notch (or an external display) gets a 200 × 6 pt invisible hover strip at the top centre, and the
same shapes grow from the top edge.

## 2. First principles: what orb looks like, and why

The reference app is a good layout, so we keep its **notch geometry and the open/peek/settings flow**. We change the
look, because the look is what makes a product its own.

1. **One light source.** orb is a sphere of light. The whole UI is graphite and ink, with a single coloured thing in
   view at a time: the accent. Nothing else carries colour.
   - Not used: no coloured icon tiles, no dotted background, no gradients on controls.
   - The selected item is marked by a small glowing accent dot, the orb motif, next to brighter ink.
2. **Hairlines, not boxes.** Groups are separated by 0.5 pt lines and spacing, not filled cards. Fewer rectangles
   make a calmer surface.
3. **The notch is part of the hardware.** Its top edge is flush with the screen, its top corners flare outward in
   concave "shoulders", and it is pure black (#000). So in the closed state it looks like the notch itself.
4. **Motion has weight, not bounce.** The notch opens on one critically-damped spring. Content fades up 6 pt behind it.
   Nothing wobbles.
5. **Words over chrome.** Section titles are plain words, help is one short line, and there are no badges.

## 3. Tokens (`OrbUI/Design/Tokens.swift`)

Every colour, size and curve is defined in one file. Views use tokens only, never literals.

**Colour**

| Token | Value | Use |
|---|---|---|
| `notch` | #000000 | the notch body (must match the hardware) |
| `raised` | white 5% on notch | a hovered row, a selected tile |
| `well` | white 3% | text fields and the preview well |
| `hairline` | white 9% | separators and outlines |
| `ink` | #F4F3EF | primary text |
| `ink2` | white 62% | secondary text |
| `ink3` | white 38% | captions, disabled |
| `accent` | the chosen accent | the one coloured thing |
| `listen` / `think` / `speak` | #2DD4BF / #8B7CF6 / accent | the orb's states (speaking is the accent) |
| `alert` | #FF4D5E | errors only |

**Accents (UI-6):** the cursor colour, the companion, the ink of the marks and diagrams, and the "speaking" state.

| Name | Hex | Feel |
|---|---|---|
| Ember (default) | #FF7A59 | warm coral, today's ink |
| Tide | #4C8DFF | calm blue |
| Saffron | #FFB547 | marker yellow |
| Moss | #3DDC97 | fresh green |

**Type:** SF Pro, plus SF Pro Rounded for the wordmark and the state line.

| Token | Size / weight | Use |
|---|---|---|
| `title` | 17 / semibold | a section title |
| `body` | 13 / regular | rows |
| `bodyStrong` | 13 / medium | row labels |
| `caption` | 11.5 / regular | one-line help |
| `overline` | 10.5 / semibold, +0.6 tracking, uppercase | sidebar groups |
| `state` | 13 / medium rounded | the state line |
| `words` | 15 / regular | captions in peek |

**Space:** 4, 8, 12, 16, 20, 24, 32.

**Radius:**

| Element | Radius |
|---|---|
| notch bottom corners, closed | 10 |
| notch bottom corners, peek | 22 |
| notch bottom corners, settings | 26 |
| notch shoulders | 8 |
| tile | 14 |
| control | 9 |
| capsule | full |

**Motion:**

| Token | Animation |
|---|---|
| `open` | spring(response 0.42, damping 0.86) |
| `hover` | easeOut 0.16 |
| `content` | easeOut 0.22 + 6 pt rise, delay 0.06 |

## 4. Settings (all of today's settings, moved into the notch)

| Section | Rows |
|---|---|
| **General** | Hold to talk (shortcut recorder) · Double-tap ⌥ hands-free · Keep the call up after the last word (1–15 min) · Agent service URL + status |
| **Voice** | Model (the voice models the service offers) · Voices: a grid of tiles with name, tone, gender and ▶ sample · Filter: All / Female / Male · orb personas · Google Search · "Applies from your next call" |
| **Screen** | Let orb see my screen during a call · the permission state with "Allow in System Settings" when it is missing |
| **Cursor** | Colour: 4 swatches, each drawn as the companion orb in that accent · Show orb beside the pointer during a call · Show the latest words in a bubble |

The Inspector stays a window: it is a developer tool, not a setting.

## 5. Voices, provider-neutral (UI-5)

The app never names a provider. The agent service answers:
- `GET /v1/voices` → `{"provider": "gemini", "default": "Puck", "voices": [{"id", "name", "tone", "gender", "sample": "/v1/voices/<id>/sample"}]}`
- `GET /v1/voices/{id}/sample` → `audio/wav`: one short sentence spoken by that voice, made the first time with the
  provider's speech model and cached under `data/voice-samples/`.

`orb_agent/voices.py` holds a `VoiceCatalog` protocol with one adapter per provider. The Gemini adapter has the 30
voices with Google's tone and gender (Firebase Live API table), and makes samples with Gemini's TTS model. A future
TTS (the cascaded voice core) is one more adapter, and the app does not change.

The choice is saved as `voice` (provider-neutral) and sent in the session config as today.

## 6. Tickets

| # | Ticket | Done when |
|---|---|---|
| UI-0 | This doc | committed |
| UI-1 | Tokens.swift; Theme becomes a thin alias, then removed as views move over | builds |
| UI-2 | NotchShape (shoulders, corners as animatable data), NotchGeometry (the notch rect from `auxiliaryTopLeftArea` / `auxiliaryTopRightArea`, else a strip), NotchWindow: closed / live / peek / settings, hover dwell, leave delay, click outside, Esc | unit tests for the geometry and the state machine; gallery renders |
| UI-3 | Peek: today's panel content redesigned (orb, state, words, senses, talk, ⚙) | gallery render |
| UI-4 | Settings in the notch: sidebar + the 4 sections; the settings window and its menu item open the notch instead | gallery render of each section |
| UI-5 | `/v1/voices` + samples (agent service, TDD); the app's voice grid with ▶ and filter | agent tests; Swift tests for the catalog client |
| UI-6 | `Settings.accent` drives the companion, the ink and the speaking state | Swift test: the ink palette follows the accent |
| UI-7 | Gallery sheet `notch.png`: every state and section at 2× | the person reviews it before the live test |

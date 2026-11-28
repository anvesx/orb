"""The voice core's call (docs/design/voice-core.md): what joins the ears, the brain, the mouth and the person's app.

`ScriptAgent` runs the script parser on the brain's stream: the mouth gets the speech, the app gets the drawings,
each with the id of the speech it belongs to. The app shows a drawing only once that speech plays (`play`) and drops
the ones a barge-in cut (`cut`), so a reply that LiveKit generated early and threw away never draws.
"""
from __future__ import annotations

import asyncio
import json
import logging
from typing import AsyncIterable, AsyncIterator, Callable

import numpy as np
from livekit import rtc
from livekit.agents import Agent, llm, utils
from livekit.agents.utils import images
from livekit.agents.voice.agent_activity import _SpeechHandleContextVar

from orb_voice.script import Script

log = logging.getLogger("orb.voice")
SCREEN_BUDGET = 6000

BASE_RULES = """
You are heard, not read: write only what should be said aloud, in plain sentences. No markdown, lists, emoji or
symbols. Start every reply with one short sentence.
Lines that start with "[orb]" come from orb, not from the person: use them, never read them out.
<screen> holds what is on the person's screen right now: the front app and window, what they selected, the open
document and the screen's text. "This", "here" and "that" mean what is there."""

DRAW_RULES = """
You can draw on the person's screen while you talk. Put a tag at the start of the sentence it belongs to: it draws
while you say that sentence. Tags are never spoken. Most replies need no drawing; draw when it helps them see.
- Point at what is on the screen: <mark id="m1" kind="text" style="underline" target="words copied exactly from the
  screen"/>. kind "text" for words, "ui" for a button, menu or field, "visual" for a picture (target: a short
  description). style: underline, box, marker, circle, strike (wrong or old), arrow, check, cross, number (note="1"),
  frame (an area), spotlight (dim the rest), or connect with to="the second thing" to tie two things together.
  note="a word or two" writes a label beside it.
- Explain a flow, a structure or a comparison with a small diagram. First say one short sentence, then:
  <explain id="c1" title="1 to 4 words" layout="row">
  id: Label | a few words of detail
  from -> to: label
  </explain>
  2 to 8 nodes, ids in lowercase; layout is row, column, grid, cycle, hub or tree. Then reveal it as you explain it:
  <beat show="id, from>to"/> at the start of the sentence that talks about those parts. Every part in one beat.
- <revise id="c1">the change in words</revise> changes a diagram; <erase id="m1"/> removes a drawing (id="all" for
  everything); <undo/> takes back the last change.
Number your ids m1, m2, … and c1, c2, … for the whole call. When an [orb] line says a drawing did not work, tell the
person in a few words and do not try again."""


def rules(screen: bool) -> str:
    return BASE_RULES + (DRAW_RULES if screen else "")


def screen_text(answer: str) -> str | None:
    """The app's screen reading (mac-screen.md section 4) as the brain's <screen> text, cut to SCREEN_BUDGET."""
    try:
        r = json.loads(answer)
    except ValueError:
        return None
    if not isinstance(r, dict) or "error" in r:
        return None
    parts = []
    if r.get("app") or r.get("window"):
        parts.append(f"Front app: {r.get('app') or '?'}, window: {r.get('window') or '?'}")
    if r.get("selection"):
        parts.append(f"Selected: {r['selection']}")
    if doc := r.get("document"):
        cut = ", cut" if doc.get("cut") else ""
        parts.append(f"Open document {doc.get('name', '')} ({doc.get('kind', '')}{cut}):\n{doc.get('text', '')}")
    if r.get("screen_text"):
        parts.append(f"On the screen:\n{r['screen_text']}")
    if r.get("note"):
        parts.append(f"Missing: {r['note']}")
    text = "\n".join(parts)
    return text[:SCREEN_BUDGET] if text else None


async def scripted(stream: AsyncIterable, script: Script, sink: Callable[[dict], None],
                   count: Callable[[int, int], None]) -> AsyncIterator[str | llm.ChatChunk]:
    """The brain's stream with the tags taken out: speech text for the mouth, other chunks (usage) unchanged; each op
    goes to `sink` as soon as it is parsed."""
    made = 0
    async for chunk in stream:
        text = chunk if isinstance(chunk, str) else (chunk.delta.content if chunk.delta else None)
        if text is None:
            yield chunk
            continue
        said, ops = script.feed(text)
        for op in ops:
            sink(op)
        made += len(ops)
        if said:
            yield said
    said, ops = script.end()
    for op in ops:
        sink(op)
    if said:
        yield said
    count(made + len(ops), len(script.dropped))
    if script.dropped:
        log.info("drawings dropped", extra={"reply": script.reply, "why": "; ".join(script.dropped)})


class ScreenView:
    """What the brain sees: the newest frame of the app's screen track (1 frame a second, the one Gemini Live gets),
    kept as it arrives. `changed()` gives it as a JPEG only when the screen looks different from the last one given,
    so a tab switch reaches the brain within a second and an unchanged screen is not sent again (it stays in the
    brain's history)."""

    WIDTH = 1024
    THRESHOLD = 6.0  # mean grey-level change of a 32 x 18 thumbnail, out of 255

    def __init__(self):
        self.frame: rtc.VideoFrame | None = None
        self._seen: np.ndarray | None = None
        self._readers: set[asyncio.Task] = set()

    def watch(self, room: rtc.Room) -> None:
        def subscribed(track, _publication, participant) -> None:
            if track.kind == rtc.TrackKind.KIND_VIDEO and participant.kind != rtc.ParticipantKind.PARTICIPANT_KIND_AGENT:
                task = asyncio.create_task(self._read(track))
                self._readers.add(task)
                task.add_done_callback(self._readers.discard)

        room.on("track_subscribed", subscribed)
        for p in room.remote_participants.values():
            for pub in p.track_publications.values():
                if pub.track is not None:
                    subscribed(pub.track, pub, p)

    async def _read(self, track) -> None:
        async for ev in rtc.VideoStream(track):
            self.frame = ev.frame

    async def changed(self) -> bytes | None:
        frame = self.frame
        if frame is None:
            return None
        return await asyncio.get_running_loop().run_in_executor(None, self._jpeg_if_new, frame)

    def _jpeg_if_new(self, frame: rtc.VideoFrame) -> bytes | None:
        rgba = frame if frame.type == rtc.VideoBufferType.RGBA else frame.convert(rtc.VideoBufferType.RGBA)
        pixels = np.frombuffer(rgba.data, dtype=np.uint8).reshape(rgba.height, rgba.width, 4)
        ys = np.linspace(0, rgba.height - 1, 18).astype(int)
        xs = np.linspace(0, rgba.width - 1, 32).astype(int)
        thumb = pixels[np.ix_(ys, xs)][..., :3].mean(axis=2)
        if self._seen is not None and float(np.abs(thumb - self._seen).mean()) < self.THRESHOLD:
            return None
        self._seen = thumb
        size = images.ResizeOptions(width=self.WIDTH, height=round(self.WIDTH * frame.height / frame.width),
                                    strategy="scale_aspect_fit")
        return images.encode(frame, images.EncodeOptions(format="JPEG", quality=70, resize_options=size))

    async def aclose(self) -> None:
        for t in list(self._readers):
            t.cancel()


TURN = "orb.turn"
FINAL_WAIT = 1.5  # s: the longest wait for the final words after the person let go of the key


def turn_signal(session, detector, payload: str) -> None:
    """Who ends the person's turn, as the app says (CallMachine.TurnSignal): while the key is held the person does, so
    the end-of-turn model is off and the release ends the turn at once; hands-free gives the turn back to the model."""
    try:
        turn = json.loads(payload).get("turn")
    except (ValueError, AttributeError):
        return
    if turn == "hold":
        session.update_options(turn_detection="manual")
    elif turn == "free":
        session.update_options(turn_detection=detector)
    elif turn == "end":
        session.commit_user_turn(transcript_timeout=FINAL_WAIT)
    else:
        return
    log.info("turn signal", extra={"turn": turn})


class ScriptAgent(Agent):
    def __init__(self, instructions: str, sink: Callable[[dict], None], count: Callable[[int, int], None]):
        super().__init__(instructions=instructions)
        self.ids: set[str] = set()
        self._sink, self._count = sink, count

    async def llm_node(self, chat_ctx, tools, model_settings):
        # the reply's speech: a preemptive reply that LiveKit throws away has its own id, which never plays
        handle = _SpeechHandleContextVar.get(None)
        script = Script(handle.id if handle else utils.shortuuid("speech_"), self.ids)
        async for x in scripted(Agent.default.llm_node(self, chat_ctx, tools, model_settings), script, self._sink,
                                self._count):
            yield x

"""The screen tools of a Gemini Live call (docs/design/screen-canvas.md): Gemini reads the person's screen and marks it.

The worker never touches the screen: each tool is an RPC to the person's app in the room, which reads the screen
(OCR, Accessibility) or finds the target and draws on it, and answers JSON. A failure becomes a short sentence that Gemini
can say, never an exception that would end its turn.
"""
from __future__ import annotations

import json
import logging
import time
import uuid
from typing import Literal

from livekit import rtc
from livekit.agents import function_tool

log = logging.getLogger("orb.voice")

READ = "orb.screen.read"
CANVAS = "orb.canvas"
Kind = Literal["text", "ui", "visual"]
Style = Literal["underline", "box", "marker", "circle", "strike", "arrow", "connect", "number", "check", "cross",
                "frame", "spotlight"]
Layout = Literal["auto", "row", "column", "grid", "cycle", "hub", "tree"]
MAX_BEATS = 6
TIMEOUT = 9.0  # the app's own budgets end first (sight 6 s); this only catches an app that is gone
NOT_SHARED = "The person's screen is not shared in this call: no orb app is in the room."


class ScreenTools:
    def __init__(self, room: rtc.Room, sid: str, bench=None, log_text: bool = False):
        self.room, self.sid, self.bench, self.log_text = room, sid, bench, log_text

    def app(self) -> str | None:
        """The identity of the person's app: the one participant in the room that is not an agent."""
        for p in self.room.remote_participants.values():
            if p.kind != rtc.ParticipantKind.PARTICIPANT_KIND_AGENT:
                return p.identity
        return None

    async def call(self, method: str, payload: dict) -> str:
        identity = self.app()
        if identity is None:
            return json.dumps({"error": NOT_SHARED})
        t0 = time.perf_counter()
        try:
            out = await self.room.local_participant.perform_rpc(
                destination_identity=identity, method=method, payload=json.dumps(payload), response_timeout=TIMEOUT)
        except rtc.RpcError as e:
            log.warning("screen tool failed", extra={"session": self.sid, "method": method, "code": e.code,
                                                     "error": e.message})
            why = ("orb's app did not answer in time" if e.code == rtc.RpcError.ErrorCode.RESPONSE_TIMEOUT
                   else "this orb app can't do that yet" if e.code == rtc.RpcError.ErrorCode.UNSUPPORTED_METHOD
                   else "the screen's text was too long to send" if e.code == rtc.RpcError.ErrorCode.RESPONSE_PAYLOAD_TOO_LARGE
                   else e.message or "orb's app could not do it")
            return json.dumps({"error": why})
        ms = round((time.perf_counter() - t0) * 1000)
        log.info("screen tool", extra={"session": self.sid, "method": method, "ms": ms, "bytes": len(out),
                                       **({"payload": payload, "answer": out[:200]} if self.log_text else {})})
        if self.bench:
            self.bench.send("screen_tool", method=method, ms=ms)
        return out

    def tools(self) -> list:
        @function_tool(name="read_screen")
        async def read_screen() -> str:
            """Read the person's screen exactly: the front app and window, the text they selected, the text of the
            document open in the front app, and every line of text on the screen. Call it before you quote, explain or
            summarise words, numbers or code on the screen."""
            return await self.call(READ, {})

        @function_tool(name="mark")
        async def mark(target: str, kind: Kind, style: Style = "underline", note: str = "", to: str = "",
                       to_kind: Kind = "text") -> str:
            """Draw on the person's screen by hand, as a teacher would with a pen, while you talk about it. orb finds
            the target itself: never give coordinates.

            Args:
                target: for kind "text", the words copied exactly from read_screen (3 to 12 words of one passage);
                    otherwise a short description of the thing ("the blue robot", "the Export button").
                kind: "text" for words on the screen, "ui" for a button, menu, field or tab, "visual" for a picture,
                    an icon or a part of a figure.
                style: "underline" for a phrase, "box" for a number, a name or a short block, "marker" for a sentence
                    to read, "circle" for a thing or a picture, "strike" for words that are wrong or old, "arrow" for
                    "this one", "connect" for "this goes with that" (give `to`), "number" for step 1, 2, 3 (note is
                    the digit), "check" or "cross" for right or wrong, "frame" for an area such as a panel,
                    "spotlight" to dim everything but the target.
                note: a very short label written next to the mark, or empty.
                to: only for style "connect": the second thing, described like target.
                to_kind: the kind of `to`.
            """
            fields = {"target": target, "kind": kind, "style": style, "note": note}
            if style == "connect":
                if not to:
                    return json.dumps({"error": "A connect mark needs a second target in `to`."})
                fields |= {"to": to, "toKind": to_kind}
            return await self.call(CANVAS, canvas_op("mark", **fields))

        @function_tool(name="explain")
        async def explain(about: str, title: str, beats: list[str], layout: Layout = "auto") -> str:
            """Draw a small diagram on the person's screen while you explain a flow, a structure or a comparison. Call
            it first, then say the beats in order, in those words: each phrase you say draws its part.

            Args:
                about: what to explain, one sentence.
                title: 1 to 4 words.
                beats: 2 to 6 phrases of 2 to 5 words, in the order you will say them.
                layout: "row", "column", "grid", "cycle", "hub" or "tree" as a hint, or "auto".
            """
            if not 2 <= len(beats) <= MAX_BEATS:
                return json.dumps({"error": f"An explanation needs 2 to {MAX_BEATS} beats."})
            out = await self.call(CANVAS, canvas_op("explain", about=about, title=title, beats=beats, layout=layout))
            return with_say(out)

        @function_tool(name="revise")
        async def revise(id: str, change: str) -> str:
            """Change a diagram you already drew.

            Args:
                id: the diagram's id from explain.
                change: the change in words ("put a CDN before the cache").
            """
            return await self.call(CANVAS, canvas_op("revise", id=id, change=change))

        @function_tool(name="erase")
        async def erase(id: str) -> str:
            """Remove something you drew.

            Args:
                id: the id of a mark or diagram, "last" for the newest, or "all" for everything.
            """
            return await self.call(CANVAS, canvas_op("erase", id=id))

        @function_tool(name="undo")
        async def undo() -> str:
            """Undo the last change to what you drew."""
            return await self.call(CANVAS, canvas_op("undo"))

        return [read_screen, mark, explain, revise, erase, undo]


def with_say(answer: str) -> str:
    """A started explain also tells Gemini to speak the beats it gave."""
    try:
        out = json.loads(answer)
    except ValueError:
        return answer
    if isinstance(out, dict) and out.get("started"):
        out["say"] = "Say the beats in order, in those words."
        return json.dumps(out)
    return answer


def canvas_op(op: str, **fields) -> dict:
    """An op of the canvas wire format (contracts/canvas-ops.json); the id makes a retried call draw once."""
    return {"v": 2, "op": op, "opId": uuid.uuid4().hex[:8], **fields}

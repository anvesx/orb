"""The screen tools of a Gemini Live call (docs/design/screen-canvas.md): Gemini reads the person's screen and marks it.

The worker never touches the screen: each tool is an RPC to the person's app in the room, which reads the screen
(OCR, Accessibility) or finds the target and draws on it, and answers JSON. A failure becomes a short sentence that Gemini
can say, never an exception that would end its turn.

read_screen is the one tool the model waits for. The drawing tools answer at once with the drawing's id (the op's
id, which the app uses too) and the app draws while the model talks (docs/design/voice-latency.md, LAT-2). The canvas
ops reach the app one after another, in order; a failed one is handed to `on_failure`, which asks the model to say so.
"""
from __future__ import annotations

import asyncio
import json
import logging
import time
import uuid
from typing import Literal

from livekit import rtc
from livekit.agents import ToolResult, function_tool

log = logging.getLogger("orb.voice")

READ = "orb.screen.read"
CANVAS = "orb.canvas"
READ_TOOL = "read_screen"
Kind = Literal["text", "ui", "visual"]
Style = Literal["underline", "box", "marker", "circle", "strike", "arrow", "connect", "number", "check", "cross",
                "frame", "spotlight"]
Layout = Literal["auto", "row", "column", "grid", "cycle", "hub", "tree"]
Size = Literal["normal", "large", "full"]
MAX_BEATS = 6
TIMEOUT = 9.0  # the app's own budgets end first (sight 6 s); this only catches an app that is gone
NOT_SHARED = "The person's screen is not shared in this call: no orb app is in the room."


class ScreenTools:
    def __init__(self, room: rtc.Room, sid: str, bench=None, log_text: bool = False, clock=None):
        self.room, self.sid, self.bench, self.log_text, self.clock = room, sid, bench, log_text, clock
        self.on_failure = None  # (tool, answer) -> None
        self._last_draw: asyncio.Task | None = None
        self._drawing: set[asyncio.Task] = set()

    def app(self) -> str | None:
        """The identity of the person's app: the one participant in the room that is not an agent."""
        for p in self.room.remote_participants.values():
            if p.kind != rtc.ParticipantKind.PARTICIPANT_KIND_AGENT:
                return p.identity
        return None

    async def call(self, method: str, payload: dict, tool: str = READ_TOOL, timed: bool = True) -> str:
        identity = self.app()
        if identity is None:
            return json.dumps({"error": NOT_SHARED})
        started, t0 = time.time(), time.perf_counter()
        try:
            out = await self.room.local_participant.perform_rpc(
                destination_identity=identity, method=method, payload=json.dumps(payload), response_timeout=TIMEOUT)
        except rtc.RpcError as e:
            log.warning("screen tool failed", extra={"session": self.sid, "method": method, "tool": tool,
                                                     "code": e.code, "error": e.message})
            why = ("orb's app did not answer in time" if e.code == rtc.RpcError.ErrorCode.RESPONSE_TIMEOUT
                   else "this orb app can't do that yet" if e.code == rtc.RpcError.ErrorCode.UNSUPPORTED_METHOD
                   else "the screen's text was too long to send" if e.code == rtc.RpcError.ErrorCode.RESPONSE_PAYLOAD_TOO_LARGE
                   else e.message or "orb's app could not do it")
            out = json.dumps({"error": why})
            if self.clock and timed:
                self.clock.tool(tool, started, round((time.perf_counter() - t0) * 1000), False)
            return out
        ms = round((time.perf_counter() - t0) * 1000)
        ok = not failed(out)
        log.info("screen tool", extra={"session": self.sid, "method": method, "tool": tool, "ms": ms, "ok": ok,
                                       "op": payload.get("op"), "bytes": len(out),
                                       **({"payload": payload, "answer": out[:200]} if self.log_text else {})})
        if self.clock and timed:
            self.clock.tool(tool, started, ms, ok)
        if self.bench:
            self.bench.send("screen_tool", method=method, tool=tool, ms=ms, ok=ok)
        return out

    def draw(self, tool: str, op: dict, timed: bool = True) -> ToolResult:
        """Sends one canvas op after the ones before it ("erase last" means the newest drawing) and answers at once:
        LiveKit waits for a running tool before the model's next words can play."""
        prev = self._last_draw

        async def run() -> str:
            if prev is not None and not prev.done():
                await asyncio.wait([prev])
            out = await self.call(CANVAS, op, tool, timed)
            if failed(out):
                log.info("drawing failed: the model is told", extra={"session": self.sid, "tool": tool,
                                                                    "op_id": op["opId"]})
                if self.on_failure:
                    self.on_failure(tool, out)
            return out

        self._last_draw = task = asyncio.create_task(run())
        self._drawing.add(task)
        task.add_done_callback(self._drawing.discard)
        drawing = op["op"] in ("mark", "explain")
        answer = {"drawing": True, "id": op["opId"]} if drawing else {"sent": op["op"]}
        # An answer that wants no reply reaches Gemini as SILENT; a model that ended its turn on the call then waits
        # for good. While orb talks it goes on by itself, and a wanted reply would be a second one after it.
        talking = self.clock is not None and self.clock.orb_state == "speaking"
        return ToolResult(json.dumps(answer), reply_required=drawing and not talking)

    async def drain(self) -> None:
        """At hang-up: the drawings still on their way."""
        if self._drawing:
            await asyncio.wait(self._drawing, timeout=TIMEOUT)

    def tools(self) -> list:
        @function_tool(name=READ_TOOL)
        async def read_screen() -> str:
            """Read the person's screen exactly: the front app and window, the text they selected, the text of the
            document open in the front app, and every line of text on the screen. Call it before you quote, explain or
            summarise words, numbers or code on the screen."""
            return await self.call(READ, {}, READ_TOOL)

        @function_tool(name="mark")
        async def mark(target: str, kind: Kind, style: Style = "underline", note: str = "", to: str = "",
                       to_kind: Kind = "text") -> ToolResult | str:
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
            return self.draw("mark", canvas_op("mark", **fields))

        @function_tool(name="explain")
        async def explain(about: str, title: str, beats: list[str], layout: Layout = "auto",
                          size: Size = "normal") -> ToolResult | str:
            """Draw a diagram on the person's screen while you explain a flow, a structure or a comparison. Call
            it, then explain in your own natural sentences; each part draws when you say its phrase, so work the
            phrases in, in order.

            Args:
                about: what to explain, one sentence.
                title: 1 to 4 words.
                beats: 2 to 6 phrases of 2 to 5 words, in the order you will reach them.
                layout: "row", "column", "grid", "cycle", "hub" or "tree" as a hint, or "auto".
                size: "normal"; "large" when the person asks for a big or detailed diagram; "full" when they ask for
                    it to fill the screen.
            """
            if not 2 <= len(beats) <= MAX_BEATS:
                return json.dumps({"error": f"An explanation needs 2 to {MAX_BEATS} beats."})
            extra = {} if size == "normal" else {"size": size}
            return self.draw("explain", canvas_op("explain", about=about, title=title, beats=beats,
                                                        layout=layout, **extra))

        @function_tool(name="revise")
        async def revise(id: str, change: str) -> ToolResult:
            """Change a diagram you already drew.

            Args:
                id: the diagram's id from explain.
                change: the change in words ("put a CDN before the cache").
            """
            return self.draw("revise", canvas_op("revise", id=id, change=change))

        @function_tool(name="erase")
        async def erase(id: str) -> ToolResult:
            """Remove something you drew.

            Args:
                id: the id of a mark or diagram, "last" for the newest, or "all" for everything.
            """
            return self.draw("erase", canvas_op("erase", id=id))

        @function_tool(name="undo")
        async def undo() -> ToolResult:
            """Undo the last change to what you drew."""
            return self.draw("undo", canvas_op("undo"))

        return [read_screen, mark, explain, revise, erase, undo]


def failed(answer: str) -> bool:
    """Whether the app's answer says the op did not happen: the model should tell the person."""
    try:
        out = json.loads(answer)
    except ValueError:
        return True
    return not isinstance(out, dict) or "error" in out or out.get("found") is False


def canvas_op(op: str, **fields) -> dict:
    """An op of the canvas wire format (contracts/canvas-ops.json); the id makes a retried call draw once."""
    return {"v": 2, "op": op, "opId": uuid.uuid4().hex[:8], **fields}

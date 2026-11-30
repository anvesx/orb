"""The brain's script (docs/design/voice-core.md section 4): one text stream that holds what orb says and what it draws.

The brain writes plain sentences with a tag at the start of the sentence a drawing belongs to: <mark/>, <explain>,
<beat/>, <revise>, <erase/> and <undo/>. `Script` takes the stream in any chunks and gives back the speech without the
tags, and the canvas ops (contracts/canvas-ops.json), each with its reply and `atWord`, the number of words spoken in
the reply before it. A card goes once its beats are known (at the next card or the end of the reply), with the parts
each beat shows and the word each starts at (`beatWords`). Any other "<" is speech. A broken tag is dropped and noted
in `dropped`; speech goes on.
"""
from __future__ import annotations

import re
import uuid
from typing import get_args

from orb_voice.screen_tools import Kind, Layout, Style

TAGS = ("mark", "explain", "beat", "revise", "erase", "undo")
BODIES = ("explain", "revise")
HEAD_CAP = 512
BODY_CAP = 2048
SHAPES = ("box", "pill", "ellipse", "diamond", "drum", "note")
TONES = ("plain", "accent", "good", "warn")

_NAME = re.compile(r"<([a-z]*)")
_CLOSE = re.compile(r"</([a-z]*)(>?)")
_ATTR = re.compile(r"""([a-z_]+)\s*=\s*(?:"([^"]*)"|'([^']*)')""")
_ID = re.compile(r"[a-z0-9_]{1,12}")
_EDGE = re.compile(r"([a-z0-9_]{1,12})\s*->\s*([a-z0-9_]{1,12})\s*(?::\s*(.*))?")
_NODE = re.compile(r"([a-z0-9_]{1,12})\s*:\s*(.+)")
_STYLED = re.compile(r"(.*?)\s*\[\s*([a-z]+)\s*(?:,\s*([a-z]+)\s*)?\]")


def scan(text: str, quote: str | None = None) -> tuple[int, str | None]:
    """Where a tag's head ends: the first ">" outside a quoted value ("mango>apple" is an edge id), or -1, and the
    quote still open at the end of `text`, so a head that arrives in pieces is scanned the same way."""
    for i, c in enumerate(text):
        if quote:
            quote = None if c == quote else quote
        elif c in "\"'":
            quote = c
        elif c == ">":
            return i, None
    return -1, quote


def words(text: str) -> int:
    """Spoken words: whitespace-separated tokens with a letter or a digit. The app counts captions the same way."""
    return sum(1 for t in text.split() if re.search(r"[^\W_]", t))


def spec_line(line: str) -> bool:
    line = line.strip()
    return not line or bool(_EDGE.fullmatch(line) or _NODE.fullmatch(line))


def compact_spec(body: str, layout: str) -> dict:
    """The compact diagram syntax as a DiagramSpec (decision 0023): `id: Label [shape, tone] | detail` per node and
    `from -> to: label` per edge. The app validates and clamps it like any other spec."""
    nodes, edges, seen = [], [], set()
    for raw in body.splitlines():
        line = raw.strip()
        if m := _EDGE.fullmatch(line):
            edges.append({"from": m[1], "to": m[2], "label": (m[3] or "").strip()})
        elif m := _NODE.fullmatch(line):
            if m[1] in seen:
                continue
            seen.add(m[1])
            label, _, detail = m[2].partition("|")
            shape, tone = "box", "plain"
            if styled := _STYLED.fullmatch(label.strip()):
                label = styled[1]
                shape = styled[2] if styled[2] in SHAPES else shape
                tone = styled[3] if styled[3] in TONES else tone
            nodes.append({"id": m[1], "label": label.strip(), "shape": shape, "tone": tone, "detail": detail.strip()})
    if layout not in get_args(Layout) or layout == "auto":  # the app lays out only a named template
        layout = "row" if len(nodes) <= 4 else "grid"
    return {"layout": layout, "nodes": nodes, "edges": edges, "beats": []}


class Script:
    def __init__(self, reply: str, ids: set[str] | None = None):
        self.reply = reply
        self.ids = ids if ids is not None else set()  # every drawing id of the call, so a new one never reuses one
        self.dropped: list[str] = []
        self._card: dict | None = None  # the last explain: it goes once its beats are known
        self._buf = ""
        self._state = "text"  # text | head | body | skip
        self._quote: str | None = None  # the quote open in a skipped head
        self._open: tuple[str, dict] | None = None
        self._body = ""
        self._over = False
        self._spoken = ""
        self._after_tag = False

    def feed(self, chunk: str) -> tuple[str, list[dict]]:
        self._buf += chunk
        return self._run(final=False)

    def end(self) -> tuple[str, list[dict]]:
        said, ops = self._run(final=True)
        if self._card:
            ops.append(self._card)
            self._card = None
        return said, ops

    def _run(self, final: bool) -> tuple[str, list[dict]]:
        said, ops = [], []
        while getattr(self, f"_in_{self._state}")(final, said, ops):
            pass
        return "".join(said), ops

    def _say(self, text: str, said: list[str]) -> None:
        if not text:
            return
        if self._after_tag:  # a tag on its own line takes its line end with it
            self._after_tag = False
            if text.startswith("\r\n"):
                text = text[2:]
            elif text[0] == "\n":
                text = text[1:]
            elif not text[0].isspace() and self._spoken and not self._spoken[-1].isspace():
                text = " " + text
        self._spoken += text
        said.append(text)

    def _in_text(self, final, said, ops) -> bool:
        if self._after_tag and self._buf == "\r" and not final:
            return False  # its "\n" may be next
        i = self._buf.find("<")
        if i < 0:
            self._say(self._buf, said)
            self._buf = ""
            return False
        self._say(self._buf[:i], said)
        self._buf = self._buf[i:]
        if stray := _CLOSE.match(self._buf):  # a closing tag after its tag was already closed: not speech
            if stray[2] and stray[1] in TAGS:
                self._buf, self._after_tag = self._buf[stray.end():], True
                return True
            if stray.end() == len(self._buf) and not final and any(t.startswith(stray[1]) for t in TAGS):
                return False
        name = _NAME.match(self._buf)[1]
        if len(self._buf) == 1 + len(name):
            if not final and any(t.startswith(name) for t in TAGS):
                return False  # "<ma" may still be a tag
        elif name in TAGS and (self._buf[1 + len(name)].isspace() or self._buf[1 + len(name)] in "/>"):
            self._state = "head"
            return True
        self._say("<", said)
        self._buf = self._buf[1:]
        return bool(self._buf)

    def _in_head(self, final, said, ops) -> bool:
        j, quote = scan(self._buf)
        if j > HEAD_CAP or (j < 0 and len(self._buf) > HEAD_CAP):
            self._drop(f"a tag longer than {HEAD_CAP} characters")
            if j < 0:
                self._buf, self._quote, self._state = "", quote, "skip"
                return False
            self._buf, self._state, self._after_tag = self._buf[j + 1:], "text", True
            return True
        if j < 0:
            if final:
                self._drop("a tag still open at the end")
                self._buf = ""
            return False
        head, self._buf = self._buf[:j + 1], self._buf[j + 1:]
        name = _NAME.match(head)[1]
        attrs = {m[1]: m[2] if m[2] is not None else m[3] for m in _ATTR.finditer(head)}
        if name in BODIES and not head[:-1].rstrip().endswith("/"):
            self._open, self._body, self._over, self._state = (name, attrs), "", False, "body"
            return True
        self._make(name, attrs, None, ops)
        self._state, self._after_tag = "text", True
        return True

    def _in_skip(self, final, said, ops) -> bool:
        j, self._quote = scan(self._buf, self._quote)
        if j < 0:
            self._buf = ""
            return False
        self._buf, self._state, self._after_tag = self._buf[j + 1:], "text", True
        return True

    def _keep(self, text: str) -> None:
        """Adds to the open tag's body; past the cap the tag is lost but its text is still read to its end."""
        self._body += text
        if len(self._body) > BODY_CAP:
            self._over, self._body = True, self._body[:BODY_CAP]

    def _in_body(self, final, said, ops) -> bool:
        name, _ = self._open
        close = f"</{name}>"
        k = self._buf.find(close)
        if name == "explain":
            lines = (self._buf[:k] if k >= 0 else self._buf).split("\n")
            whole = lines if k >= 0 else lines[:-1]  # a line cut by the chunk may still grow
            # a line that long is not a node, whether or not its end has arrived
            prose = next((n for n, line in enumerate(whole) if not spec_line(line) or len(line) > BODY_CAP), None)
            if prose is None and k < 0 and len(lines[-1]) > BODY_CAP:
                prose = len(whole)
            if prose is not None:  # the closing tag was left out: the prose starts here
                self._keep("\n".join(lines[:prose]))
                self._buf = self._buf[sum(len(x) + 1 for x in lines[:prose]):]
                self._finish(ops)
                return True
        if k >= 0:
            self._keep(self._buf[:k])
            self._buf = self._buf[k + len(close):]
            self._finish(ops)
            self._after_tag = True
            return True
        if name == "explain":
            self._keep("\n".join(lines[:-1]) + ("\n" if len(lines) > 1 else ""))
            self._buf = lines[-1]
        elif len(self._buf) >= len(close):  # keep only what could be the start of the closing tag
            self._keep(self._buf[:1 - len(close)])
            self._buf = self._buf[1 - len(close):]
        if not final:
            return False
        if name == "revise":
            self._drop("a revise still open at the end")
            self._open, self._state, self._buf = None, "text", ""
            return False
        if spec_line(self._buf):
            self._keep(self._buf)
            self._buf = ""
        self._finish(ops)
        return bool(self._buf)

    def _finish(self, ops) -> None:
        name, attrs = self._open
        self._open, self._state = None, "text"
        if self._over:
            self._drop(f"{name} longer than {BODY_CAP} characters")
            return
        self._make(name, attrs, self._body, ops)
    def _drop(self, why: str) -> None:
        self.dropped.append(why)

    def _id(self, given: str | None) -> str:
        new = given if given and _ID.fullmatch(given) and given not in self.ids else uuid.uuid4().hex[:8]
        self.ids.add(new)
        return new

    def _op(self, op: str, op_id: str, **fields) -> dict:
        return {"v": 2, "op": op, "opId": op_id, "reply": self.reply, "atWord": words(self._spoken), **fields}

    def _make(self, name: str, a: dict, body: str | None, ops: list) -> None:
        op = getattr(self, f"_make_{name}")(a, body)
        if isinstance(op, str):
            self._drop(f"{name}: {op}")
        elif name == "explain":
            if self._card:
                ops.append(self._card)
            self._card = op
        elif op is not None:
            ops.append(op)

    def _make_mark(self, a, _):
        kind, style = a.get("kind", "text"), a.get("style", "underline")
        if kind not in get_args(Kind):
            return f"unknown kind {kind!r}"
        if style not in get_args(Style):
            return f"unknown style {style!r}"
        if not a.get("target", "").strip():
            return "no target"
        fields = {"target": a["target"].strip(), "kind": kind, "style": style, "note": a.get("note", "")}
        if style == "connect":
            if not a.get("to", "").strip():
                return "connect without `to`"
            to_kind = a.get("to_kind", "text")
            fields |= {"to": a["to"].strip(), "toKind": to_kind if to_kind in get_args(Kind) else "text"}
        return self._op("mark", self._id(a.get("id")), **fields)

    def _make_explain(self, a, body):
        layout = a.get("layout", "auto")
        layout = layout if layout in get_args(Layout) else "auto"
        spec = compact_spec(body or "", layout)
        if not spec["nodes"]:
            return "no nodes"
        return self._op("explain", self._id(a.get("id")), title=a.get("title", "").strip(), layout=layout, spec=spec,
                        beatWords=[])

    def _make_beat(self, a, _):
        """A beat joins its card: the parts it shows, and the word at which they show."""
        if self._card is None:
            return "no card to reveal"
        show = [s.strip() for s in a.get("show", "").split(",") if s.strip()]
        if not show:
            return "nothing to show"
        self._card["spec"]["beats"].append({"reveals": show})
        self._card["beatWords"].append(words(self._spoken))
        return None

    def _make_revise(self, a, body):
        if not a.get("id") or not (body or "").strip():
            return "needs an id and a change"
        return self._op("revise", uuid.uuid4().hex[:8], id=a["id"], change=body.strip())

    def _make_erase(self, a, _):
        if not a.get("id"):
            return "no id"
        return self._op("erase", uuid.uuid4().hex[:8], id=a["id"])

    def _make_undo(self, a, _):
        return self._op("undo", uuid.uuid4().hex[:8])


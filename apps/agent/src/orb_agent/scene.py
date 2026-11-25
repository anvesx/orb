"""The diagram spec (docs/design/drawing-engine.md section 4.3): the shape the writer model returns, its limits, and
`repair()`. Swift has the same rules in OrbKit/Scene/DiagramSpec.swift; both run contracts/scene-examples.json."""
from __future__ import annotations

import json
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field

from orb_core import config

LAYOUTS = ("row", "column", "grid", "cycle", "hub", "tree")
MIN_NODES, MAX_NODES, MAX_EDGES = 2, 12, 16
MAX_LABEL_WORDS, MAX_LABEL_CHARS, MAX_DETAIL_WORDS, MAX_ID = 4, 28, 8, 12
ID_CHARS = frozenset("abcdefghijklmnopqrstuvwxyz0123456789_")


class Node(BaseModel):
    id: str
    label: str
    shape: Literal["box", "pill", "ellipse", "diamond", "drum", "note"]
    tone: Literal["plain", "accent", "good", "warn"]
    detail: str


class Edge(BaseModel):
    model_config = ConfigDict(populate_by_name=True)
    from_: str = Field(alias="from")
    to: str
    label: str

    @property
    def id(self) -> str:
        return f"{self.from_}>{self.to}"


class Beat(BaseModel):
    reveals: list[str]


class DiagramSpec(BaseModel):
    layout: Literal["row", "column", "grid", "cycle", "hub", "tree"]
    nodes: list[Node]
    edges: list[Edge]
    beats: list[Beat]

    def wire(self) -> dict:
        return self.model_dump(by_alias=True)


def schema() -> dict:
    return json.loads((config.repo_root() / "contracts" / "scene.schema.json").read_text())


def parts(spec: DiagramSpec) -> list[str]:
    return [n.id for n in spec.nodes] + [e.id for e in spec.edges]


def clamp_words(text: str, words: int, chars: int | None = None) -> str:
    out = " ".join(text.split()[:words])
    return out[:chars].rstrip() if chars is not None else out


def problems(spec: DiagramSpec, beats: int) -> list[str]:
    """What breaks the limits of section 4.3. Empty means the spec can be drawn as it is."""
    out = []
    if not MIN_NODES <= len(spec.nodes) <= MAX_NODES:
        out.append(f"{len(spec.nodes)} nodes, not {MIN_NODES} to {MAX_NODES}")
    if len(spec.edges) > MAX_EDGES:
        out.append(f"{len(spec.edges)} edges, more than {MAX_EDGES}")
    ids = [n.id for n in spec.nodes]
    if len(set(ids)) != len(ids):
        out.append("duplicate node ids")
    for n in spec.nodes:
        if not n.id or len(n.id) > MAX_ID or not set(n.id) <= ID_CHARS:
            out.append(f"node id {n.id!r} is not 1 to {MAX_ID} of a-z 0-9 _")
        if not n.label.strip():
            out.append(f"node {n.id!r} has no label")
        if len(n.label.split()) > MAX_LABEL_WORDS or len(n.label) > MAX_LABEL_CHARS:
            out.append(f"label of {n.id!r} is over {MAX_LABEL_WORDS} words or {MAX_LABEL_CHARS} characters")
        if len(n.detail.split()) > MAX_DETAIL_WORDS:
            out.append(f"detail of {n.id!r} is over {MAX_DETAIL_WORDS} words")
    known = set(ids)
    edge_ids = [e.id for e in spec.edges]
    if len(set(edge_ids)) != len(edge_ids):
        out.append("repeated edges")
    for e in spec.edges:
        if e.from_ not in known or e.to not in known:
            out.append(f"edge {e.id!r} names a node that does not exist")
        if e.from_ == e.to:
            out.append(f"edge {e.id!r} goes from a node to itself")
        if len(e.label.split()) > MAX_LABEL_WORDS or len(e.label) > MAX_LABEL_CHARS:
            out.append(f"label of edge {e.id!r} is over {MAX_LABEL_WORDS} words or {MAX_LABEL_CHARS} characters")
    if len(spec.beats) != beats:
        out.append(f"{len(spec.beats)} beats, not {beats}")
    wanted = set(ids) | set(edge_ids)
    seen = [p for b in spec.beats for p in b.reveals]
    if len(set(seen)) != len(seen):
        out.append("a part appears in more than one beat")
    if set(seen) - wanted:
        out.append("a beat reveals something that is not a part")
    if wanted - set(seen):
        out.append("a part is in no beat")
    return out


def clean_id(raw: str) -> str:
    chars = ("_" if c not in ID_CHARS else c for c in (chr(ord(c) + 32) if "A" <= c <= "Z" else c for c in raw))
    return "".join(chars)[:MAX_ID]


def unique(base: str, taken: set[str]) -> str:
    if base and base not in taken:
        return base
    base = base or "n"
    k = 2
    while True:
        suffix = str(k)
        candidate = base[:MAX_ID - len(suffix)] + suffix
        if candidate not in taken:
            return candidate
        k += 1


def repair(spec: DiagramSpec, beats: int) -> DiagramSpec | None:
    """The spec forced inside its limits, or None when fewer than 2 nodes are left.

    Ids are cleaned and made unique; labels and details are cut; edges that dangle, loop or repeat are dropped; beats
    keep only parts that exist, each in the first beat that names it, are padded or cut to `beats`, and the parts no
    beat names join the last one."""
    nodes, part_of, taken = [], {}, set()
    for raw in spec.nodes[:MAX_NODES]:
        final = unique(clean_id(raw.id), taken)
        taken.add(final)
        part_of.setdefault(raw.id, final)
        label = clamp_words(raw.label, MAX_LABEL_WORDS, MAX_LABEL_CHARS) or final
        nodes.append(Node(id=final, label=label, shape=raw.shape, tone=raw.tone,
                          detail=clamp_words(raw.detail, MAX_DETAIL_WORDS)))
    if len(nodes) < MIN_NODES:
        return None
    edges, edge_ids = [], set()
    for raw in spec.edges:
        a, b = part_of.get(raw.from_), part_of.get(raw.to)
        if a is None or b is None or a == b:
            continue
        edge = Edge(**{"from": a, "to": b, "label": clamp_words(raw.label, MAX_LABEL_WORDS, MAX_LABEL_CHARS)})
        if edge.id in edge_ids or len(edges) == MAX_EDGES:
            continue
        edge_ids.add(edge.id)
        edges.append(edge)
        part_of.setdefault(f"{raw.from_}>{raw.to}", edge.id)
    out = [[] for _ in range(beats)]
    seen = set()
    for k, beat in enumerate(spec.beats[:beats]):
        for raw in beat.reveals:
            final = part_of.get(raw)
            if final is not None and final not in seen:
                seen.add(final)
                out[k].append(final)
    out[-1] += [p for p in [n.id for n in nodes] + [e.id for e in edges] if p not in seen]
    return DiagramSpec(layout=spec.layout, nodes=nodes, edges=edges, beats=[Beat(reveals=r) for r in out])

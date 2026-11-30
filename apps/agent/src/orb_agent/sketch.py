"""POST /v1/sketch (docs/design/drawing-engine.md section 9.3): what to explain in, a validated diagram spec out."""
from __future__ import annotations

import base64
import binascii
import logging
import time
from typing import Literal

from fastapi import APIRouter, HTTPException
from pydantic import BaseModel, Field, ValidationError

from . import prompts, scene
from .providers import BadAnswer, JsonModel, Jpeg, ProviderError, Text

log = logging.getLogger("orb.agent")

MAX_IMAGE = 2_000_000
MAX_TOKENS = 2048
TEMPERATURE = 0.3


class SketchIn(BaseModel):
    image: str | None = None  # base64 JPEG of the frame
    about: str = Field(min_length=1, max_length=300)
    title: str = Field(default="", max_length=80)
    beats: list[str] = Field(min_length=2, max_length=6)
    layout: Literal["auto", "row", "column", "grid", "cycle", "hub", "tree"] = "auto"
    context: str = Field(default="", max_length=6144)
    previous: scene.DiagramSpec | None = None  # with `change`: revise this spec
    change: str | None = Field(default=None, min_length=1, max_length=300)


def decode_image(data: str | None) -> bytes | None:
    if data is None:
        return None
    try:
        image = base64.b64decode(data, validate=True)
    except (binascii.Error, ValueError):
        raise HTTPException(400, "image must be base64.")
    if not image.startswith(b"\xff\xd8") or len(image) > MAX_IMAGE:
        raise HTTPException(400, f"image must be a JPEG of at most {MAX_IMAGE} bytes.")
    return image


def prompt(body: SketchIn) -> str:
    fields = dict(about=body.about, title=body.title, layout=body.layout, count=len(body.beats),
                  beats="\n".join(f"{k + 1}. {b}" for k, b in enumerate(body.beats)),
                  context=prompts.CONTEXT.format(text=body.context) if body.context.strip() else "")
    if body.previous is not None:
        return prompts.REVISE_DIAGRAM.format(previous=body.previous.model_dump_json(by_alias=True),
                                             change=body.change, **fields)
    return prompts.WRITE_DIAGRAM.format(**fields)


async def write(model: JsonModel, body: SketchIn, image: bytes | None) -> tuple[scene.DiagramSpec, bool]:
    """The repaired spec and whether repair changed anything. HTTPException when there is nothing to draw."""
    parts = ([Jpeg(image)] if image else []) + [Text(prompt(body))]
    try:
        raw = await model.ask(parts, scene.schema(), max_tokens=MAX_TOKENS, temperature=TEMPERATURE)
    except ProviderError as e:
        raise HTTPException(502, f"The sketch model failed: {e}")
    except Exception as e:
        raise HTTPException(502, f"The sketch model failed: {type(e).__name__}: {e}")
    try:
        spec = scene.DiagramSpec.model_validate(raw)
    except ValidationError as e:
        raise HTTPException(502, f"The sketch model answered a diagram that does not fit the schema: {e.error_count()} errors.")
    fixed = scene.repair(spec, len(body.beats))
    if fixed is None:
        raise HTTPException(422, f"The sketch model drew {len(spec.nodes)} nodes, and a diagram needs at least {scene.MIN_NODES}.")
    return fixed, fixed != spec


def router(model: JsonModel | None) -> APIRouter:
    r = APIRouter()

    @r.post("/v1/sketch")
    async def sketch(body: SketchIn):
        if model is None:
            raise HTTPException(503, "Explanations need a model key in the orb repo's .env.")
        if (body.previous is None) != (body.change is None):
            raise HTTPException(422, "A revision needs both previous and change.")
        image = decode_image(body.image)
        t0 = time.perf_counter()
        try:
            spec, repaired = await write(model, body, image)
        except HTTPException as e:
            log.warning("sketch failed", extra={"status": e.status_code, "model": model.name, "reason": e.detail})
            raise
        ms = round((time.perf_counter() - t0) * 1000)
        provider, _, name = model.name.partition(":")
        log.info("sketch", extra={"ms": ms, "provider": provider, "model": name, "nodes": len(spec.nodes),
                                  "edges": len(spec.edges), "repaired": repaired, "revise": body.previous is not None})
        return {"spec": spec.wire(), "ms": ms, "provider": provider, "model": name, "repaired": repaired}

    return r

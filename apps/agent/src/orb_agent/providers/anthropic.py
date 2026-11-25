"""The Anthropic adapter: the Messages API behind `JsonModel`, with structured outputs for the schema."""
from __future__ import annotations

import base64
import importlib.util
import json
import os

from .base import BadAnswer, Jpeg, ProviderError, Text

PROVIDER = "anthropic"
KEY = "ANTHROPIC_API_KEY"
DEFAULT_MODEL = "claude-haiku-5-5"
UNSUPPORTED = {"minimum", "maximum", "exclusiveMinimum", "exclusiveMaximum", "multipleOf", "minLength", "maxLength",
               "maxItems", "format", "pattern", "default", "$schema"}
WRAPPED = "result"


def available(env=os.environ) -> bool:
    return bool(env.get(KEY, "").strip()) and importlib.util.find_spec("anthropic") is not None


def strict(schema):
    """The schema in the subset structured outputs accept: closed objects, no numeric or length limits."""
    if isinstance(schema, list):
        return [strict(s) for s in schema]
    if not isinstance(schema, dict):
        return schema
    out = {k: strict(v) for k, v in schema.items() if k not in UNSUPPORTED}
    if out.get("minItems", 0) > 1:
        del out["minItems"]
    if out.get("type") == "object" and "properties" in out:
        out["additionalProperties"] = False
    return out


def output_schema(schema: dict) -> tuple[dict, bool]:
    """The schema to send, and whether the answer comes wrapped because the root is not an object."""
    schema = strict(schema)
    if schema.get("type") == "object":
        return schema, False
    return {"type": "object", "properties": {WRAPPED: schema}, "required": [WRAPPED], "additionalProperties": False}, True


class AnthropicJsonModel:
    def __init__(self, model: str, client=None):
        if client is None:
            import anthropic

            client = anthropic.AsyncAnthropic()
        self.client = client
        self.model = model
        self.name = f"{PROVIDER}:{model}"

    async def ask(self, parts: list[Text | Jpeg], schema: dict, *, max_tokens: int, temperature: float):
        content = [{"type": "image", "source": {"type": "base64", "media_type": "image/jpeg",
                                                "data": base64.b64encode(p.data).decode()}}
                   if isinstance(p, Jpeg) else {"type": "text", "text": p.text} for p in parts]
        sent, wrapped = output_schema(schema)
        try:
            r = await self.client.messages.create(
                model=self.model, max_tokens=max_tokens, temperature=temperature,
                messages=[{"role": "user", "content": content}],
                extra_body={"output_config": {"format": {"type": "json_schema", "schema": sent}}})
        except Exception as e:
            raise ProviderError(f"{type(e).__name__}: {e}") from e
        raw = "".join(b.text for b in r.content if b.type == "text")
        try:
            answer = json.loads(raw)
        except ValueError as e:
            raise BadAnswer(f"not JSON ({r.stop_reason}): {raw[:80]!r}") from e
        return answer[WRAPPED] if wrapped and isinstance(answer, dict) and WRAPPED in answer else answer


def make(model: str | None) -> AnthropicJsonModel:
    return AnthropicJsonModel(model or DEFAULT_MODEL)

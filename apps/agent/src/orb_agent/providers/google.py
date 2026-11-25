"""The Google adapter: google.genai behind `JsonModel`."""
from __future__ import annotations

import json
import os
import re

from .base import BadAnswer, Jpeg, ProviderError, Text

PROVIDER = "google"
KEY = "GOOGLE_API_KEY"
DEFAULT_MODEL = "gemini-3.5-flash-lite"


def available(env=os.environ) -> bool:
    return bool(env.get(KEY, "").strip())


def parse_json(raw: str):
    text = re.sub(r"^```(?:json)?\s*|\s*```$", "", raw.strip())
    try:
        return json.loads(text)
    except ValueError as e:
        raise BadAnswer(f"not JSON: {raw[:80]!r}") from e


class GoogleJsonModel:
    def __init__(self, model: str, client=None):
        if client is None:
            from google import genai

            client = genai.Client()
        self.client = client
        self.model = model
        self.name = f"{PROVIDER}:{model}"
        self.thinking = 0  # how thinking is turned down: a zero budget, then the minimal level, then the default

    def config(self, schema: dict, max_tokens: int, temperature: float):
        from google.genai import types

        thinking = (types.ThinkingConfig(thinking_budget=0), types.ThinkingConfig(thinking_level="MINIMAL"), None)[self.thinking]
        return types.GenerateContentConfig(response_mime_type="application/json", response_json_schema=schema,
                                           max_output_tokens=max_tokens, temperature=temperature,
                                           thinking_config=thinking)

    async def ask(self, parts: list[Text | Jpeg], schema: dict, *, max_tokens: int, temperature: float):
        from google.genai import errors, types

        contents = [types.Part.from_bytes(data=p.data, mime_type="image/jpeg") if isinstance(p, Jpeg) else p.text
                    for p in parts]
        while True:
            try:
                r = await self.client.aio.models.generate_content(
                    model=self.model, contents=contents, config=self.config(schema, max_tokens, temperature))
                break
            except errors.ClientError as e:
                if e.code == 400 and self.thinking < 2:
                    self.thinking += 1  # a model that does not take this thinking setting answers 400 without saying why
                    continue
                raise ProviderError(f"{type(e).__name__}: {e}") from e
        return parse_json(r.text or "")


def make(model: str | None) -> GoogleJsonModel:
    return GoogleJsonModel(model or DEFAULT_MODEL)

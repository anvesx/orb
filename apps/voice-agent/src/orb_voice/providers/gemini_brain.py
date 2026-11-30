"""The brain on Gemini, with the Gemini key the worker already has (docs/design/voice-core.md section 3).

Each turn is one stateless streamed call; the history lives here. Only the newest message carries the screen image,
so old screens never pile up in the context (with a session that keeps its own history they did: 3.7k to 11.5k input
tokens in six turns, and the first word slowed with them). Thinking is minimal: measured on our key, gemini-3.5-flash-
lite gives its first word in about 1.0 s; models that must think (gemini-4-neon, about 7 s) don't fit a voice reply.
"""
from __future__ import annotations

import asyncio
from typing import AsyncIterator

from google import genai
from google.genai import types

from orb_voice.brain import Usage

MODEL = "gemini-3.5-flash-lite"


class GeminiBrain:
    def __init__(self, system: str, *, model: str = MODEL, client=None):
        self.system, self.model = system, model
        self._client = client
        self._history: list[types.Content] = []
        self._lock = asyncio.Lock()

    async def open(self) -> None:
        if self._client is None:
            self._client = genai.Client()

    async def close(self) -> None:
        pass

    def config(self) -> types.GenerateContentConfig:
        return types.GenerateContentConfig(system_instruction=self.system,
                                           thinking_config=types.ThinkingConfig(thinking_level="MINIMAL"))

    async def reply(self, text: str, image: bytes | None = None) -> AsyncIterator[str | Usage]:
        async with self._lock:
            user = [types.Part(text=text)]
            if image:
                user.insert(0, types.Part(inline_data=types.Blob(mime_type="image/jpeg", data=image)))
            turn = types.Content(role="user", parts=user)
            said = ""
            try:
                stream = await self._client.aio.models.generate_content_stream(
                    model=self.model, contents=[*self._history, turn], config=self.config())
                async for chunk in stream:
                    if chunk.text:
                        said += chunk.text
                        yield chunk.text
                    if (u := chunk.usage_metadata) is not None:
                        cached = u.cached_content_token_count or 0
                        yield Usage(input=(u.prompt_token_count or 0) - cached, cached=cached, written=0,
                                    output=u.candidates_token_count or 0)
            finally:  # a cut reply keeps what was written; the next message says what was heard of it
                turn.parts = [p for p in turn.parts if p.text is not None]
                self._history += [turn, types.Content(role="model", parts=[types.Part(text=said or "…")])]

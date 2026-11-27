"""The brain on Claude, through the person's own Claude login (Claude Agent SDK): one session for the whole call.

The session is cut off from the person's Claude Code: no tools, settings, MCP servers, plugins or skills, and an empty
working folder. Without that, the first test carried 76k to 95k tokens of their tools per turn (voice-core.md section 3).
"""
from __future__ import annotations

import asyncio
import contextlib
import logging
import tempfile
from typing import AsyncIterator

from claude_agent_sdk import ClaudeAgentOptions, ClaudeSDKClient, ResultMessage
from claude_agent_sdk.types import StreamEvent

from orb_voice.brain import Usage

log = logging.getLogger("orb.voice")
DRAIN_TIMEOUT = 5.0


class BrainError(Exception):
    pass


def options(model: str, system: str, cwd: str) -> ClaudeAgentOptions:
    return ClaudeAgentOptions(model=model, system_prompt=system, tools=[], setting_sources=[], strict_mcp_config=True,
                              mcp_servers={}, plugins=[], skills=[], cwd=cwd, max_turns=1,
                              include_partial_messages=True, thinking={"type": "disabled"})


class ClaudeBrain:
    def __init__(self, system: str, *, model: str = "haiku", client=None):
        self.system, self.model = system, model
        self._client = client
        self._draining: asyncio.Task | None = None
        self._cwd: tempfile.TemporaryDirectory | None = None

    async def open(self) -> None:
        if self._client is None:
            self._cwd = tempfile.TemporaryDirectory(prefix="orb-brain-")
            self._client = ClaudeSDKClient(options(self.model, self.system, self._cwd.name))
        await self._client.connect()

    async def close(self) -> None:
        if self._draining:
            await self._draining
        with contextlib.suppress(Exception):
            await self._client.disconnect()
        if self._cwd:
            self._cwd.cleanup()

    async def reply(self, text: str) -> AsyncIterator[str | Usage]:
        if self._draining:  # the last reply was cut: its end must be read before a new message goes out
            await self._draining
            self._draining = None
        await self._client.query(text)
        stream = self._client.receive_response()
        done = False
        try:
            async for m in stream:
                if isinstance(m, StreamEvent):
                    ev = m.event
                    if ev.get("type") == "content_block_delta" and ev.get("delta", {}).get("type") == "text_delta":
                        yield ev["delta"]["text"]
                elif isinstance(m, ResultMessage):
                    done = True
                    if m.is_error:
                        raise BrainError(m.subtype or "the reply failed")
                    u = m.usage or {}
                    yield Usage(input=u.get("input_tokens", 0), cached=u.get("cache_read_input_tokens", 0),
                                written=u.get("cache_creation_input_tokens", 0), output=u.get("output_tokens", 0))
        finally:
            with contextlib.suppress(Exception):
                await stream.aclose()
            if not done:
                self._draining = asyncio.create_task(self._drain())

    async def _drain(self) -> None:
        try:
            await self._client.interrupt()
            async with asyncio.timeout(DRAIN_TIMEOUT):
                async for m in self._client.receive_response():
                    if isinstance(m, ResultMessage):
                        return
        except Exception as e:  # a session that can't stop is rebuilt by the caller on its next error
            log.warning("brain did not stop cleanly", extra={"error": f"{type(e).__name__}: {e}"})

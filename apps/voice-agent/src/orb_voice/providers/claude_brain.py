"""The brain on Claude, through the person's own Claude login (Claude Agent SDK): one session for the whole call.

The session is cut off from the person's Claude Code: no tools, settings, MCP servers, plugins or skills, and an empty
working folder. Without that, the first test carried 76k to 95k tokens of their tools per turn (voice-core.md section 3).
"""
from __future__ import annotations

import asyncio
import base64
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
    """One reply at a time: a reply holds the session's lock until its end has been read. A reply that is cut hands
    the lock to its drain (interrupt, then read to the end), so the next message never meets the old reply's tail.
    A session that dies (the CLI exits) fails its reply, and the next reply opens a new one."""

    def __init__(self, system: str, *, model: str = "haiku", client=None, factory=None,
                 drain_timeout: float = DRAIN_TIMEOUT):
        self.system, self.model, self.drain_timeout = system, model, drain_timeout
        self._client = client
        self._factory = factory or (lambda: ClaudeSDKClient(options(self.model, self.system, self._cwd.name)))
        self._lock = asyncio.Lock()
        self._broken = False
        self._cwd: tempfile.TemporaryDirectory | None = None

    async def open(self) -> None:
        if self._client is None:
            if self._cwd is None:
                self._cwd = tempfile.TemporaryDirectory(prefix="orb-brain-")
            self._client = self._factory()
        await self._client.connect()

    async def close(self) -> None:
        with contextlib.suppress(asyncio.TimeoutError):
            await asyncio.wait_for(self._lock.acquire(), self.drain_timeout)
        with contextlib.suppress(Exception):
            await self._client.disconnect()
        if self._cwd:
            self._cwd.cleanup()

    async def _reopen(self) -> None:
        log.warning("brain session lost: opening a new one")
        with contextlib.suppress(Exception):
            await self._client.disconnect()
        self._client, self._broken = None, False
        await self.open()

    @staticmethod
    def _with_image(text: str, image: bytes):
        """One user message with the screen as an image block, as the SDK takes it (a stream of message dicts)."""
        async def one():
            yield {"type": "user", "parent_tool_use_id": None, "message": {"role": "user", "content": [
                {"type": "image", "source": {"type": "base64", "media_type": "image/jpeg",
                                             "data": base64.b64encode(image).decode()}},
                {"type": "text", "text": text}]}}
        return one()

    async def reply(self, text: str, image: bytes | None = None) -> AsyncIterator[str | Usage]:
        await self._lock.acquire()
        handed = False
        try:
            if self._broken:
                await self._reopen()
            try:
                await self._client.query(self._with_image(text, image) if image else text)
            except Exception as e:
                self._broken = True
                raise BrainError(f"the session did not take the message: {type(e).__name__}") from e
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
                if not done:  # the stream ended with no result: the CLI is gone
                    self._broken, done = True, True
                    raise BrainError("the session ended in the middle of a reply")
            finally:
                with contextlib.suppress(Exception):
                    await stream.aclose()
                if not done:  # cut by LiveKit: the drain reads the rest and then lets the next reply in
                    asyncio.create_task(self._drain())
                    handed = True
        finally:
            if not handed:
                self._lock.release()

    async def _drain(self) -> None:
        try:
            async with asyncio.timeout(self.drain_timeout):
                await self._client.interrupt()
                async for m in self._client.receive_response():
                    if isinstance(m, ResultMessage):
                        return
            self._broken = True  # no result: the CLI is gone
        except Exception as e:  # a session that can't stop is opened again by the next reply
            self._broken = True
            log.warning("brain did not stop cleanly", extra={"error": f"{type(e).__name__}: {e}"})
        finally:
            self._lock.release()

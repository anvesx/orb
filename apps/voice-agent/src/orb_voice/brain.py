"""The brain of the voice core (docs/design/voice-core.md sections 3, 5, 6) as LiveKit's LLM.

A `Brain` keeps one session for the whole call and holds the history, so each turn sends only a new message: the
person's words since orb last spoke, with what the brain needs to know first. That is said on lines that start with
"[orb]": the last reply was cut off (and what was heard of it), or never heard at all, and notes from the app such as
a mark that was not found. The screen's text goes in a <screen> block when the app has it ready in time.
"""
from __future__ import annotations

import asyncio
import logging
from dataclasses import dataclass
from typing import Any, AsyncIterator, Awaitable, Callable, Protocol

from livekit.agents import APIConnectionError, APIConnectOptions, llm, utils
from livekit.agents.types import DEFAULT_API_CONNECT_OPTIONS, NOT_GIVEN, NotGivenOr

from orb_voice.plugins import TurnTracker, turn_text

log = logging.getLogger("orb.voice")


@dataclass(frozen=True)
class Usage:
    input: int
    cached: int
    written: int
    output: int


class Brain(Protocol):
    def reply(self, text: str, image: bytes | None = None) -> AsyncIterator[str | Usage]:
        """The reply to one message, with the screen as a JPEG when it changed: text pieces as they come, then the
        usage. Closing it early stops the reply."""


def message(words: str, *, cut: str | None = None, unheard: bool = False, notes: list[str] = (),
            screen: str | None = None, image: bool = False) -> str:
    lines = ["[orb] The image is the person's screen now."] if image else []
    if cut is not None:
        lines.append(f'[orb] You were cut off. The person heard only: "{cut}"')
    if unheard:
        lines.append("[orb] Your last reply was not heard: the person went on. Their words, in full:")
    lines += [f"[orb] {n}" for n in notes]
    if screen:
        lines.append(f"<screen>\n{screen}\n</screen>")
    return "\n".join([*lines, words])


def cut_reply(chat_ctx: llm.ChatContext) -> str | None:
    """What was heard of orb's last reply, when the person cut it off: LiveKit keeps only the words that played."""
    for item in reversed(chat_ctx.items):
        if isinstance(item, llm.ChatMessage) and item.role == "assistant":
            return (item.text_content or "").strip() if item.interrupted else None
    return None


class BrainLLM(llm.LLM):
    def __init__(self, brain: Brain, *, tracker: TurnTracker | None = None,
                 screen: Callable[[], Awaitable[str | None]] | None = None, screen_wait: float = 0.15,
                 view: Callable[[], Awaitable[bytes | None]] | None = None,
                 first_timeout: float = 5.0, on_first: Callable[[], None] | None = None,
                 on_usage: Callable[[Usage], None] | None = None, model: str = "brain"):
        super().__init__()
        self._brain, self._tracker, self._screen, self._screen_wait = brain, tracker, screen, screen_wait
        self._view = view
        self._first_timeout, self._on_first, self._on_usage, self._model = first_timeout, on_first, on_usage, model
        self._notes: list[str] = []

    @property
    def model(self) -> str:
        return self._model

    @property
    def provider(self) -> str:
        return "orb"

    def note(self, text: str) -> None:
        """Something the brain should know with the next message, such as a mark that was not found."""
        self._notes.append(text)

    async def see(self) -> bytes | None:
        """The screen as a JPEG when it changed since the brain last saw it; it stays in the session's history."""
        if self._view is None:
            return None
        try:
            return await asyncio.wait_for(self._view(), self._screen_wait)
        except Exception as e:  # the brain goes on without the picture
            log.info("screen view not ready for the brain", extra={"error": f"{type(e).__name__}: {e}"})
            return None

    async def read_screen(self) -> str | None:
        if self._screen is None:
            return None
        try:
            return await asyncio.wait_for(self._screen(), self._screen_wait)
        except asyncio.TimeoutError:
            log.info("screen not ready for the brain", extra={"wait_ms": round(self._screen_wait * 1000)})
            return None

    def chat(self, *, chat_ctx: llm.ChatContext, tools: list | None = None,
             conn_options: APIConnectOptions = DEFAULT_API_CONNECT_OPTIONS, parallel_tool_calls: NotGivenOr[bool] = NOT_GIVEN,
             tool_choice: NotGivenOr[Any] = NOT_GIVEN, extra_kwargs: NotGivenOr[dict[str, Any]] = NOT_GIVEN) -> llm.LLMStream:
        return _BrainStream(self, chat_ctx=chat_ctx, tools=tools or [], conn_options=conn_options)


class _BrainStream(llm.LLMStream):
    async def _run(self) -> None:
        b: BrainLLM = self._llm  # type: ignore[assignment]
        words = turn_text(self._chat_ctx)
        if not words:
            return
        screen, image = await asyncio.gather(b.read_screen(), b.see())
        text = message(words, cut=cut_reply(self._chat_ctx), unheard=b._tracker.sent() if b._tracker else False,
                       notes=b._notes, screen=screen, image=image is not None)
        b._notes = []
        rid = utils.shortuuid("brain_")
        replies = b._brain.reply(text, image) if image is not None else b._brain.reply(text)
        try:
            try:
                piece = await asyncio.wait_for(anext(replies), b._first_timeout)
            except asyncio.TimeoutError:
                raise APIConnectionError("the brain did not answer in time", retryable=False) from None
            except StopAsyncIteration:
                return
            if b._on_first:
                b._on_first()
            while True:
                if isinstance(piece, Usage):
                    if b._on_usage:
                        b._on_usage(piece)
                    self._event_ch.send_nowait(llm.ChatChunk(id=rid, usage=llm.CompletionUsage(
                        completion_tokens=piece.output, prompt_tokens=piece.input + piece.cached + piece.written,
                        prompt_cached_tokens=piece.cached, cache_read_tokens=piece.cached,
                        cache_creation_tokens=piece.written,
                        total_tokens=piece.input + piece.cached + piece.written + piece.output)))
                elif piece:
                    self._event_ch.send_nowait(llm.ChatChunk(id=rid, delta=llm.ChoiceDelta(role="assistant",
                                                                                          content=piece)))
                try:
                    piece = await anext(replies)
                except StopAsyncIteration:
                    return
        finally:
            await replies.aclose()

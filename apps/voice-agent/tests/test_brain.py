"""The brain (docs/design/voice-core.md sections 3, 5, 6): one session per call behind LiveKit's LLM seam. No network:
the Claude session is a fake with the SDK's own message types."""
import asyncio

import pytest
from claude_agent_sdk import ResultMessage
from claude_agent_sdk.types import StreamEvent
from livekit.agents import APIError, llm

from orb_voice.brain import BrainLLM, Usage, message
from orb_voice.plugins import TurnTracker
from orb_voice.providers import claude_brain
from orb_voice.providers.claude_brain import ClaudeBrain


def delta(text):
    return StreamEvent(uuid="u", session_id="s", event={"type": "content_block_delta",
                                                       "delta": {"type": "text_delta", "text": text}})


def result(cached=900):
    return ResultMessage(subtype="success", duration_ms=1, duration_api_ms=1, is_error=False, num_turns=1,
                         session_id="s", usage={"input_tokens": 4, "cache_read_input_tokens": cached,
                                                "cache_creation_input_tokens": 10, "output_tokens": 20})


class FakeClient:
    """The SDK client: one message stream for the whole session, as the real one has."""

    def __init__(self, replies, delay=0.0):
        self.replies, self.delay = list(replies), delay
        self.sent, self.interrupts, self.connected, self.closed = [], 0, False, False
        self.queue: asyncio.Queue = asyncio.Queue()

    async def connect(self):
        self.connected = True

    async def query(self, prompt):
        self.sent.append(prompt)
        for m in self.replies.pop(0):
            await self.queue.put(m)

    async def receive_response(self):
        while True:
            if self.delay:
                await asyncio.sleep(self.delay)
            m = await self.queue.get()
            yield m
            if isinstance(m, ResultMessage):
                return

    async def interrupt(self):
        self.interrupts += 1

    async def disconnect(self):
        self.closed = True


def chat(*messages, interrupted=False):
    ctx = llm.ChatContext.empty()
    for role, text in messages:
        ctx.add_message(role=role, content=text, interrupted=interrupted and role == "assistant")
    return ctx


async def text_of(stream):
    out = ""
    async with stream:
        async for chunk in stream:
            out += (chunk.delta.content or "") if chunk.delta else ""
    return out


def test_the_session_is_cut_off_from_the_persons_claude_code():
    o = claude_brain.options("haiku", "You are orb.", "/tmp/orb-brain")
    assert o.tools == [] and o.setting_sources == [] and o.strict_mcp_config and o.mcp_servers == {}
    assert o.plugins == [] and o.skills == [] and o.cwd == "/tmp/orb-brain"
    assert o.include_partial_messages and o.thinking == {"type": "disabled"} and o.system_prompt == "You are orb."


def test_reply_streams_text_then_usage():
    fake = FakeClient([[delta("Hi "), delta("there."), result()]])

    async def go():
        brain = ClaudeBrain("sys", client=fake)
        await brain.open()
        return [e async for e in brain.reply("hello")]

    out = asyncio.run(go())
    assert out[:2] == ["Hi ", "there."]
    assert out[2] == Usage(input=4, cached=900, written=10, output=20)
    assert fake.sent == ["hello"] and fake.connected


def test_a_cut_reply_is_read_to_its_end_before_the_next_message():
    fake = FakeClient([[delta("one "), delta("two "), delta("three"), result()],
                       [delta("fresh"), result()]])

    async def go():
        brain = ClaudeBrain("sys", client=fake)
        await brain.open()
        replies = brain.reply("first")
        assert await anext(replies) == "one "
        await replies.aclose()  # LiveKit cancels the reply: the person spoke
        return [e async for e in brain.reply("second") if isinstance(e, str)]

    assert asyncio.run(go()) == ["fresh"]  # nothing of the first reply leaks into the second
    assert fake.interrupts == 1


def test_message_puts_notes_and_screen_before_the_words():
    assert message("what is this") == "what is this"
    out = message("what is this", cut="Mango is a", unheard=False, notes=["The mark m1 was not found."],
                  screen="Safari — Fruit facts\nMango: 99 kcal")
    assert out.splitlines()[0] == '[orb] You were cut off. The person heard only: "Mango is a"'
    assert "[orb] The mark m1 was not found." in out
    assert "<screen>\nSafari — Fruit facts\nMango: 99 kcal\n</screen>" in out
    assert out.endswith("\nwhat is this")
    assert message("x", unheard=True).startswith("[orb] Your last reply was not heard")


def run_llm(brain, *ctxs, **kw):
    async def go():
        b = BrainLLM(brain, **kw)
        return [await text_of(b.chat(chat_ctx=c)) for c in ctxs]
    return asyncio.run(go())


class Recorder:
    """A brain that records each message and answers with fixed text."""

    def __init__(self, answer=("Sure.",), wait=0.0):
        self.messages, self.answer, self.wait = [], answer, 0.0
        self.first_wait = wait

    async def reply(self, text):
        self.messages.append(text)
        if self.first_wait:
            await asyncio.sleep(self.first_wait)
        for a in self.answer:
            yield a
        yield Usage(input=1, cached=800, written=0, output=3)

    async def interrupt(self):
        pass


def test_only_the_new_words_go_and_a_cut_reply_is_noted():
    brain = Recorder()
    run_llm(brain, chat(("user", "draw a mango")),
            chat(("user", "draw a mango"), ("assistant", "Mango is a"), ("user", "wait, an apple"), interrupted=True))
    assert brain.messages[0] == "draw a mango"
    assert brain.messages[1].startswith('[orb] You were cut off. The person heard only: "Mango is a"')
    assert brain.messages[1].endswith("\nwait, an apple")


def test_an_unheard_reply_is_said_again_with_the_new_words():
    brain, tracker = Recorder(), TurnTracker()
    run_llm(brain, chat(("user", "draw a")), chat(("user", "draw a"), ("user", "mango please")), tracker=tracker)
    assert brain.messages[1].startswith("[orb] Your last reply was not heard")
    assert brain.messages[1].endswith("\ndraw a mango please")


def test_notes_and_screen_go_with_the_next_message_once():
    brain = Recorder()

    async def screen():
        return "Notes — shopping list"

    async def go():
        b = BrainLLM(brain, screen=screen)
        b.note("The mark m1 was not found.")
        await text_of(b.chat(chat_ctx=chat(("user", "one"))))
        await text_of(b.chat(chat_ctx=chat(("user", "one"), ("assistant", "ok"), ("user", "two"))))

    asyncio.run(go())
    assert "[orb] The mark m1 was not found." in brain.messages[0] and "<screen>" in brain.messages[0]
    assert "[orb]" not in brain.messages[1]


def test_a_slow_screen_read_is_not_waited_for():
    brain = Recorder()

    async def screen():
        await asyncio.sleep(1)
        return "late"

    run_llm(brain, chat(("user", "hi")), screen=screen, screen_wait=0.05)
    assert brain.messages == ["hi"]


def test_usage_and_first_token_reach_the_clock():
    seen = []
    run_llm(Recorder(), chat(("user", "hi")), on_first=lambda: seen.append("first"), on_usage=seen.append)
    assert seen == ["first", Usage(input=1, cached=800, written=0, output=3)]


def test_no_first_token_in_time_is_an_error_and_the_reply_is_stopped():
    brain = Recorder(wait=1.0)
    with pytest.raises(APIError):
        run_llm(brain, chat(("user", "hi")), first_timeout=0.05)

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
        if not isinstance(prompt, str):  # a message with an image: the SDK's stream of message dicts
            prompt = [m async for m in prompt]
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


def test_a_new_reply_waits_until_the_cut_one_is_read_to_its_end():
    """LiveKit drops an early reply and starts the next in the same tick: the two never share the session."""
    fake = FakeClient([[delta("A1")], [delta("B1"), result()]], delay=0.01)

    async def go():
        brain = ClaudeBrain("sys", client=fake)
        await brain.open()

        async def consume(tag):
            return [x async for x in brain.reply(tag)]

        a = asyncio.create_task(consume("A"))
        await asyncio.sleep(0.03)
        a.cancel()
        b = asyncio.create_task(consume("B"))
        await asyncio.sleep(0.02)
        sent_while_draining = list(fake.sent)
        await fake.queue.put(result())  # the CLI ends the interrupted reply
        out = await asyncio.wait_for(b, 2)
        return sent_while_draining, out

    sent, out = asyncio.run(go())
    assert sent == ["A"] and fake.interrupts == 1 and out[0] == "B1"


def test_a_cancelled_wait_never_breaks_the_brain():
    class Stuck(FakeClient):
        async def interrupt(self):
            await asyncio.sleep(10)

    fake = Stuck([[delta("A1")], [delta("C1"), result()]])

    async def go():
        brain = ClaudeBrain("sys", factory=lambda: fake, drain_timeout=0.1)  # a stuck session is opened again
        await brain.open()
        r = brain.reply("A")
        await anext(r)
        await r.aclose()
        with pytest.raises(asyncio.TimeoutError):
            await asyncio.wait_for(anext(brain.reply("B")), 0.02)  # LiveKit gives up on B while A drains
        return [x async for x in brain.reply("C") if isinstance(x, str)]

    assert asyncio.run(go()) == ["C1"]


def test_a_session_that_dies_is_an_error_and_the_next_reply_opens_a_new_one():
    first = FakeClient([[delta("A1")]])  # the CLI exits: no result message
    second = FakeClient([[delta("B1"), result()]])
    made = iter([first, second])

    async def go():
        brain = ClaudeBrain("sys", factory=lambda: next(made))
        await brain.open()
        with pytest.raises(claude_brain.BrainError):
            [x async for x in brain.reply("A")]
        return [x async for x in brain.reply("B") if isinstance(x, str)]

    async def ends_early(self):  # the fake's stream ends after the queued messages, as a dead CLI's does
        while not self.queue.empty():
            yield await self.queue.get()

    FakeClient.receive_response, original = ends_early, FakeClient.receive_response
    try:
        assert asyncio.run(go()) == ["B1"]
    finally:
        FakeClient.receive_response = original
    assert first.closed and second.connected


def test_a_screen_image_goes_with_the_message_as_an_image_block():
    fake = FakeClient([[delta("I see Chrome."), result()]])

    async def go():
        brain = ClaudeBrain("sys", client=fake)
        await brain.open()
        return [x async for x in brain.reply("what is this", image=b"\xff\xd8jpeg")]

    asyncio.run(go())
    (msg,) = fake.sent[0]
    content = msg["message"]["content"]
    assert content[0]["type"] == "image" and content[0]["source"]["media_type"] == "image/jpeg"
    assert content[-1] == {"type": "text", "text": "what is this"}


def test_the_screen_view_goes_to_the_brain_only_when_it_changed():
    class Seeing(Recorder):
        def __init__(self):
            super().__init__()
            self.images = []

        async def reply(self, text, image=None):
            self.images.append(image)
            async for x in super().reply(text):
                yield x

    brain, frames = Seeing(), iter([b"one", None])

    async def view():
        return next(frames)

    run_llm(brain, chat(("user", "hi")), chat(("user", "hi"), ("assistant", "ok"), ("user", "and now")), view=view)
    assert brain.images == [b"one", None]
    assert "[orb] The image is the person's screen now." in brain.messages[0]
    assert "[orb]" not in brain.messages[1]

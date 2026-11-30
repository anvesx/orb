"""The brain on Gemini (docs/design/voice-core.md section 3): stateless calls, the history kept here, only the newest
screen image sent. No network: the client is a fake."""
import asyncio
from types import SimpleNamespace as NS

import pytest

from orb_voice.brain import Usage
from orb_voice.providers import brain_for
from orb_voice.providers.claude_brain import ClaudeBrain
from orb_voice.providers.gemini_brain import GeminiBrain


class FakeModels:
    def __init__(self, replies, hang=False):
        self.replies, self.calls, self.hang = list(replies), [], hang

    async def generate_content_stream(self, *, model, contents, config):
        self.calls.append(NS(model=model, contents=[c.model_copy(deep=True) for c in contents], config=config))
        pieces = self.replies.pop(0)
        hang = self.hang

        async def stream():
            for p in pieces:
                yield NS(text=p, usage_metadata=None)
                if hang:
                    await asyncio.sleep(10)
            yield NS(text=None, usage_metadata=NS(prompt_token_count=900, cached_content_token_count=700,
                                                  candidates_token_count=12))
        return stream()


def client(models):
    return NS(aio=NS(models=models))


def parts(content):
    return [("image" if p.inline_data else "text") for p in content.parts]


def test_a_reply_streams_text_then_usage_with_the_system_and_no_thinking():
    models = FakeModels([["Hi ", "there."]])
    brain = GeminiBrain("You are orb.", model="gemini-3.5-flash-lite", client=client(models))

    async def go():
        return [x async for x in brain.reply("hello")]

    out = asyncio.run(go())
    assert out == ["Hi ", "there.", Usage(input=200, cached=700, written=0, output=12)]
    call = models.calls[0]
    assert call.model == "gemini-3.5-flash-lite" and call.config.system_instruction == "You are orb."
    assert call.config.thinking_config.thinking_level.name == "MINIMAL"


def test_the_history_grows_but_only_the_newest_turn_carries_the_screen():
    models = FakeModels([["One."], ["Two."], ["Three."]])
    brain = GeminiBrain("sys", client=client(models))

    async def go():
        for text, image in (("first", b"jpeg1"), ("second", b"jpeg2"), ("third", None)):
            [x async for x in brain.reply(text, image)]

    asyncio.run(go())
    second = models.calls[1].contents
    assert [c.role for c in second] == ["user", "model", "user"]
    assert parts(second[0]) == ["text"] and parts(second[2]) == ["image", "text"]  # the old screen is gone
    third = models.calls[2].contents
    assert all(parts(c) == ["text"] for c in third) and third[3].parts[0].text == "Two."


def test_a_cut_reply_keeps_what_was_written_before_the_cut():
    models = FakeModels([["Mango is ", "a stone fruit"], ["Okay."]], hang=True)
    brain = GeminiBrain("sys", client=client(models))

    async def go():
        r = brain.reply("tell me")
        assert await anext(r) == "Mango is "
        await r.aclose()
        models.hang = False
        [x async for x in brain.reply("wait")]

    asyncio.run(go())
    assert models.calls[1].contents[1].parts[0].text == "Mango is "


def test_the_brain_setting_picks_the_adapter():
    assert isinstance(brain_for("gemini-3.5-flash-lite", "sys", client=client(FakeModels([]))), GeminiBrain)
    claude = brain_for("claude", "sys")
    assert isinstance(claude, ClaudeBrain) and claude.model == "haiku"
    with pytest.raises(ValueError):
        brain_for("telepathy", "sys")

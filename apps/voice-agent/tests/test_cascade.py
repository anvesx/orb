"""A cascade call (docs/design/voice-core.md sections 4, 5): the parts that join ears, brain, mouth and the app."""
import asyncio
import json

from livekit.agents import llm

from orb_voice import cascade
from orb_voice.script import Script


def chunk(text=None, usage=False):
    if usage:
        return llm.ChatChunk(id="c", usage=llm.CompletionUsage(completion_tokens=1, prompt_tokens=1, total_tokens=2))
    return llm.ChatChunk(id="c", delta=llm.ChoiceDelta(role="assistant", content=text))


async def gen(items):
    for i in items:
        yield i


def run_scripted(pieces):
    sent, counts = [], []

    async def go():
        out = []
        async for x in cascade.scripted(gen(pieces), Script("speech_1"), sent.append,
                                        lambda ops, dropped: counts.append((ops, dropped))):
            out.append(x)
        return out

    return asyncio.run(go()), sent, counts


def test_the_brains_stream_reaches_the_mouth_without_tags_and_the_ops_reach_the_app():
    out, sent, counts = run_scripted([chunk("Sure. <mark kind=\"text\" tar"), chunk('get="Total"/>Look here.'),
                                      chunk(usage=True), chunk("<undo/")])
    speech = "".join(x for x in out if isinstance(x, str))
    assert speech == "Sure. Look here."
    assert any(isinstance(x, llm.ChatChunk) and x.usage for x in out)  # usage still reaches LiveKit's metrics
    assert [(o["op"], o["reply"], o["atWord"]) for o in sent] == [("mark", "speech_1", 1)]
    assert counts == [(1, 1)]  # the unfinished <undo/ is dropped at the end of the reply


def test_screen_text_is_the_readings_parts_in_order_within_a_budget():
    answer = json.dumps({"app": "Preview", "window": "pricing.pdf", "selection": "Pro plan",
                         "document": {"name": "pricing.pdf", "kind": "pdf", "text": "Plans and prices", "cut": True},
                         "screen_text": "Pricing\nPro $20"})
    text = cascade.screen_text(answer)
    assert text.splitlines()[0] == "Front app: Preview, window: pricing.pdf"
    assert "Selected: Pro plan" in text and "Open document pricing.pdf (pdf, cut):\nPlans and prices" in text
    assert text.endswith("On the screen:\nPricing\nPro $20")
    assert len(cascade.screen_text(json.dumps({"screen_text": "x" * 20000}))) <= cascade.SCREEN_BUDGET
    assert cascade.screen_text('{"error": "The person\'s screen is not shared"}') is None
    assert cascade.screen_text("not json") is None


def test_the_rules_teach_the_tags_only_when_the_screen_is_shared():
    with_screen, without = cascade.rules(True), cascade.rules(False)
    assert "[orb]" in with_screen and "[orb]" in without
    for tag in ("<mark", "<explain", "<beat", "<revise", "<erase", "<undo"):
        assert tag in with_screen and tag not in without


def test_the_screen_view_gives_a_jpeg_only_when_the_screen_changed():
    from livekit import rtc

    def frame(shade, line=False):
        w, h = 320, 200
        px = bytearray(bytes([shade, shade, shade, 255]) * (w * h))
        if line:  # one short line of new text near the bottom, like a terminal's next line
            for y in range(180, 186):
                for x in range(20, 120):
                    px[(y * w + x) * 4:(y * w + x) * 4 + 3] = b"\xe6\xe6\xe6"
        return rtc.VideoFrame(w, h, rtc.VideoBufferType.RGBA, bytes(px))

    async def go():
        view = cascade.ScreenView()
        none = await view.changed()
        view.frame = frame(20)
        first = await view.changed()
        same = await view.changed()
        view.frame = frame(22)  # a cursor blink, compression noise: the same screen
        noise = await view.changed()
        view.frame = frame(22, line=True)  # a new line of text: the old 32 x 18 pixel check missed it
        line = await view.changed()
        view.frame = frame(200)  # another tab
        other = await view.changed()
        return none, first, same, noise, line, other

    none, first, same, noise, line, other = asyncio.run(go())
    assert none is None and first[:2] == b"\xff\xd8" and same is None and noise is None and other[:2] == b"\xff\xd8"
    assert line is not None


def test_the_turn_signal_switches_who_ends_the_turn():
    class Session:
        def __init__(self):
            self.calls = []

        def update_options(self, **kw):
            self.calls.append(("options", kw["turn_detection"]))

        def commit_user_turn(self, **kw):
            self.calls.append(("commit", kw["transcript_timeout"]))

    session, model = Session(), object()
    for payload in ('{"turn":"hold"}', '{"turn":"end"}', '{"turn":"free"}', "not json", '{"turn":"dance"}'):
        cascade.turn_signal(session, model, payload)
    assert session.calls == [("options", "manual"), ("commit", cascade.FINAL_WAIT), ("options", model)]

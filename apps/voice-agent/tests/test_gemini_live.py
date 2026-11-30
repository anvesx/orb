"""Gemini Live (docs/design/gemini-live.md, GL-2): the model options, the plugin's lists, the error messages, and a
call wired with a fake session. No call goes to Google."""
import asyncio
from typing import get_args

import httpx
import pytest
from types import SimpleNamespace as NS
from livekit.agents import llm
from google.genai import types
from livekit.plugins.google.realtime import api_proto

from orb_core import gemini
from orb_voice import gemini_live, main


def test_orbs_gemini_lists_are_the_plugins():
    assert set(gemini.MODELS) <= set(get_args(api_proto.LiveAPIModels))
    assert set(gemini.VOICES) == set(get_args(api_proto.Voice))


def test_options_carry_the_session_choice_transcripts_and_long_call_settings():
    o = gemini_live.options({"gemini_model": "gemini-3.8-live-extended-thinking", "gemini_voice": "Kore"})
    assert (o["model"], o["voice"]) == ("gemini-3.8-live-extended-thinking", "Kore")
    assert o["input_audio_transcription"].language_codes == ["en-IN", "hi-IN", "gu-IN"]  # captions: no Italian for "Mhm"
    assert o["output_audio_transcription"] is not None
    vad = o["realtime_input_config"].automatic_activity_detection  # a short "Mhm" must not cut a reply
    assert vad.start_of_speech_sensitivity.name == "START_SENSITIVITY_LOW" and vad.prefix_padding_ms == 200
    assert o["context_window_compression"].sliding_window is not None and o["session_resumption"] is not None
    assert gemini_live.options({"gemini_model": "gpt-9", "gemini_voice": "Siri"})["model"] == gemini.DEFAULT_MODEL
    assert gemini_live.options({})["voice"] == gemini.DEFAULT_VOICE
    # extended thinking refuses a session without a level (1007 "Thinking level must be specified"); 3.8 Live refuses one
    assert o["thinking_config"].thinking_level.name == "LOW"
    assert "thinking_config" not in gemini_live.options({"gemini_model": "gemini-3.8-live"})


def test_the_model_is_built_without_connecting(monkeypatch):
    monkeypatch.setenv("GOOGLE_API_KEY", "fake-key-for-the-test")
    gemini_live.make_model({"gemini_model": "gemini-3.8-live-extended-thinking"})  # the plugin accepts the level here
    m = gemini_live.make_model({"gemini_voice": "Kore"})
    assert m.model == "gemini-3.8-live" and m.capabilities.turn_detection and m.capabilities.user_transcription


def model_error(e: Exception) -> llm.RealtimeModelError:
    return llm.RealtimeModelError(timestamp=0.0, label="gemini", error=e, recoverable=False)


@pytest.mark.parametrize("error, says", [
    (Exception("1007 API key not valid. Please pass a valid API key."), "refused the API key"),
    (Exception("received 1011 RESOURCE_EXHAUSTED: You exceeded your current quota"), "over its quota"),
    (Exception("1008 policy violation: models/gemini-9 is not found"), "does not accept this model"),
    (ConnectionError("[Errno 8] nodename nor servname provided, or not known"), "cannot be reached"),
    (Exception("1007 None. Thinking level must be specified for this model."), "thinking level"),
    (RuntimeError("something new"), "voice worker log has the details"),
])
def test_errors_become_a_message_that_says_what_to_do(error, says):
    assert says in gemini_live.explain(model_error(error))


def test_instructions_come_from_the_agent_service():
    def handler(req):
        assert req.url.path == "/v1/sessions/web-1/instructions"
        return httpx.Response(200, json={"instructions": "Be brief."})

    async def go():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as http:
            return await gemini_live.fetch_instructions(http, "http://agent", "web-1")

    assert asyncio.run(go()) == "Be brief."


class FakeSession:
    """An AgentSession that records what the call gives it and lets the test fire its events."""
    made: list["FakeSession"] = []

    def __init__(self, **kwargs):
        self.kwargs, self.handlers, self.started = kwargs, {}, None
        FakeSession.made.append(self)

    def on(self, name):
        def add(fn):
            self.handlers.setdefault(name, []).append(fn)
            return fn
        return add

    def fire(self, name, ev):
        for fn in self.handlers.get(name, []):
            fn(ev)

    def generate_reply(self, instructions=None):
        self.replies = getattr(self, "replies", []) + [instructions]

    async def start(self, agent, room=None, room_options=None):
        self.started = (room, agent)
        self.room_options = room_options


class Ctx:
    """The job: a room that connects, and that can be deleted (the app then hangs up). `not_found` deletes are
    refused first, as LiveKit's API does for a room made a moment before."""

    def __init__(self, connected=True, not_found=0):
        self.connected, self.deleted, self.not_found, self.left = connected, False, not_found, None
        ctx = self

        class Room:
            remote_participants = {}
            name = "orb-web-1"

            def isconnected(self):
                return ctx.connected and not ctx.deleted

        class Rooms:
            async def delete_room(self, req):
                if ctx.not_found:
                    ctx.not_found -= 1
                    raise RuntimeError("twirp error not_found: room not found")
                ctx.deleted = True

        self.room = Room()
        self.api = type("Api", (), {"room": Rooms()})()

    async def connect(self):
        self.connected = True

    def shutdown(self, reason=""):
        self.left = reason


class FakeBench:
    """Like the real one, it drops what is sent before the room is connected."""

    def __init__(self, ctx=None):
        self.sent, self.ctx = [], ctx

    def send(self, kind, **data):
        if self.ctx is None or self.ctx.connected:
            self.sent.append((kind, data))

    async def drain(self, timeout):
        pass


def gemini_call(monkeypatch, instructions_status=200, cfg=None, vad=None):
    monkeypatch.setenv("GOOGLE_API_KEY", "fake-key-for-the-test")
    monkeypatch.setattr(main, "AgentSession", FakeSession)
    FakeSession.made, FakeSession.drains = [], []

    def handler(req):
        return httpx.Response(instructions_status, json={"instructions": "orb rules"})

    ctx = Ctx()
    bench = FakeBench(ctx)

    async def go():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as http:
            s = main.Settings.from_env()
            await main.gemini_call(ctx, http, s, "web-1", cfg or {"voice_mode": "gemini-live", "gemini_voice": "Kore"}, bench,
                                   FakeSession.drains, vad)

    asyncio.run(go())
    FakeSession.made[0].ctx = ctx
    return FakeSession.made[0], bench


def test_a_gemini_call_uses_only_the_realtime_model_and_the_session_instructions(monkeypatch):
    session, bench = gemini_call(monkeypatch)
    assert set(session.kwargs) == {"llm"}  # no STT, TTS or turn detector: nothing of the speech service
    assert session.kwargs["llm"].model == "gemini-3.8-live"
    assert session.started[1].instructions == "orb rules"
    kind, data = bench.sent[-1]
    assert kind == "session" and data["tts"] == "gemini" and data["voice"] == "Kore"


def test_a_worker_without_the_key_tells_the_app_and_ends_the_call(monkeypatch):
    """The message was sent before the room was connected, so it was dropped, and the call sat silent (2026-11-29)."""
    monkeypatch.setattr(main, "AgentSession", FakeSession)
    FakeSession.made = []
    ctx = Ctx(connected=False)
    bench = FakeBench(ctx)

    async def go():
        async with httpx.AsyncClient(transport=httpx.MockTransport(lambda r: httpx.Response(200, json={"instructions": "x"}))) as http:
            monkeypatch.delenv("GOOGLE_API_KEY", raising=False)
            await main.gemini_call(ctx, http, main.Settings.from_env(), "web-1", {"voice_mode": "gemini-live"}, bench, [])

    asyncio.run(go())
    (kind, data), = bench.sent
    assert FakeSession.made == [] and kind == "failure" and data["code"] == "key_missing"
    assert "no API key in the voice worker" in data["detail"] and ctx.deleted


def test_a_gemini_call_starts_with_the_voice_rules_when_the_agent_service_fails(monkeypatch):
    session, _ = gemini_call(monkeypatch, instructions_status=500)
    assert session.started[1].instructions == gemini.VOICE_RULES.strip()


def test_a_session_that_closes_on_an_error_tells_the_app_once_and_ends_the_call(monkeypatch):
    """The session closed on a Gemini error but the room lived on, about 5 minutes of a silent call (2026-11-29)."""
    session, bench = gemini_call(monkeypatch)
    retry = llm.RealtimeModelError(timestamp=0.0, label="gemini", error=Exception("1011 blip"), recoverable=True)
    session.fire("error", type("Ev", (), {"error": retry})())
    assert not any(k == "failure" for k, _ in bench.sent)  # the plugin retries: nothing to tell yet

    async def close(ev):
        session.fire("close", ev)
        await asyncio.gather(*main.ENDING)

    fatal = model_error(Exception("API key not valid"))
    asyncio.run(close(type("Ev", (), {"error": fatal, "reason": "error"})()))
    sent = [d for k, d in bench.sent if k == "failure"]
    assert [d["code"] for d in sent] == ["key_rejected"] and "refused the API key" in sent[0]["detail"]
    assert session.ctx.deleted


def test_a_room_the_api_cannot_find_yet_is_deleted_on_a_later_try_or_left():
    """LiveKit's ctx.delete_room() says nothing on NOT_FOUND, and a room made a second before is often not found yet:
    the call stayed open in 4 of 8 early failures (2026-11-30)."""
    later, never = Ctx(not_found=2), Ctx(not_found=99)
    asyncio.run(main.delete_room(later, "web-1", "key_missing"))
    asyncio.run(main.delete_room(never, "web-1", "key_missing", tries=2))
    assert later.deleted and later.left is None
    assert not never.deleted and never.left == "key_missing"  # the agent leaves: the app sees it go


def test_a_session_that_closes_because_the_person_left_ends_quietly(monkeypatch):
    session, bench = gemini_call(monkeypatch)

    async def close():
        session.fire("close", type("Ev", (), {"error": None, "reason": "participant_disconnected"})())
        await asyncio.gather(*main.ENDING)

    asyncio.run(close())
    assert not any(k == "failure" for k, _ in bench.sent) and not session.ctx.deleted


def test_both_modes_share_the_transcript_and_state_events(monkeypatch):
    session, bench = gemini_call(monkeypatch)
    session.fire("user_input_transcribed", type("Ev", (), {"is_final": True, "transcript": "Namaste, kaise ho?"})())
    session.fire("agent_state_changed", type("Ev", (), {"new_state": "speaking"})())
    kinds = [k for k, _ in bench.sent]
    assert "transcript" in kinds and "agent_state" in kinds
    assert not any(k == "polished" for k in kinds)  # no polish: the speech service is not used


def test_gemini_replies_are_logged_with_text_only_when_text_logging_is_on(monkeypatch, caplog):
    for flag, has_text in (("0", False), ("1", True)):
        monkeypatch.setenv("ORB_LOG_TEXT", flag)
        session, _ = gemini_call(monkeypatch)
        item = type("Item", (), {"role": "assistant", "text_content": "Namaste! Kya baat karein?", "interrupted": False,
                                 "metrics": {}})()
        caplog.clear()

        async def fire():
            session.fire("conversation_item_added", type("Ev", (), {"item": item})())

        with caplog.at_level("INFO", logger="orb.voice"):
            asyncio.run(fire())
        rec = [r for r in caplog.records if r.getMessage() == "Gemini words"]
        assert len(rec) == 1 and rec[0].chars == 25 and (getattr(rec[0], "text", None) is not None) == has_text


def test_tools_run_while_gemini_talks_and_a_turn_ends_after_half_a_second():
    for cfg in ({}, {"gemini_personas": True}, {"gemini_screen": True}):
        o = gemini_live.options(cfg)
        assert o["tool_behavior"].name == "NON_BLOCKING" and o["tool_response_scheduling"].name == "WHEN_IDLE"
    vad = gemini_live.options({})["realtime_input_config"].automatic_activity_detection
    assert vad.silence_duration_ms == 500  # Google recommends 500 to 800 ms
    assert gemini_live.provider_tools({}) == []


def connect_config(monkeypatch, model, names):
    from livekit.agents import function_tool

    monkeypatch.setenv("GOOGLE_API_KEY", "fake-key-for-the-test")
    m = gemini_live.make_model({"gemini_model": model})
    sess = object.__new__(gemini_live._Session)  # a real one connects to Google
    sess._realtime_model, sess._opts, sess._session_resumption_handle = m, m._opts, None

    def make(name):
        async def fn() -> str:
            """A tool."""
            return ""
        return function_tool(fn, name=name)

    sess._tools = llm.ToolContext([make(n) for n in names])
    return {f.name: f.behavior.name for t in sess._build_connect_config().tools for f in t.function_declarations}


def test_gemini_waits_only_for_the_screens_text_and_the_persona_note(monkeypatch):
    names = ["read_screen", gemini.PERSONA_TOOL, "mark", "explain", "erase"]
    assert connect_config(monkeypatch, "gemini-3.8-live", names) == {
        "read_screen": "BLOCKING", gemini.PERSONA_TOOL: "BLOCKING", "mark": "NON_BLOCKING",
        "explain": "NON_BLOCKING", "erase": "NON_BLOCKING"}
    # the extended-thinking model refuses a blocking tool
    assert set(connect_config(monkeypatch, "gemini-3.8-live-extended-thinking", names).values()) == {"NON_BLOCKING"}


def test_screen_frames_are_encoded_off_the_event_loop(monkeypatch):
    from livekit import rtc

    monkeypatch.setenv("GOOGLE_API_KEY", "fake-key-for-the-test")
    m = gemini_live.make_model({})
    sess = object.__new__(gemini_live._Session)
    sess._opts, sent = m._opts, []
    sess._send_client_event = sent.append
    frame = rtc.VideoFrame(64, 48, rtc.VideoBufferType.RGBA, bytes(64 * 48 * 4))

    async def go():
        sess.push_video(frame)
        assert sent == []  # not yet: the encoding runs in a thread
        for _ in range(100):
            if sent:
                break
            await asyncio.sleep(0.01)

    asyncio.run(go())
    assert len(sent) == 1 and sent[0].video.mime_type == "image/jpeg" and sent[0].video.data[:2] == b"\xff\xd8"


def test_a_call_with_both_switches_has_both_tools_and_their_rules(monkeypatch):
    session, bench = gemini_call(monkeypatch, cfg={"voice_mode": "gemini-live", "gemini_personas": True,
                                                   "gemini_search": True})
    agent = session.started[1]
    assert {t.id for t in agent.tools} == {gemini.PERSONA_TOOL, "gemini_google_search"}
    assert agent.instructions == gemini.PERSONA_RULES + "\n" + "orb rules" + gemini.SEARCH_RULES  # the persona rule first
    assert bench.sent[-1][1]["personas"] is True and bench.sent[-1][1]["search"] is True
    assert FakeSession.drains == [session.kwargs["llm"].turns.drain]  # the last turn is sent before the client closes


def test_a_call_without_the_switches_has_no_tools_and_the_same_prompt(monkeypatch):
    session, bench = gemini_call(monkeypatch)
    assert session.started[1].tools == [] and session.started[1].instructions == "orb rules"
    assert session.kwargs["llm"].turns.personas is False  # each turn is still logged


def test_the_model_tells_the_turn_log_of_searches_and_cancelled_tool_calls(monkeypatch):
    monkeypatch.setenv("GOOGLE_API_KEY", "fake-key-for-the-test")
    seen = []
    turns = type("T", (), {"searched": lambda self, g: seen.append(g.web_search_queries),
                           "cancel": lambda self: seen.append("cancel")})()
    model = gemini_live.make_model({}, turns)
    assert type(model).session is not type(model).__mro__[1].session  # each call's session is the _Session below
    sess = object.__new__(gemini_live._Session)  # a real one connects to Google
    sess._realtime_model, sess._current_generation, sess._rejected_tool_calls = model, None, 0
    sess._handle_server_content(types.LiveServerContent(grounding_metadata=types.GroundingMetadata(
        web_search_queries=["new James Bond"])))
    sess._handle_tool_call_cancellation(types.LiveServerToolCallCancellation(ids=["fc_1"]))
    assert seen == [["new James Bond"], "cancel"]


def test_the_plugin_still_has_the_private_methods_that_the_model_overrides(monkeypatch):
    import inspect

    from livekit.plugins.google.realtime import realtime_api

    params = lambda cls, name: list(inspect.signature(getattr(cls, name)).parameters.values())
    for name in ("_handle_server_content", "_handle_tool_call_cancellation"):
        assert params(realtime_api.RealtimeSession, name) == params(gemini_live._Session, name)
    assert params(realtime_api.RealtimeModel, "session") == params(gemini_live.Model, "session")
    monkeypatch.setenv("GOOGLE_API_KEY", "fake-key-for-the-test")
    assert isinstance(gemini_live.make_model({})._sessions, realtime_api.weakref.WeakSet)


def test_a_call_with_the_screen_takes_its_video_and_has_the_screen_tools_and_rules(monkeypatch):
    session, bench = gemini_call(monkeypatch, cfg={"voice_mode": "gemini-live", "gemini_screen": True,
                                                   "gemini_search": True})
    agent = session.started[1]
    assert {t.id for t in agent.tools} == {"gemini_google_search", "read_screen", "mark", "explain", "revise", "erase", "undo"}
    assert agent.instructions == "orb rules" + gemini.SEARCH_RULES + gemini.SCREEN_RULES
    assert session.room_options.video_input is True and bench.sent[-1][1]["screen"] is True


def test_a_call_without_the_screen_takes_no_video(monkeypatch):
    session, bench = gemini_call(monkeypatch)
    assert not isinstance(session.room_options, main.room_io.RoomOptions) and bench.sent[-1][1]["screen"] is False


def test_the_local_vad_only_watches_the_person(monkeypatch):
    vad = object()
    session, _ = gemini_call(monkeypatch, vad=vad)
    k = session.kwargs
    assert k["vad"] is vad and k["turn_handling"]["turn_detection"] == "realtime_llm"  # Gemini keeps the turns
    assert k["turn_handling"]["interruption"]["resume_false_interruption"] is False  # the VAD never pauses Gemini
    sampler = k["video_sampler"]
    assert (sampler.speaking_fps, sampler.silent_fps) == (1.0, 0.0)  # the screen goes only while the person talks


def test_livekit_accepts_the_observer_and_keeps_the_models_turns(monkeypatch):
    from livekit.plugins import silero

    monkeypatch.setenv("GOOGLE_API_KEY", "fake-key-for-the-test")

    async def make():
        return main.AgentSession(llm=gemini_live.make_model({}), **main.observer(silero.VAD.load()))

    session = asyncio.run(make())
    assert session.turn_detection == "realtime_llm"
    assert session.options.interruption["resume_false_interruption"] is False
    assert "mode" not in session.options.interruption or session.options.interruption["mode"] != "adaptive"


def test_a_turn_writes_one_timing_line_with_the_tools_and_tokens(monkeypatch, caplog):
    caplog.set_level("INFO", logger="orb.voice")
    session, bench = gemini_call(monkeypatch, cfg={"voice_mode": "gemini-live", "gemini_screen": True}, vad=object())
    ev = lambda **kw: type("Ev", (), kw)()
    session.fire("user_state_changed", ev(new_state="speaking", created_at=100.0))
    session.fire("user_state_changed", ev(new_state="listening", created_at=102.0))
    session.fire("metrics_collected", ev(metrics=type("M", (), {"model_dump": lambda self, **k: {
        "type": "realtime_model_metrics", "input_tokens": 3000, "output_tokens": 20,
        "input_token_details": {"image_tokens": 2000, "audio_tokens": 800}}})()))
    session.fire("agent_state_changed", ev(new_state="speaking", created_at=102.9))
    item = type("Item", (), {"role": "assistant", "text_content": "Here.", "interrupted": False, "metrics": {}})()

    async def reply():  # the turn log posts the reply in a task
        session.fire("conversation_item_added", ev(item=item))

    asyncio.run(reply())
    timing = [r for r in caplog.records if r.getMessage() == "turn timing"]
    assert len(timing) == 1 and timing[0].wait_ms == 900 + round(main.Settings.vad_min_silence * 1000)
    assert timing[0].in_image == 2000 and timing[0].in_tokens == 3000
    assert any(k == "turn_timing" for k, _ in bench.sent)
    metrics = [r for r in caplog.records if r.getMessage() == "metrics"]
    assert metrics and metrics[0].in_image_tokens == 2000  # the token details reach the log


def test_a_failed_drawing_is_said_in_a_reply_of_its_own(monkeypatch):
    session, _ = gemini_call(monkeypatch, cfg={"voice_mode": "gemini-live", "gemini_screen": True})
    screen = next(d.__self__ for d in FakeSession.drains if getattr(d, "__name__", "") == "drain"
                  and hasattr(d.__self__, "on_failure"))
    screen.on_failure("mark", '{"found": false, "why": "Nothing like the Export button is on the screen."}')
    assert session.replies == ["Your mark on the person's screen did not work: Nothing like the Export button is on "
                               "the screen. Tell them in a few words; do not retry."]


class FakeLive:
    """client.aio.live: connect fails with the errors given, one per try, then opens."""

    def __init__(self, errors):
        self.errors, self.configs = list(errors), []

    def connect(self, *, model, config):
        live = self

        class Connect:
            async def __aenter__(self):
                live.configs.append(config)
                if live.errors:
                    raise live.errors.pop(0)
                return "socket"

            async def __aexit__(self, *exc):
                return False

        return Connect()


def patient(errors, handle="h1", monkeypatch=None):
    live = FakeLive(errors)
    sess = NS(_session_resumption_handle=handle, _resumption_chat_ctx="ctx", connects=0,
              _build_connect_config=lambda: f"config(handle={sess._session_resumption_handle})")
    links = []
    return gemini_live._PatientLive(live, sess, links.append), live, sess, links


ALREADY = Exception("1008 None. BidiGenerateContent session is already connected to an existing client")


def test_a_resume_refused_as_already_connected_waits_and_tries_again(monkeypatch):
    """After a drop Google holds the old socket for about a second; the plugin's reconnect 0.1 s later was refused
    with 1008 and the call died (2026-11-29). A refused connect is now tried again after a short wait."""
    monkeypatch.setattr(gemini_live, "BACKOFF", (0.01, 0.01, 0.01))
    p, live, sess, links = patient([ALREADY, ALREADY])
    sess.connects = 1  # a reconnect, not the call's first connect

    async def go():
        async with p.connect(model="m", config="config(handle=h1)") as socket:
            return socket

    assert asyncio.run(go()) == "socket" and len(live.configs) == 3
    assert links == ["reconnecting", "recovered"] and sess._session_resumption_handle == "h1"


def test_a_handle_that_stays_refused_is_dropped_and_the_history_is_sent_again(monkeypatch):
    monkeypatch.setattr(gemini_live, "BACKOFF", (0.01, 0.01))
    p, live, sess, _ = patient([ALREADY, ALREADY, ALREADY])

    async def go():
        async with p.connect(model="m", config="config(handle=h1)") as socket:
            return socket

    assert asyncio.run(go()) == "socket"
    assert sess._session_resumption_handle is None and sess._resumption_chat_ctx is None
    assert live.configs[-1] == "config(handle=None)"  # without the handle the plugin sends the chat again


def test_other_connect_errors_are_not_retried_here(monkeypatch):
    p, live, _, links = patient([Exception("1008 policy violation: model not found")])

    async def go():
        async with p.connect(model="m", config="c"):
            pass

    with pytest.raises(Exception, match="model not found"):
        asyncio.run(go())
    assert len(live.configs) == 1 and links == []


def test_the_first_connect_of_a_call_sends_no_status():
    p, _, _, links = patient([])

    async def go():
        async with p.connect(model="m", config="c"):
            pass

    asyncio.run(go())
    assert links == []


def test_back_after_a_drop_mid_turn_orb_asks_the_person_to_say_it_again(monkeypatch):
    """A drop while the person spoke lost their words: no turn, no reply, a silent call (2026-11-30, 1 of 4 drops).
    Back after a drop with the person's turn unanswered, orb says so and asks again; between turns it says nothing."""
    session, bench = gemini_call(monkeypatch)
    link = session.kwargs["llm"].on_link
    drop = llm.RealtimeModelError(timestamp=0.0, label="gemini", error=Exception("1006 abnormal closure"),
                                  recoverable=True)

    def statuses():
        return [d["code"] for k, d in bench.sent if k == "status"]

    session.fire("user_state_changed", NS(new_state="speaking", created_at=10.0))
    link("reconnecting")
    link("recovered")  # a planned restart (GoAway, new tools): no drop came first, nothing to say
    assert statuses() == [] and getattr(session, "replies", []) == []
    session.fire("error", type("Ev", (), {"error": drop})())
    link("reconnecting")
    link("recovered")
    (asked,) = session.replies
    assert "say it again" in asked and statuses() == ["model_reconnecting", "model_recovered"]
    assert [d["code"] for k, d in bench.sent if k == "failure"] == ["words_lost"]
    session.fire("agent_state_changed", NS(new_state="speaking"))  # orb answered: the turn is over
    session.fire("error", type("Ev", (), {"error": drop})())
    link("reconnecting")
    link("recovered")  # a drop between turns: said as reconnecting, no ask
    assert len(session.replies) == 1 and statuses()[-2:] == ["model_reconnecting", "model_recovered"]

"""Gemini Live (docs/design/gemini-live.md, GL-2): the model options, the plugin's lists, the error messages, and a
call wired with a fake session. No call goes to Google."""
import asyncio
from typing import get_args

import httpx
import pytest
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

    async def start(self, agent, room=None, room_options=None):
        self.started = (room, agent)
        self.room_options = room_options


class FakeBench:
    def __init__(self):
        self.sent = []

    def send(self, kind, **data):
        self.sent.append((kind, data))


class Ctx:
    room = type("Room", (), {"remote_participants": {}})()


def gemini_call(monkeypatch, instructions_status=200, cfg=None):
    monkeypatch.setenv("GOOGLE_API_KEY", "fake-key-for-the-test")
    monkeypatch.setattr(main, "AgentSession", FakeSession)
    FakeSession.made, FakeSession.drains = [], []

    def handler(req):
        return httpx.Response(instructions_status, json={"instructions": "orb rules"})

    bench = FakeBench()

    async def go():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as http:
            s = main.Settings.from_env()
            await main.gemini_call(Ctx(), http, s, "web-1", cfg or {"voice_mode": "gemini-live", "gemini_voice": "Kore"}, bench,
                                   FakeSession.drains)

    asyncio.run(go())
    return FakeSession.made[0], bench


def test_a_gemini_call_uses_only_the_realtime_model_and_the_session_instructions(monkeypatch):
    session, bench = gemini_call(monkeypatch)
    assert set(session.kwargs) == {"llm"}  # no STT, TTS, VAD or turn detector: nothing of the speech service
    assert session.kwargs["llm"].model == "gemini-3.8-live"
    assert session.started[1].instructions == "orb rules"
    kind, data = bench.sent[-1]
    assert kind == "session" and data["tts"] == "gemini" and data["voice"] == "Kore"


def test_a_worker_without_the_key_tells_the_page_and_does_not_crash(monkeypatch):
    monkeypatch.setattr(main, "AgentSession", FakeSession)
    FakeSession.made = []
    bench = FakeBench()

    async def go():
        async with httpx.AsyncClient(transport=httpx.MockTransport(lambda r: httpx.Response(200, json={"instructions": "x"}))) as http:
            monkeypatch.delenv("GOOGLE_API_KEY", raising=False)
            await main.gemini_call(Ctx(), http, main.Settings.from_env(), "web-1", {"voice_mode": "gemini-live"}, bench, [])

    asyncio.run(go())
    assert FakeSession.made == [] and bench.sent == [("error", {"error": bench.sent[0][1]["error"]})]
    assert "no API key in the voice worker" in bench.sent[0][1]["error"]


def test_a_gemini_call_starts_with_the_voice_rules_when_the_agent_service_fails(monkeypatch):
    session, _ = gemini_call(monkeypatch, instructions_status=500)
    assert session.started[1].instructions == gemini.VOICE_RULES.strip()


def test_a_gemini_error_reaches_the_page_once_and_retries_stay_quiet(monkeypatch):
    session, bench = gemini_call(monkeypatch)
    retry = llm.RealtimeModelError(timestamp=0.0, label="gemini", error=Exception("1011 blip"), recoverable=True)
    session.fire("error", type("Ev", (), {"error": retry})())
    fatal = model_error(Exception("API key not valid"))
    for _ in range(2):
        session.fire("error", type("Ev", (), {"error": fatal})())
    errors = [d["error"] for k, d in bench.sent if k == "error"]
    assert len(errors) == 1 and "refused the API key" in errors[0]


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


def test_personas_make_gemini_wait_for_the_note_and_search_adds_google():
    assert gemini_live.options({"gemini_personas": True})["tool_behavior"].name == "BLOCKING"
    assert "tool_behavior" not in gemini_live.options({"gemini_search": True})
    assert gemini_live.options({"gemini_screen": True})["tool_behavior"].name == "BLOCKING"  # it waits for the text
    assert gemini_live.provider_tools({}) == []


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

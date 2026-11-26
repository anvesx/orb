"""Gemini Live: one Google model hears, thinks and speaks (docs/design/gemini-live.md, ticket GL-2).

A session whose config says `voice_mode: gemini-live` gets `AgentSession(llm=RealtimeModel(...))` and nothing else:
no speech service, no orb agent turns, no Ollama. Gemini detects the turns on its server and sends both transcripts,
which LiveKit turns into the page's captions. The instructions are orb's system prompt for the session's topic, from
the agent service. The audio of the call goes to Google: the worker logs that at the start of every such call.
"""
from __future__ import annotations

import asyncio
import logging

import httpx
from google.genai import types
from livekit import rtc
from livekit.agents.utils import images
from livekit.plugins import google
from livekit.plugins.google.realtime import realtime_api

from orb_core import gemini
from orb_voice.screen_tools import READ_TOOL

log = logging.getLogger("orb.voice")

# Hints for the caption of the person's words (gemini-live.md section 9): without them a short sound was captioned in
# Italian or German. Other languages are still detected; the model itself hears the audio, not the caption.
CAPTION_LANGUAGES = ["en-IN", "hi-IN", "gu-IN"]
# The tools whose answer Gemini needs before it can speak (docs/design/voice-latency.md, LAT-2). Every other tool runs
# while Gemini talks. The extended-thinking model takes no blocking tool, so there all of them run that way.
WAITS_FOR = frozenset({gemini.PERSONA_TOOL, READ_TOOL})


async def fetch_instructions(http: httpx.AsyncClient, agent_url: str, sid: str) -> str:
    """The session's system prompt for Gemini (agent service). Raises httpx.HTTPError when the service fails."""
    r = await http.get(f"{agent_url}/v1/sessions/{sid}/instructions", timeout=30.0)  # it may load the topic's source
    r.raise_for_status()
    return r.json()["instructions"]


def options(cfg: dict) -> dict:
    """The RealtimeModel arguments for a session config. Unknown values fall back to the defaults (the agent service
    already refused them, so this happens only with an older session file)."""
    model = cfg.get("gemini_model") if cfg.get("gemini_model") in gemini.MODELS else gemini.DEFAULT_MODEL
    voice = cfg.get("gemini_voice") if cfg.get("gemini_voice") in gemini.VOICES else gemini.DEFAULT_VOICE
    extra = {}
    if model.endswith("-extended-thinking"):  # it refuses a session without a level (1007); the plain model refuses one
        extra["thinking_config"] = types.ThinkingConfig(thinking_level=types.ThinkingLevel.LOW)
    return {
        **extra,
        "model": model,
        "voice": voice,
        # non-blocking unless the tool is in WAITS_FOR (_Session); a result that wants no reply is SILENT, a failure is
        # said once Gemini's current sentence ends
        "tool_behavior": types.Behavior.NON_BLOCKING,
        "tool_response_scheduling": types.FunctionResponseScheduling.WHEN_IDLE,
        # the page shows what each side said: Gemini sends both transcripts
        "input_audio_transcription": types.AudioTranscriptionConfig(language_codes=CAPTION_LANGUAGES),
        "output_audio_transcription": types.AudioTranscriptionConfig(),
        # one connection lasts about 10 minutes and an audio session 15: a sliding window and resumption go past both
        "context_window_compression": types.ContextWindowCompressionConfig(sliding_window=types.SlidingWindow()),
        "session_resumption": types.SessionResumptionConfig(),
        # turns (gemini-live.md section 9): at the default sensitivity a short "Mhm" cut Gemini off mid-sentence. The
        # silence that ends a turn is the low end of Google's recommended 500 to 800 ms (voice-latency.md, LAT-3)
        "realtime_input_config": types.RealtimeInputConfig(automatic_activity_detection=types.AutomaticActivityDetection(
            start_of_speech_sensitivity=types.StartSensitivity.START_SENSITIVITY_LOW,
            prefix_padding_ms=200, silence_duration_ms=500)),
    }


class _Session(realtime_api.RealtimeSession):
    """The plugin's session, plus two server messages that the plugin only logs or drops (Google Search's queries and
    the cancel of a tool call), a blocking behaviour per tool, and the screen's JPEG encoding in a thread."""

    def _build_connect_config(self) -> types.LiveConnectConfig:
        conf = super()._build_connect_config()
        waits = WAITS_FOR if not self._opts.model.endswith("-extended-thinking") else frozenset()
        for tool in conf.tools or []:
            for f in tool.function_declarations or []:
                f.behavior = types.Behavior.BLOCKING if f.name in waits else types.Behavior.NON_BLOCKING
        return conf

    def push_video(self, frame: rtc.VideoFrame) -> None:
        """On the event loop, the encoding blocked audio for about 110 ms a frame (voice-latency.md, LAT-4)."""
        opts = self._opts.image_encode_options or realtime_api.DEFAULT_IMAGE_ENCODE_OPTIONS
        job = asyncio.get_running_loop().run_in_executor(None, images.encode, frame, opts)
        job.add_done_callback(self._send_frame)

    def _send_frame(self, job: asyncio.Future) -> None:
        if job.cancelled() or job.exception() is not None:
            log.warning("screen frame not encoded", extra={"error": str(None if job.cancelled() else job.exception())})
            return
        self._send_client_event(types.LiveClientRealtimeInput(video=types.Blob(data=job.result(),
                                                                               mime_type="image/jpeg")))

    def _handle_server_content(self, server_content: types.LiveServerContent) -> None:
        if server_content.grounding_metadata and self._realtime_model.turns:
            self._realtime_model.turns.searched(server_content.grounding_metadata)
        super()._handle_server_content(server_content)

    def _handle_tool_call_cancellation(self, tool_call_cancellation: types.LiveServerToolCallCancellation) -> None:
        if self._realtime_model.turns:
            self._realtime_model.turns.cancel()
        super()._handle_tool_call_cancellation(tool_call_cancellation)


class Model(google.realtime.RealtimeModel):
    def __init__(self, turns=None, **opts):
        super().__init__(**opts)
        self.turns = turns

    def session(self, *, turn_detection_disabled: bool = False) -> realtime_api.RealtimeSession:
        sess = _Session(self)
        self._sessions.add(sess)
        return sess


def make_model(cfg: dict, turns=None) -> Model:
    """The model of a Gemini Live call. It reads GOOGLE_API_KEY from the environment; nothing connects until the
    session starts. `turns` (GeminiTurns) hears of each search and each cancelled tool call."""
    return Model(turns, **options(cfg))


def provider_tools(cfg: dict) -> list:
    return [google.tools.GoogleSearch()] if cfg.get("gemini_search") else []


def explain(error: object) -> str:
    """A message for the person from a Gemini error (a RealtimeModelError, an exception, or its chain). It never holds
    the key: Google's messages name a key as invalid, they do not repeat it."""
    parts, seen = [], set()
    e = error
    while e is not None and id(e) not in seen:
        seen.add(id(e))
        parts.append(f"{type(e).__name__} {e}")
        e = getattr(e, "error", None) or getattr(e, "__cause__", None) or getattr(e, "__context__", None)
    text = " ".join(parts).lower()
    if "api key is required" in text:  # the plugin's ValueError: the worker's environment has no key
        return (f"Gemini Live has no API key in the voice worker. Set {gemini.KEY} in .env, then restart "
                "scripts/dev.sh.")
    if any(s in text for s in ("api key not valid", "api_key_invalid", "permission_denied", "unauthenticated",
                               " 401", " 403", "invalid api key")):
        return (f"Gemini Live refused the API key. Check {gemini.KEY} in .env (a key of aistudio.google.com), then "
                "restart scripts/dev.sh.")
    if any(s in text for s in ("resource_exhausted", "quota", " 429", "rate limit")):
        return "Gemini Live is over its quota or rate limit for this key. Wait a minute, or check the key's billing."
    if any(s in text for s in ("not found", "not supported", "1008", "policy violation")):
        return ("Gemini Live does not accept this model for this key. Choose gemini-3.8-live, or check that the key "
                "is a Gemini API key.")
    if "thinking level" in text:
        return "Gemini Live refused the model's settings (thinking level). Choose gemini-3.8-live and call again."
    if "1007" in text or "context exhausted" in text:
        return "The Gemini Live conversation got too long. Press New session and call again."
    if any(s in text for s in ("connecterror", "gaierror", "timeout", "connection refused", "network",
                               "name or service not known", "nodename nor servname")):
        return "Gemini Live cannot be reached: check the internet connection, then call again."
    return "Gemini Live stopped with an error. The voice worker log has the details; call again."

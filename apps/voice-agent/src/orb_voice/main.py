"""The orb voice worker on LiveKit Agents.

    python -m orb_voice dev --no-reload --log-level info

It joins every new room on the LiveKit server (automatic dispatch). For each room:
Silero VAD (LiveKit plugin) -> LiveSTT (the speech service: interim words while the person speaks, and a preflight
transcript at each pause) -> LiveKit's turn detector v1-mini (local, on the CPU) -> the orb agent service (the reply)
-> FirstClauseTokenizer -> OrbTTS (Kokoro). The design is in LLD.md.
The VAD and the turn detector are fixed. STT, LLM and TTS are switchable (the bench). Every stage reports timing to
the log and to the room's data channel (topic "orb.bench"), with no words in the log unless ORB_LOG_TEXT=1.
"""
from __future__ import annotations

import asyncio
import json
import logging
import os
import time
from pathlib import Path

import httpx
from livekit import agents, rtc
from livekit import api as lk_api
from livekit.agents import (NOT_GIVEN, Agent, AgentServer, AgentSession, APIConnectOptions, JobContext, JobProcess,
                            inference, llm, room_io, utils)
from livekit.agents import telemetry as lk_telemetry
from livekit.agents import tts as lk_tts
from livekit.agents.voice.agent_session import SessionConnectOptions, VoiceActivityVideoSampler
from livekit.plugins import silero

from orb_core import gemini, telemetry
from orb_core.rooms import session_for
from orb_voice import cascade, failures, faults, gemini_live
from orb_voice.file_tools import FileTools
from orb_voice.brain import BrainLLM
from orb_voice.providers import brain_for
from orb_voice.providers.gemini_speech import Ears, mouth
from orb_voice.config import Settings, check_livekit, load_repo_env
from orb_voice.gemini_turns import GeminiTurns
from orb_voice.screen_tools import CANVAS, READ, ScreenTools
from orb_voice.turn_clock import TurnClock
from orb_voice.plugins import (FirstClauseTokenizer, LiveSTT, OrbLLM, OrbSTT, OrbTTS, TurnTracker, polish_text,
                               stt_engines_info)

log = logging.getLogger("orb.voice")
BENCH_TOPIC = "orb.bench"


def setup(proc: JobProcess) -> None:
    """Once per worker process: the settings and the Silero model."""
    load_repo_env()
    s = Settings.from_env()
    provider = telemetry.start("orb-voice")
    if provider:
        lk_telemetry.set_tracer_provider(provider, allow_pii=telemetry.text_allowed())
    proc.userdata["settings"] = s
    proc.userdata["vad"] = silero.VAD.load(min_speech_duration=s.vad_min_speech, min_silence_duration=s.vad_min_silence,
                                           prefix_padding_duration=s.vad_prefix, activation_threshold=s.vad_threshold)


# LiveKit's worker stops after 16 failed connects, about 7 minutes offline; a Mac is offline or asleep for longer, and
# then orb had no voice until someone restarted it. At most 10 s apart, this keeps trying for months.
LIVEKIT_RETRIES = 1_000_000


def make_server() -> AgentServer:
    load_repo_env()
    check_livekit()
    # the health server binds 127.0.0.1 only (the default is every interface); one process waits warm for the next job
    return AgentServer(setup_fnc=setup, host="127.0.0.1", port=int(os.environ.get("ORB_VOICE_PORT", "8081")),
                       num_idle_processes=1, initialize_process_timeout=60.0, max_retry=LIVEKIT_RETRIES)


server = make_server()


class Bench:
    """Sends small JSON events to the room's data channel, for the bench page. A failed send is only logged."""

    def __init__(self, room: rtc.Room):
        self._room, self._tasks = room, set()

    def send(self, kind: str, **data) -> None:
        if not self._room.isconnected():
            return
        payload = json.dumps({"type": kind, "t": round(time.time(), 3), **data}, default=str)
        task = asyncio.create_task(self._room.local_participant.publish_data(payload, reliable=True, topic=BENCH_TOPIC))
        self._tasks.add(task)
        task.add_done_callback(self._done)

    def _done(self, task: asyncio.Task) -> None:
        self._tasks.discard(task)
        if not task.cancelled() and task.exception() is not None:
            log.debug("bench event not sent: %s", task.exception())

    async def drain(self, timeout: float) -> None:
        """Waits for the events still on their way, such as a failure that must reach the app before the room ends."""
        if self._tasks:
            await asyncio.wait(list(self._tasks), timeout=timeout)


ENDING: set[asyncio.Task] = set()  # calls being ended by a failure
WORDS_LOST = ("The connection dropped for a moment while the person was talking, and you did not hear them. In one "
              "short sentence, say so and ask them to say it again.")


async def end_call(ctx: JobContext, bench: Bench, sid: str, code: str, detail: str = "") -> None:
    """Tells the app why the call ends (contracts/failures.json), then deletes the room, so the app hangs up and says
    so: a session that died while its room lived on was a silent call for about 5 minutes (2026-11-29). It connects
    first: a failure before the session started was sent to a room not yet connected, and lost."""
    log.error("the call ends on a failure", extra={"session": sid, "code": code, "detail": detail[:300]})
    await ctx.connect()
    failures.send(bench, code, detail)
    await bench.drain(2.0)
    await delete_room(ctx, sid, code)


async def delete_room(ctx: JobContext, sid: str, why: str, tries: int = 4) -> None:
    """Deletes the room and checks that it is gone. A room made a second before may not be found yet by the API,
    and LiveKit's own ctx.delete_room() says nothing on NOT_FOUND: the call stayed open (2026-11-30, 4 of 8 early
    failures). Past the tries the agent leaves, so the app sees it go."""
    t0 = time.perf_counter()
    for attempt in range(1, tries + 1):
        try:
            await ctx.api.room.delete_room(lk_api.DeleteRoomRequest(room=ctx.room.name))
        except Exception as e:  # NOT_FOUND too: the room may only now become visible to the API
            log.info("room delete refused", extra={"session": sid, "try": attempt, "error": f"{type(e).__name__}: {e}"})
        for _ in range(10):  # the server disconnects everyone; the agent's room sees it within a second
            if not ctx.room.isconnected():
                log.info("room deleted", extra={"session": sid, "tries": attempt,
                                                "ms": round((time.perf_counter() - t0) * 1000)})
                return
            await asyncio.sleep(0.1)
    log.warning("room not deleted: the agent leaves it", extra={"session": sid, "tries": tries})
    ctx.shutdown(reason=why)


def end_on_close(ctx: JobContext, session: AgentSession, bench: Bench, sid: str) -> None:
    """A session that closes on an error (retries used up, or an error the plugin can't retry) ends the call."""
    @session.on("close")
    def _closed(ev) -> None:
        if ev.error is None:
            return
        task = asyncio.create_task(end_call(ctx, bench, sid, failures.classify(ev.error), gemini_live.explain(ev.error)))
        ENDING.add(task)
        task.add_done_callback(ENDING.discard)


async def ensure_session(http: httpx.AsyncClient, agent_url: str, sid: str) -> dict:
    """Opens the session when it is missing. Returns its config: the models that the bench chose, or {}."""
    r = await http.put(f"{agent_url}/v1/sessions/{sid}", json={"topic": "Open discussion"}, timeout=30.0)
    if r.status_code != 200:
        raise RuntimeError(f"the agent service did not open session {sid}: HTTP {r.status_code}")
    return r.json().get("config") or {}


def report_stt_load(load: asyncio.Task, bench: Bench, sid: str, engine: str) -> None:
    """Tells the call page while the STT engine loads, so the person waits before speaking, and why it failed.
    The events go after session.start: before it, the room is not connected and the page would miss them."""
    if not load.done():
        bench.send("stt_loading", engine=engine)

    def done(task: asyncio.Task) -> None:
        if task.cancelled():  # the call ended first
            return
        error = task.result()  # OrbSTT.load never raises
        if error:
            log.error("speech-to-text engine did not load", extra={"session": sid, "engine": engine, "error": error})
            bench.send("stt_error", engine=engine, error=error)
        else:
            bench.send("stt_ready", engine=engine)
    load.add_done_callback(done)


def agent_event_logger(sid: str, s: Settings, bench: Bench):
    def on_event(ev: dict) -> None:
        kind, data = ev.get("type"), ev.get("data") or {}
        if kind == "decision":
            log.info("agent decision", extra={"session": sid, "persona": data.get("persona"), "debt": data.get("debt"),
                                              "stage": data.get("stage")})
            bench.send("agent_decision", persona=data.get("persona"), debt=data.get("debt"), stage=data.get("stage"))
        elif kind == "reply":
            timing = data.get("timing") or {}
            log.info("agent reply", extra={"session": sid, "chars": len(data.get("text") or ""), **timing})
            if not data.get("text"):  # the person hears nothing for this turn
                log.warning("agent reply is empty: the LLM wrote no words", extra={"session": sid, **timing})
            bench.send("agent_reply", chars=len(data.get("text") or ""), timing=timing,
                       **({"text": data.get("text")} if s.log_text else {}))
        elif kind == "read":
            bench.send("agent_read", seconds=data.get("seconds"), error=bool(data.get("error")))
        elif kind == "check":
            bench.send("agent_check", debt=data.get("debt"), done=data.get("done"))
    return on_event


@server.rtc_session()
async def entry(ctx: JobContext) -> None:
    s: Settings = ctx.proc.userdata["settings"]
    vad = ctx.proc.userdata["vad"]
    room = ctx.job.room.name
    sid = session_for(room)
    t0 = time.perf_counter()
    telemetry.keep_local()
    http = httpx.AsyncClient(limits=httpx.Limits(max_keepalive_connections=8))
    drains: list = []  # posts still on their way at hang-up, such as the last Gemini turn

    async def close() -> None:  # in order: LiveKit runs all shutdown callbacks at once
        await asyncio.gather(*(d() for d in drains))
        await http.aclose()
        await asyncio.to_thread(telemetry.flush)

    ctx.add_shutdown_callback(close)
    bench = Bench(ctx.room)
    await faults.read(ctx)
    try:
        if faults.current == "service_down":
            raise httpx.ConnectError("fault: the agent service did not answer")
        cfg = await ensure_session(http, s.agent_url, sid)
    except Exception as e:  # the agent service is down: without the session there is no call to have
        await end_call(ctx, bench, sid, "service_down", f"{type(e).__name__}: {e}")
        return
    if cfg.get("voice_mode") == "gemini-live":
        await gemini_call(ctx, http, s, sid, cfg, bench, drains, vad)
        return
    if cfg.get("voice_mode") == "cascade":
        await cascade_call(ctx, http, s, sid, cfg, bench, drains, vad)
        return
    stt_engine = cfg.get("stt_engine") or s.stt_engine
    cloud_engines, default_stt = await stt_engines_info(http, s.speech_url)
    stt_name = stt_engine or default_stt or "default"
    # the interim words come from a cheap engine; the final engine hears each piece once (decision 0012)
    interim_name = s.stt_interim_engine
    is_cloud = stt_name in cloud_engines
    # a cloud STT bills each call for the whole piece that it hears: fewer interim calls, and no silent warm-up call
    interim_every = max(s.interim_every, s.cloud_interim_every) if interim_name in cloud_engines else s.interim_every
    for name in {stt_name, interim_name} & cloud_engines:
        log.warning("the speech-to-text engine is a cloud service: the audio of this call goes to it",
                    extra={"session": sid, "engine": name})
    tts_opts = {"engine": cfg.get("tts_engine", ""), "voice": cfg.get("tts_voice") or s.tts_voice,
                "style": cfg.get("tts_style", ""), "lang": cfg.get("tts_lang", "")}
    log.info("agent session ready", extra={"session": sid, "ms": round((time.perf_counter() - t0) * 1000),
                                           "stt": stt_name, "stt_interim": interim_name,
                                           "tts": tts_opts["engine"] or "default"})

    tracker = TurnTracker()
    debug_dir = str(Path(s.debug_audio_dir) / sid) if s.debug_audio_dir else ""
    if debug_dir:
        log.warning("debug audio is on: every transcribed piece is saved", extra={"dir": debug_dir})
    batch = OrbSTT(http, s.speech_url, engine=stt_engine, language=s.stt_language, debug_dir=debug_dir,
                   vocabulary=s.stt_vocabulary)
    interim = OrbSTT(http, s.speech_url, engine=interim_name, language=s.stt_language, vocabulary=s.stt_vocabulary)
    session = AgentSession(
        stt=LiveSTT(stt=batch, interim=interim, vad=vad, interim_every=interim_every,
                    preflight_after=s.preflight_after),
        vad=vad,
        llm=OrbLLM(http, s.agent_url, sid, tracker=tracker, on_event=agent_event_logger(sid, s, bench)),
        tts=lk_tts.StreamAdapter(tts=OrbTTS(http, s.speech_url, **tts_opts),
                                 sentence_tokenizer=FirstClauseTokenizer(first_clause=s.first_clause,
                                                                         first_max=s.first_max)),
        turn_handling={
            # local and fixed: in dev mode the default is LiveKit's cloud model
            "turn_detection": inference.TurnDetector(version="v1-mini"),
            "endpointing": {"min_delay": s.min_delay, "max_delay": s.max_delay},
            # "vad", not "adaptive": the adaptive barge-in model is a billed cloud service
            "interruption": {"mode": "vad", "min_duration": s.min_interruption, "min_words": s.min_interruption_words,
                             "false_interruption_timeout": 2.0, "resume_false_interruption": True},
            "preemptive_generation": {"enabled": s.preemptive, "preemptive_tts": s.preemptive_tts},
        },
        conn_options=SessionConnectOptions(llm_conn_options=APIConnectOptions(max_retry=0, timeout=30.0)),
    )

    @session.on("agent_state_changed")
    def _played(ev) -> None:
        if ev.new_state == "speaking":
            tracker.played()

    last_reply = watch(session, bench, sid, s, TurnClock(sid, bench, s.vad_min_silence))  # the agent's last words
    polishing: set[asyncio.Task] = set()

    async def _polish(heard: str) -> None:
        """The polished text replaces the caption of `heard`; the agent keeps the transcript (decision 0013)."""
        try:
            out = await polish_text(http, s.speech_url, heard, context=last_reply["text"], strength=s.polish,
                                    vocabulary=s.stt_vocabulary)
        except httpx.HTTPError as e:
            log.warning("polish failed", extra={"session": sid, "error": type(e).__name__})
            return
        log.info("polish", extra={"session": sid, "applied": out["applied"], "reason": out["reason"], "ms": out["ms"]})
        bench.send("polished", heard=heard, text=out["text"], applied=out["applied"], reason=out["reason"],
                   ms=out["ms"])

    @session.on("user_input_transcribed")
    def _polish_final(ev) -> None:
        if ev.is_final and s.polish != "verbatim" and ev.transcript.strip():
            task = asyncio.create_task(_polish(ev.transcript))
            polishing.add(task)
            task.add_done_callback(polishing.discard)

    @session.on("error")
    def _error(ev) -> None:
        log.error("session error", extra={"session": sid, "error": str(getattr(ev, "error", ev))})
        bench.send("error", error=str(getattr(ev, "error", ev)))

    # a local engine loads now, while the room connects; a cloud one bills the silent call, so it is skipped
    load = None if is_cloud else asyncio.create_task(batch.load())
    end_on_close(ctx, session, bench, sid)
    await session.start(room=ctx.room, agent=Agent(instructions="The orb agent service writes every reply."))
    stt_label = f"{stt_name}{' (cloud)' if is_cloud else ''}, interim {interim_name}"
    bench.send("session", session=sid, stt=stt_label,
               tts=tts_opts["engine"] or "default", voice=tts_opts["voice"] or "default", vad="silero",
               turn="livekit-v1-mini")
    if load:
        report_stt_load(load, bench, sid, stt_name)


def watch(session: AgentSession, bench: Bench, sid: str, s: Settings, clock: TurnClock) -> dict:
    """The handlers that both voice modes share: states, transcripts, metrics, latency (the turn clock). Returns
    {"text"}: the agent's last words, kept up to date."""
    last_reply = {"text": ""}

    @session.on("agent_state_changed")
    def _agent_state(ev) -> None:
        clock.orb(ev.new_state, getattr(ev, "created_at", None) or time.time())
        bench.send("agent_state", state=ev.new_state)

    @session.on("user_state_changed")
    def _user_state(ev) -> None:
        clock.person(ev.new_state, getattr(ev, "created_at", None) or time.time())
        bench.send("user_state", state=ev.new_state)

    @session.on("user_input_transcribed")
    def _transcribed(ev) -> None:
        if ev.is_final:
            clock.heard(getattr(ev, "created_at", None) or time.time())
            log.info("user words", extra={"session": sid, "chars": len(ev.transcript),
                                          **({"text": ev.transcript} if s.log_text else {})})
        bench.send("transcript", final=ev.is_final, text=ev.transcript)

    @session.on("metrics_collected")
    def _metrics(ev) -> None:
        m = ev.metrics.model_dump(mode="json", exclude_none=True)
        if m.get("type") not in ("vad_metrics",):
            log.info("metrics", extra={"session": sid, **flat(m)})
        if m.get("type") in ("realtime_model_metrics", "llm_metrics"):
            clock.usage(m)
        elif m.get("type") == "tts_metrics":
            clock.spoke(m)
        bench.send("metrics", metrics=m)

    @session.on("conversation_item_added")
    def _item(ev) -> None:
        item = ev.item
        if getattr(item, "role", None) == "assistant" and getattr(item, "text_content", None):
            last_reply["text"] = item.text_content
        if getattr(item, "role", None) != "assistant":
            return
        e2e = (getattr(item, "metrics", None) or {}).get("e2e_latency")
        if e2e is not None:
            bench.send("turn_latency", e2e=e2e, interrupted=getattr(item, "interrupted", False))
        clock.replied(getattr(item, "interrupted", False), time.time(), e2e)

    @session.on("agent_false_interruption")
    def _false(ev) -> None:
        log.info("false interruption: the agent resumes", extra={"session": sid})
        bench.send("false_interruption")

    return last_reply


def flat(m: dict) -> dict:
    """A metrics dict as log fields: the token details' numbers lifted to the top ("input_token_details.image_tokens"
    becomes "in_image_tokens")."""
    out = {k: v for k, v in m.items() if not isinstance(v, (dict, list))}
    for key, short in (("input_token_details", "in_"), ("output_token_details", "out_")):
        out |= {short + k: v for k, v in (m.get(key) or {}).items() if isinstance(v, (int, float))}
    return out


def observer(vad) -> dict:
    """The AgentSession arguments with which the local VAD only watches the person (voice-latency.md LAT-1): the model
    keeps the turns and the barge-in, the VAD gives `user_state`, so each turn has a stop time and the screen goes to
    the model only while the person speaks. No pause on overlapping speech: the VAD can never stop the model."""
    return {"vad": vad,
            "turn_handling": {"turn_detection": "realtime_llm",
                              "interruption": {"resume_false_interruption": False,
                                               "false_interruption_timeout": None}},
            "video_sampler": VoiceActivityVideoSampler(speaking_fps=1.0, silent_fps=0.0)}


async def gemini_call(ctx: JobContext, http: httpx.AsyncClient, s: Settings, sid: str, cfg: dict, bench: Bench,
                      drains: list, vad=None) -> None:
    """A Gemini Live call (docs/design/gemini-live.md): one Google model hears, thinks and speaks. The speech service,
    the orb agent's turns and Ollama are not used, so none of their models load."""
    opts = gemini_live.options(cfg)
    log.warning("Gemini Live: the audio of this call goes to Google", extra={"session": sid, "model": opts["model"]})
    try:
        instructions = await gemini_live.fetch_instructions(http, s.agent_url, sid)
    except (httpx.HTTPError, KeyError, ValueError) as e:  # the call still works, with orb's rules only
        log.warning("Gemini Live: no session instructions, the voice rules only", extra={"session": sid, "error": str(e)})
        instructions = gemini.VOICE_RULES.strip()
    instructions = gemini.with_tool_rules(instructions, cfg)
    turns = GeminiTurns(http, s.agent_url, sid, bench, s.log_text, personas=bool(cfg.get("gemini_personas")))
    try:
        if faults.current == "no_key":
            raise ValueError("fault: API key is required")
        live: dict = {}  # the session and its clock, once they exist

        def on_link(state: str) -> None:
            # a planned restart (Google's GoAway, new tools or instructions) reconnects too, with nothing lost and
            # nothing to say; a drop comes first as a recoverable error
            if not live.get("dropped"):
                return
            failures.status(bench, "model_reconnecting" if state == "reconnecting" else "model_recovered")
            if state != "recovered":
                return
            live["dropped"] = False
            clock = live.get("clock")
            # a drop while the person spoke lost their words: no turn formed, and the call went quiet (2026-11-30)
            if clock and clock.started is not None and clock.first_audio is None:
                failures.send(bench, "words_lost")
                live["session"].generate_reply(instructions=WORDS_LOST)

        model = gemini_live.make_model(cfg, turns, on_link=on_link)
        session = AgentSession(llm=model, **(observer(vad) if vad else {}))
    except Exception as e:  # no key in the worker's environment, or a plugin that refuses the options
        await end_call(ctx, bench, sid, failures.classify(e), gemini_live.explain(e))
        return
    clock = TurnClock(sid, bench, s.vad_min_silence if vad else 0.0)
    turns.clock = clock
    live.update(session=session, clock=clock)
    watch(session, bench, sid, s, clock)
    screen = ScreenTools(ctx.room, sid, bench, s.log_text, clock) if cfg.get("gemini_screen") else None
    # the file tools' relay never logs payloads: they hold paths (docs/design/file-reading.md section 8)
    files = FileTools(ScreenTools(ctx.room, sid, bench, False, clock)) if cfg.get("files") else None
    tools = (gemini_live.provider_tools(cfg) + ([turns.tool()] if turns.personas else [])
             + (screen.tools() if screen else []) + (files.tools() if files else []))
    drains.append(turns.drain)
    if screen:
        drains.append(screen.drain)

        def tell(tool: str, answer: str) -> None:  # the drawing tools answered before the app did
            try:
                why = json.loads(answer).get("why") or json.loads(answer).get("error")
            except (ValueError, AttributeError):
                why = None
            session.generate_reply(instructions=f"Your {tool} on the person's screen did not work"
                                                f"{': ' + why.rstrip('.') if why else ''}. Tell them in a few words; do not retry.")

        screen.on_failure = tell

    @session.on("user_input_transcribed")
    def _heard(ev) -> None:
        if ev.is_final:
            turns.hear(ev.transcript)


    @session.on("conversation_item_added")
    def _reply(ev) -> None:  # the orb agent logs its replies; in Gemini Live this is the only place
        item = ev.item
        if getattr(item, "role", None) == "assistant" and getattr(item, "text_content", None):
            log.info("Gemini words", extra={"session": sid, "chars": len(item.text_content),
                                            "interrupted": getattr(item, "interrupted", False),
                                            **({"text": item.text_content} if s.log_text else {})})
            turns.replied(item.text_content, getattr(item, "interrupted", False))

    @session.on("error")
    def _error(ev) -> None:
        err = getattr(ev, "error", ev)
        log.error("Gemini Live error", extra={"session": sid, "recoverable": getattr(err, "recoverable", None),
                                              "error": str(getattr(err, "error", err))})
        if getattr(err, "recoverable", False):  # the plugin reconnects next: on_link says so
            live["dropped"] = True

    end_on_close(ctx, session, bench, sid)  # an error the plugin can't retry closes the session

    # with the screen on, the app's screen track is Gemini's video input (1 frame/s while the person talks, see observer)
    room_options = room_io.RoomOptions(video_input=True) if screen else NOT_GIVEN
    await session.start(room=ctx.room, agent=Agent(instructions=instructions, tools=tools), room_options=room_options)
    if faults.current == "gemini_drop":
        drop = asyncio.create_task(faults.drop_gemini(model))
        drains.append(lambda: asyncio.wait([drop], timeout=0.1))
    if faults.current == "model_error":  # LiveKit's own path for an error the plugin can't retry
        asyncio.get_running_loop().call_later(2.0, session._on_error, llm.RealtimeModelError(
            timestamp=time.time(), label="fault", error=Exception("1006 None. abnormal closure [fault]"),
            recoverable=False))
    bench.send("session", session=sid, stt="gemini (in the model)", llm=opts["model"], tts="gemini",
               voice=opts["voice"], vad="gemini server", turn="gemini server", personas=turns.personas,
               search=bool(cfg.get("gemini_search")), screen=bool(screen))


async def cascade_call(ctx: JobContext, http: httpx.AsyncClient, s: Settings, sid: str, cfg: dict, bench: Bench,
                       drains: list, vad) -> None:
    """A voice core call (docs/design/voice-core.md): Gemini hears, Claude writes what orb says and draws, Gemini
    speaks. No local model loads but Silero and the turn detector."""
    brain_name = cfg.get("brain") or s.brain_model
    log.warning("voice core: the audio goes to Google; the brain is " + brain_name,
                extra={"session": sid, "brain": brain_name})
    try:
        instructions = await gemini_live.fetch_instructions(http, s.agent_url, sid)
    except (httpx.HTTPError, KeyError, ValueError) as e:
        log.warning("voice core: no session instructions, the voice rules only", extra={"session": sid, "error": str(e)})
        instructions = gemini.VOICE_RULES.strip()
    shared = bool(cfg.get("gemini_screen"))
    brain = brain_for(brain_name, instructions + "\n" + cascade.rules(shared))
    opening = asyncio.create_task(brain.open())
    clock = TurnClock(sid, bench, s.vad_min_silence)
    screen = ScreenTools(ctx.room, sid, bench, s.log_text, clock) if shared else None
    # The screen's text (OCR) is read when the person starts speaking and again when they stop, one read at a time;
    # the brain takes the newest one that is done, so it never waits for OCR (0.6 to 1.2 s). The picture comes from
    # the app's screen track, at most a second old (cascade.ScreenView).
    reading: dict = {"task": None, "text": None}
    view = cascade.ScreenView() if screen else None

    def read_screen() -> None:
        if reading["task"] is not None and not reading["task"].done():
            return

        def done(t: asyncio.Task) -> None:
            if not t.cancelled() and t.exception() is None and (text := cascade.screen_text(t.result())):
                reading["text"] = text

        reading["task"] = asyncio.create_task(screen.call(READ, {}, "screen", timed=False))
        reading["task"].add_done_callback(done)

    async def screen_now() -> str | None:
        return reading["text"]

    tracker = TurnTracker()
    thinker = BrainLLM(brain, tracker=tracker, screen=screen_now if screen else None,
                       view=view.changed if view else None, model=brain_name)
    voice = cfg.get("gemini_voice") if cfg.get("gemini_voice") in gemini.VOICES else gemini.DEFAULT_VOICE
    vocabulary = [t.strip() for t in s.stt_vocabulary.split(",") if t.strip()]
    detector = inference.TurnDetector(version="v1-mini")
    session = AgentSession(
        stt=Ears(vocabulary=vocabulary or None),
        vad=vad,
        llm=thinker,
        tts=mouth(voice, first_clause=s.first_clause, first_max=s.first_max),
        use_tts_aligned_transcript=True,  # each line's words reach the app when its audio starts
        turn_handling={
            "turn_detection": detector,  # hands-free; while the key is held the person ends the turn (turn_signal)
            "endpointing": {"min_delay": s.min_delay, "max_delay": s.max_delay},
            "interruption": {"mode": "vad", "min_duration": s.min_interruption, "min_words": s.min_interruption_words,
                             "false_interruption_timeout": 2.0, "resume_false_interruption": True},
            # the early reply is thrown away when the person goes on; its audio would cost a cloud call each time
            "preemptive_generation": {"enabled": s.preemptive, "preemptive_tts": False},
        },
        conn_options=SessionConnectOptions(llm_conn_options=APIConnectOptions(max_retry=0, timeout=30.0)),
    )
    watch(session, bench, sid, s, clock)

    sent: set = set()  # play and cut skip the drawings' queue: a mark still grounding must not hold them back

    def to_app(op: dict) -> None:
        if not screen:
            return
        if op["op"] not in ("play", "cut"):
            screen.draw(op["op"], op)
            return
        task = asyncio.create_task(screen.call(CANVAS, op, op["op"], timed=False))
        sent.add(task)
        task.add_done_callback(sent.discard)

    def tell(tool: str, answer: str) -> None:  # the next message tells the brain; nothing is said mid-reply
        if tool in ("play", "cut"):
            return
        try:
            why = json.loads(answer).get("why") or json.loads(answer).get("error")
        except (ValueError, AttributeError):
            why = None
        thinker.note(f"Your {tool} did not work{': ' + why.rstrip('.') if why else ''}.")

    if screen:
        screen.on_failure = tell
        drains.append(screen.drain)
    drains.append(brain.close)
    if view:
        view.watch(ctx.room)
        drains.append(view.aclose)

    @session.on("user_state_changed")
    def _person(ev) -> None:
        if screen and ev.new_state in ("speaking", "listening"):
            read_screen()

    played: set[str] = set()

    @session.on("agent_state_changed")
    def _speaking(ev) -> None:
        if ev.new_state != "speaking":
            return
        tracker.played()
        handle = session.current_speech
        if handle is None or handle.id in played:  # a resume after a false interruption is the same reply
            return
        played.add(handle.id)
        to_app({"v": 2, "op": "play", "opId": utils.shortuuid("p"), "reply": handle.id})
        handle.add_done_callback(lambda h: h.interrupted and to_app(
            {"v": 2, "op": "cut", "opId": utils.shortuuid("c"), "reply": h.id}))

    failed = {"said": 0}

    @session.on("error")
    def _error(ev) -> None:
        err = getattr(ev, "error", ev)
        log.error("voice core error", extra={"session": sid, "recoverable": getattr(err, "recoverable", None),
                                             "error": str(getattr(err, "error", err))})
        # only the brain's failure is said: when the mouth fails, it can't say anything
        if not getattr(err, "recoverable", True) and getattr(err, "type", "") == "llm_error" and failed["said"] < 3:
            failed["said"] += 1
            session.say("Sorry, I lost that. Could you say it again?", add_to_chat_ctx=False)

    try:
        if faults.current == "brain_fail":
            opening.cancel()
            raise RuntimeError("fault: the brain did not open")
        await asyncio.wait_for(opening, 20)
    except Exception as e:  # no Claude login on this Mac, or the CLI is missing
        await end_call(ctx, bench, sid, "brain_failed", f"orb's brain ({brain_name}) did not start: {type(e).__name__}")
        return
    async def turn(data: rtc.RpcInvocationData) -> str:
        cascade.turn_signal(session, detector, data.payload)
        return "{}"

    agent = cascade.ScriptAgent(instructions, to_app, clock.drew)
    end_on_close(ctx, session, bench, sid)
    await session.start(room=ctx.room, agent=agent)
    ctx.room.local_participant.register_rpc_method(cascade.TURN, turn)  # the room exists once the session started
    bench.send("session", session=sid, stt="gemini (transcribe)", llm=brain_name, tts="gemini",
               voice=voice, vad="silero", turn="livekit v1-mini", screen=bool(screen))


def main() -> None:
    agents.cli.run_app(server)


if __name__ == "__main__":
    main()

"""Joins a voice call the way the app does and checks the worker comes up and answers, with no voice.

    python scripts/join_check.py [--mode cascade] [--agent http://127.0.0.1:8100] [--say "What is two plus two?" [--say ...]]
        [--screen] [--expect-tool explain --max-silence 3] [--fault no_key --expect-failure key_missing]

It makes a session with the voice mode, takes a room token from the agent service, joins as a person, and waits for
the voice agent to join and reach "listening". For the voice core it also calls the worker's `orb.turn` RPC, as the
app does when the key is held. With --say it then speaks that sentence (macOS `say`) the way the app does with the
key held: "hold", the audio, the release ("end"), and it waits for orb to speak back, timing release to first audio.

With --screen the session shares the screen and this script plays the app: it answers the worker's screen read and
canvas RPCs, so the drawing tools run. --expect-tool waits for that canvas op after the sentence and fails when orb
stays quiet longer than --max-silence seconds after it. --fault asks a worker started with ORB_FAULTS=1 to break the
call that way (orb_voice/faults.py, a data message on orb.fault); --expect-failure waits for that failure on the bench channel and for the room to
end. Run it after changing the worker, before a live call: a worker that crashes or stays silent shows up here."""
from __future__ import annotations

import argparse
import asyncio
import json
import subprocess
import sys
import tempfile
import time
import wave
from pathlib import Path

import httpx
from livekit import rtc


RATE = 24000
BENCH = "orb.bench"
SCREEN_TEXT = "Terminal: orb voice worker log. 18:42 user words: What is two plus two? Gemini words: Four."


async def open_mic(room: rtc.Room) -> rtc.AudioSource:
    """One microphone track for the whole call, as the app has."""
    source = rtc.AudioSource(RATE, 1)
    track = rtc.LocalAudioTrack.create_audio_track("mic", source)
    await room.local_participant.publish_track(track, rtc.TrackPublishOptions(source=rtc.TrackSource.SOURCE_MICROPHONE))
    return source


async def speak(source: rtc.AudioSource, text: str) -> None:
    """Plays `text` into the microphone at real time, then a short silence (the app's tail)."""
    with tempfile.TemporaryDirectory() as d:
        path = Path(d) / "say.wav"
        subprocess.run(["say", "-o", str(path), f"--data-format=LEI16@{RATE}", text], check=True)
        with wave.open(str(path)) as w:
            pcm = w.readframes(w.getnframes())
    step = RATE // 50 * 2
    for i in range(0, len(pcm), step):
        chunk = pcm[i:i + step].ljust(step, b"\0")
        await source.capture_frame(rtc.AudioFrame(chunk, RATE, 1, step // 2))
    await source.wait_for_playout()  # capture_frame returns while up to a second is still queued
    for _ in range(15):  # the app keeps the mic open 300 ms after the release
        await source.capture_frame(rtc.AudioFrame(b"\0" * step, RATE, 1, step // 2))
    await source.wait_for_playout()


async def share_screen(room: rtc.Room) -> asyncio.Task:
    """Publishes a still "screen" the way the app shares one, a frame every half second, until cancelled."""
    w, h = 640, 400
    source = rtc.VideoSource(w, h)
    track = rtc.LocalVideoTrack.create_video_track("screen", source)
    await room.local_participant.publish_track(track, rtc.TrackPublishOptions(source=rtc.TrackSource.SOURCE_SCREENSHARE))
    still = rtc.VideoFrame(w, h, rtc.VideoBufferType.RGBA, bytes([30, 30, 34, 255]) * (w * h))

    async def run():
        while True:
            source.capture_frame(still)
            await asyncio.sleep(0.5)

    return asyncio.create_task(run())


class Call:
    """What this fake app saw: the agent's states with their times, the canvas ops, the bench events."""

    def __init__(self) -> None:
        self.agent: rtc.RemoteParticipant | None = None
        self.state = ""
        self.states: list[tuple[float, str]] = []
        self.ops: list[tuple[float, str]] = []
        self.bench: list[dict] = []
        self.joined = asyncio.Event()
        self.gone = asyncio.Event()

    def seen(self, p: rtc.RemoteParticipant) -> None:
        if p.kind != rtc.ParticipantKind.PARTICIPANT_KIND_AGENT:
            return
        self.agent = p
        state = p.attributes.get("lk.agent.state", "")
        if state != self.state:
            self.state = state
            self.states.append((time.perf_counter(), state))
        self.joined.set()

    def spoke_after(self, t: float) -> float | None:
        """When orb was speaking at or after `t` (t itself when it already was), else None."""
        before = [s for at, s in self.states if at <= t]
        if before and before[-1] == "speaking":
            return t
        return next((at for at, s in self.states if at > t and s == "speaking"), None)

    def failure(self) -> dict | None:
        return next((e for e in self.bench if e.get("type") == "failure"), None)


def play_the_app(room: rtc.Room, call: Call) -> None:
    """Answers the worker's screen RPCs the way the app does, so the drawing tools run without a Mac screen."""
    def read(data: rtc.RpcInvocationData) -> str:
        return json.dumps({"text": SCREEN_TEXT, "app": "Terminal"})

    def canvas(data: rtc.RpcInvocationData) -> str:
        op = json.loads(data.payload).get("op", "?")
        call.ops.append((time.perf_counter(), op))
        print(f"canvas op {op!r}")
        return json.dumps({"ok": True, "drawn": op})

    room.local_participant.register_rpc_method("orb.screen.read", read)
    room.local_participant.register_rpc_method("orb.canvas", canvas)


async def check(agent_url: str, mode: str, timeout: float, say: list[str] = (), screen: bool = False, tool: str = "",
                max_silence: float = 3.0, fault: str = "", expect_failure: str = "", personas: bool = False, search: bool = False,
                video: bool = False) -> int:
    config = {"voice_mode": mode, "gemini_screen": screen, "gemini_personas": personas, "gemini_search": search}
    async with httpx.AsyncClient(base_url=agent_url, timeout=15) as http:
        sid = (await http.post("/v1/sessions", json={"topic": "Open discussion", "config": config})).json()["id"]
        t = (await http.post("/v1/voice/token", json={"session_id": sid})).json()
    room = rtc.Room()
    call = Call()

    def data(packet: rtc.DataPacket) -> None:
        if packet.topic == BENCH:
            event = json.loads(packet.data)
            call.bench.append(event)
            if event.get("type") in ("failure", "status"):
                print(f"bench {event.get('type')}: {event.get('code')} {event.get('title', '')!r}")

    room.on("participant_connected", call.seen)
    room.on("participant_attributes_changed", lambda changed, p: call.seen(p))
    room.on("participant_disconnected", lambda p: call.gone.set() if p is call.agent else None)
    room.on("disconnected", lambda reason: call.gone.set())
    room.on("data_received", data)
    room.on("local_track_subscribed", lambda track: print(f"the agent subscribed to our {track.kind} track"))
    t0 = time.perf_counter()
    await room.connect(t["url"], t["token"])
    if screen:
        play_the_app(room, call)
    sharing = None
    if fault:  # until the agent is in: data is not kept for a late joiner
        async def name_the_fault():
            for _ in range(150):
                await room.local_participant.publish_data(fault, reliable=True, topic="orb.fault")
                await asyncio.sleep(0.2)
        naming = asyncio.create_task(name_the_fault())
    for p in room.remote_participants.values():
        call.seen(p)
    try:
        if expect_failure:
            return await failed_as_expected(call, expect_failure, timeout)
        await asyncio.wait_for(call.joined.wait(), timeout)
        while call.state != "listening" and time.perf_counter() - t0 < timeout:
            await asyncio.sleep(0.2)
        print(f"agent joined; state {call.state!r} after {time.perf_counter() - t0:.1f} s")
        if video:  # once the agent is in: a track published before it joined was not subscribed
            sharing = await share_screen(room)
            await asyncio.sleep(1.5)
        if call.state != "listening":
            print("FAIL: the agent never reached listening")
            return 1
        if mode == "cascade":
            answer = await room.local_participant.perform_rpc(destination_identity=call.agent.identity,
                                                              method="orb.turn", payload='{"turn":"hold"}')
            print(f"orb.turn answered {answer!r}")
        mic = await open_mic(room) if say else None
        for k, sentence in enumerate(say):
            if k and mode == "cascade":
                await room.local_participant.perform_rpc(destination_identity=call.agent.identity,
                                                         method="orb.turn", payload='{"turn":"hold"}')
            await speak(mic, sentence)
            released = time.perf_counter()
            if mode == "cascade":
                await room.local_participant.perform_rpc(destination_identity=call.agent.identity,
                                                         method="orb.turn", payload='{"turn":"end"}')
            if tool:
                return await spoke_after_tool(call, tool, released, max_silence)
            while call.state != "speaking" and time.perf_counter() - released < 15:
                await asyncio.sleep(0.05)
            if call.state != "speaking":
                print(f"FAIL: orb did not speak within 15 s of the release (state {call.state!r})")
                return 1
            print(f"orb spoke {time.perf_counter() - released:.2f} s after the release")
            spoke = time.perf_counter()
            while call.state == "speaking" and time.perf_counter() - spoke < 30:  # the whole reply, and its usage
                await asyncio.sleep(0.1)
            await asyncio.sleep(1.0)
        await asyncio.sleep(2)
        if call.agent.identity not in room.remote_participants:
            print("FAIL: the agent left the room")
            return 1
        print("OK")
        return 0
    except asyncio.TimeoutError:
        print(f"FAIL: no voice agent joined within {timeout:.0f} s (see data/logs/voice.log)")
        return 1
    finally:
        if fault:
            naming.cancel()
        if sharing:
            sharing.cancel()
        await room.disconnect()


async def spoke_after_tool(call: Call, tool: str, released: float, max_silence: float) -> int:
    """The tool's canvas op comes within 20 s of the release, and orb speaks within `max_silence` of it."""
    while not any(op == tool for _, op in call.ops) and time.perf_counter() - released < 20:
        await asyncio.sleep(0.05)
    at = next((t for t, op in call.ops if op == tool), None)
    if at is None:
        print(f"FAIL: no {tool!r} canvas op within 20 s of the release (ops {[op for _, op in call.ops]})")
        return 1
    print(f"{tool} came {at - released:.2f} s after the release")
    while call.spoke_after(at) is None and time.perf_counter() - at < max(max_silence, 1.0) + 12:
        await asyncio.sleep(0.05)
    spoke = call.spoke_after(at)
    if spoke is None or spoke - at > max_silence:
        quiet = "never" if spoke is None else f"{spoke - at:.2f} s"
        print(f"FAIL: orb stayed quiet after {tool} (spoke: {quiet}, limit {max_silence:.1f} s)")
        return 1
    print(f"orb spoke {spoke - at:.2f} s after {tool}")
    await asyncio.sleep(12)  # long enough for a second, unwanted reply
    starts = [t for t, s in call.states if s == "speaking" and t > at]  # each a reply that began after the drawing
    replies = len(starts) + (1 if spoke == at else 0)  # plus the one already playing when it came
    if replies > 1:
        print(f"FAIL: orb replied {replies} times to one sentence (states {[s for _, s in call.states]})")
        return 1
    print("OK")
    return 0


async def failed_as_expected(call: Call, code: str, timeout: float) -> int:
    """The worker sends `code` on the bench channel, then the room ends within 5 s: no call left pretending."""
    t0 = time.perf_counter()
    while call.failure() is None and time.perf_counter() - t0 < timeout:
        await asyncio.sleep(0.1)
    failure = call.failure()
    if failure is None:
        print(f"FAIL: no failure within {timeout:.0f} s (agent state {call.state!r})")
        return 1
    if failure.get("code") != code:
        print(f"FAIL: failure {failure.get('code')!r}, expected {code!r}")
        return 1
    try:
        await asyncio.wait_for(call.gone.wait(), 5)
    except asyncio.TimeoutError:
        print("FAIL: the failure came but the call stayed open for 5 s")
        return 1
    print(f"failure {code!r} then the call ended, {time.perf_counter() - t0:.1f} s in")
    print("OK")
    return 0


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--mode", default="cascade")
    p.add_argument("--agent", default="http://127.0.0.1:8100")
    p.add_argument("--timeout", type=float, default=25)
    p.add_argument("--say", action="append", default=[], help="a sentence to speak; give it again for more turns")
    p.add_argument("--screen", action="store_true", help="share the screen; this script answers as the app")
    p.add_argument("--expect-tool", default="", help="a canvas op that must follow --say (needs --screen)")
    p.add_argument("--max-silence", type=float, default=3.0)
    p.add_argument("--fault", default="", help="a fault for a worker started with ORB_FAULTS=1")
    p.add_argument("--expect-failure", default="", help="the failure code the call must end with")
    p.add_argument("--personas", action="store_true", help="Gemini Live asks for orb's persona note each turn")
    p.add_argument("--search", action="store_true", help="Gemini Live may search Google")
    p.add_argument("--video", action="store_true", help="share a still screen track, as the app does (needs --screen)")
    a = p.parse_args()
    sys.exit(asyncio.run(check(a.agent, a.mode, a.timeout, a.say, a.screen or bool(a.expect_tool) or a.video,
                               a.expect_tool, a.max_silence, a.fault, a.expect_failure, a.personas, a.search, a.video)))


if __name__ == "__main__":
    main()

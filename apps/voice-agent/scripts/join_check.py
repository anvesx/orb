"""Joins a voice call the way the app does and checks the worker comes up and answers, with no voice.

    python scripts/join_check.py [--mode cascade] [--agent http://127.0.0.1:8100] [--say "What is two plus two?"]

It makes a session with the voice mode, takes a room token from the agent service, joins as a person, and waits for
the voice agent to join and reach "listening". For the voice core it also calls the worker's `orb.turn` RPC, as the
app does when the key is held. With --say it then speaks that sentence (macOS `say`) the way the app does with the
key held: "hold", the audio, the release ("end"), and it waits for orb to speak back, timing release to first audio.
Run it after changing the worker, before a live call: a worker that crashes or stays silent shows up here."""
from __future__ import annotations

import argparse
import asyncio
import subprocess
import sys
import tempfile
import time
import wave
from pathlib import Path

import httpx
from livekit import rtc


RATE = 24000


async def speak(room: rtc.Room, text: str) -> None:
    """Publishes a microphone track and plays `text` into it at real time, then a short silence (the app's tail)."""
    with tempfile.TemporaryDirectory() as d:
        path = Path(d) / "say.wav"
        subprocess.run(["say", "-o", str(path), f"--data-format=LEI16@{RATE}", text], check=True)
        with wave.open(str(path)) as w:
            pcm = w.readframes(w.getnframes())
    source = rtc.AudioSource(RATE, 1)
    track = rtc.LocalAudioTrack.create_audio_track("mic", source)
    await room.local_participant.publish_track(track, rtc.TrackPublishOptions(source=rtc.TrackSource.SOURCE_MICROPHONE))
    step = RATE // 50 * 2
    for i in range(0, len(pcm), step):
        chunk = pcm[i:i + step].ljust(step, b"\0")
        await source.capture_frame(rtc.AudioFrame(chunk, RATE, 1, step // 2))
    await source.wait_for_playout()  # capture_frame returns while up to a second is still queued
    for _ in range(15):  # the app keeps the mic open 300 ms after the release
        await source.capture_frame(rtc.AudioFrame(b"\0" * step, RATE, 1, step // 2))
    await source.wait_for_playout()


async def check(agent_url: str, mode: str, timeout: float, say: str = "") -> int:
    async with httpx.AsyncClient(base_url=agent_url, timeout=15) as http:
        sid = (await http.post("/v1/sessions", json={"topic": "Open discussion",
                                                     "config": {"voice_mode": mode, "gemini_screen": False}})).json()["id"]
        t = (await http.post("/v1/voice/token", json={"session_id": sid})).json()
    room = rtc.Room()
    joined = asyncio.Event()
    state: dict = {"agent": None, "value": ""}

    def agent_seen(p: rtc.RemoteParticipant) -> None:
        if p.kind == rtc.ParticipantKind.PARTICIPANT_KIND_AGENT:
            state["agent"] = p
            state["value"] = p.attributes.get("lk.agent.state", "")
            joined.set()

    room.on("participant_connected", agent_seen)
    room.on("participant_attributes_changed", lambda changed, p: agent_seen(p))
    t0 = time.perf_counter()
    await room.connect(t["url"], t["token"])
    for p in room.remote_participants.values():
        agent_seen(p)
    try:
        await asyncio.wait_for(joined.wait(), timeout)
        while state["value"] != "listening" and time.perf_counter() - t0 < timeout:
            await asyncio.sleep(0.2)
        print(f"agent joined; state {state['value']!r} after {time.perf_counter() - t0:.1f} s")
        if state["value"] != "listening":
            print("FAIL: the agent never reached listening")
            return 1
        if mode == "cascade":
            answer = await room.local_participant.perform_rpc(destination_identity=state["agent"].identity,
                                                              method="orb.turn", payload='{"turn":"hold"}')
            print(f"orb.turn answered {answer!r}")
        if say:
            await speak(room, say)
            released = time.perf_counter()
            if mode == "cascade":
                await room.local_participant.perform_rpc(destination_identity=state["agent"].identity,
                                                         method="orb.turn", payload='{"turn":"end"}')
            while state["value"] != "speaking" and time.perf_counter() - released < 15:
                await asyncio.sleep(0.05)
            if state["value"] != "speaking":
                print(f"FAIL: orb did not speak within 15 s of the release (state {state['value']!r})")
                return 1
            print(f"orb spoke {time.perf_counter() - released:.2f} s after the release")
        await asyncio.sleep(2)
        if state["agent"].identity not in room.remote_participants:
            print("FAIL: the agent left the room")
            return 1
        print("OK")
        return 0
    except asyncio.TimeoutError:
        print(f"FAIL: no voice agent joined within {timeout:.0f} s (see data/logs/voice.log)")
        return 1
    finally:
        await room.disconnect()


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--mode", default="cascade")
    p.add_argument("--agent", default="http://127.0.0.1:8100")
    p.add_argument("--timeout", type=float, default=25)
    p.add_argument("--say", default="")
    a = p.parse_args()
    sys.exit(asyncio.run(check(a.agent, a.mode, a.timeout, a.say)))


if __name__ == "__main__":
    main()

"""Times each part of the voice core on real services (docs/design/voice-core.md, VC-1). Cloud calls only.

    python scripts/voice_core_bench.py brain [--model haiku] [-n 6]
    python scripts/voice_core_bench.py ears [--clips 10]
    python scripts/voice_core_bench.py mouth [--model gemini-3.1-flash-tts-preview] [-n 6]

brain: one Claude session for the whole run (the Agent SDK on the person's Claude login), then the same questions to
Gemini Flash; time to the first text token and to the end. ears: the Hinglish clips streamed at real time to Gemini's
live transcription; the time from the end of the audio to the final words, and how many English words came back in
Latin script. mouth: Gemini TTS, the time to the first audio frame of one line. Run by hand: it spends real calls."""
from __future__ import annotations

import argparse
import asyncio
import json
import os
import re
import statistics
import time
import wave
from pathlib import Path

import numpy as np

from orb_voice.config import load_repo_env

CLIPS = Path(os.environ.get("ORB_HINGLISH_DIR", Path.home() / "Desktop/voice-agent-research/bench/data/hinglish"))
QUESTIONS = [
    "What's the difference between a mango and an apple?",
    "Explain how a cache sits in front of a database.",
    "Yeh screen pe jo error hai uska matlab kya hai?",
    "Can you give me a quick tip for writing better commit messages?",
    "Mujhe batao recursion kaise kaam karta hai, simple mein.",
    "Why is the sky blue?",
]
SYSTEM = """You are orb, a voice companion on the person's Mac. You speak, so write only what should be said aloud:
short, warm, natural sentences, no markdown, no lists, no emoji. Start with one short sentence of at most eight words.
Reply in the language the person used; for Hindi and Hinglish, write Hindi words in Latin script the way people text.
Answer in two to four sentences unless the person asks for more.
""" + "\n".join(f"Rule {i}: keep sentences under twenty words; never read out symbols or code verbatim." for i in range(40))


def pct(xs: list[float], p: float) -> float:
    xs = sorted(xs)
    return xs[min(len(xs) - 1, round(p * (len(xs) - 1)))]


def summary(name: str, first: list[float], total: list[float] | None = None) -> None:
    line = f"{name}: n={len(first)} first p50={statistics.median(first):.0f} ms p90={pct(first, 0.9):.0f} ms " \
           f"min={min(first):.0f} max={max(first):.0f}"
    if total:
        line += f" | total p50={statistics.median(total):.0f} ms"
    print(line)


async def claude(model: str, n: int) -> None:
    from claude_agent_sdk import AssistantMessage, ClaudeAgentOptions, ClaudeSDKClient, ResultMessage
    from claude_agent_sdk.types import StreamEvent

    opts = ClaudeAgentOptions(model=model, system_prompt=SYSTEM, tools=[], setting_sources=[], max_turns=1,
                              include_partial_messages=True, thinking={"type": "disabled"}, strict_mcp_config=True,
                              mcp_servers={}, plugins=[], skills=[],
                              cwd=os.path.expanduser("~"))
    t0 = time.perf_counter()
    client = ClaudeSDKClient(opts)
    await client.connect()
    print(f"claude {model}: session open in {(time.perf_counter() - t0) * 1000:.0f} ms")
    first, total = [], []
    for q in (QUESTIONS * 3)[:n]:
        t = time.perf_counter()
        await client.query(q)
        got, text, usage = None, "", {}
        async for m in client.receive_response():
            if isinstance(m, StreamEvent):
                ev = m.event
                if ev.get("type") == "content_block_delta" and ev.get("delta", {}).get("type") == "text_delta":
                    got = got or time.perf_counter()
                    text += ev["delta"]["text"]
            elif isinstance(m, ResultMessage):
                usage = m.usage or {}
            elif isinstance(m, AssistantMessage) and not text:
                text = "".join(getattr(b, "text", "") for b in m.content)
        end = time.perf_counter()
        f = ((got or end) - t) * 1000
        first.append(f)
        total.append((end - t) * 1000)
        print(f"  first {f:5.0f} ms total {(end - t) * 1000:5.0f} ms in={usage.get('input_tokens')} "
              f"cache_read={usage.get('cache_read_input_tokens')} cache_write={usage.get('cache_creation_input_tokens')}"
              f" | {text[:70]!r}")
    await client.disconnect()
    summary(f"claude {model}", first, total)


async def gemini_text(model: str, n: int) -> None:
    from google import genai
    from google.genai import types

    client = genai.Client()
    first, total, history = [], [], []
    for q in (QUESTIONS * 3)[:n]:
        history.append(types.Content(role="user", parts=[types.Part(text=q)]))
        t, got, text = time.perf_counter(), None, ""
        stream = await client.aio.models.generate_content_stream(
            model=model, contents=history,
            config=types.GenerateContentConfig(system_instruction=SYSTEM,
                                               thinking_config=types.ThinkingConfig(thinking_level="MINIMAL")))
        async for chunk in stream:
            if chunk.text:
                got = got or time.perf_counter()
                text += chunk.text
        end = time.perf_counter()
        history.append(types.Content(role="model", parts=[types.Part(text=text)]))
        first.append(((got or end) - t) * 1000)
        total.append((end - t) * 1000)
        print(f"  first {first[-1]:5.0f} ms total {total[-1]:5.0f} ms | {text[:70]!r}")
    summary(f"gemini {model}", first, total)


def latin_share(text: str) -> float:
    words = re.findall(r"\w+", text)
    return sum(1 for w in words if re.fullmatch(r"[A-Za-z0-9]+", w)) / max(1, len(words))


async def ears(clips: int, language: str) -> None:
    from livekit import rtc
    from livekit.agents import stt
    from livekit.plugins.google.beta import gemini_stt

    manifest = json.loads((CLIPS / "manifest.json").read_text())[:clips]
    engine = gemini_stt.STT(language=language or None)
    after = []
    for item in manifest:
        with wave.open(str(CLIPS / item["file"])) as w:
            rate, pcm = w.getframerate(), np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16)
        stream = engine.stream()
        finals: list[str] = []
        done = asyncio.Event()

        async def read() -> None:
            async for ev in stream:
                if ev.type == stt.SpeechEventType.FINAL_TRANSCRIPT and ev.alternatives:
                    finals.append(ev.alternatives[0].text)
                    marks["final"] = time.perf_counter()
            done.set()

        marks: dict[str, float] = {}
        reader = asyncio.create_task(read())
        step = rate // 50  # 20 ms frames, pushed at real time
        for i in range(0, len(pcm), step):
            chunk = pcm[i:i + step]
            stream.push_frame(rtc.AudioFrame(chunk.tobytes(), rate, 1, len(chunk)))
            await asyncio.sleep(0.02)
        marks["end"] = time.perf_counter()
        stream.end_input()
        try:
            await asyncio.wait_for(done.wait(), 8)
        except asyncio.TimeoutError:
            pass
        reader.cancel()
        text = " ".join(finals)
        ref_latin = latin_share(item["ref"])
        ms = (marks.get("final", time.perf_counter()) - marks["end"]) * 1000
        after.append(ms)
        print(f"  {item['id']}: final {ms:5.0f} ms after the audio | latin {latin_share(text):.0%} (ref {ref_latin:.0%})"
              f" | {text[:90]!r}")
    summary("ears", after)


async def mouth(model: str, n: int, voice: str) -> None:
    from livekit.plugins.google.beta import gemini_tts

    engine = gemini_tts.TTS(model=model, voice_name=voice)
    first, total = [], []
    lines = ["Mango is a stone fruit, with one big seed.", "Sure, let me show you.",
             "Yeh error ka matlab hai ki file nahi mili.", "A cache answers the request before the database does."]
    for k in range(n):
        t, got = time.perf_counter(), None
        async for _ in engine.synthesize(lines[k % len(lines)]):
            got = got or time.perf_counter()
        end = time.perf_counter()
        first.append(((got or end) - t) * 1000)
        total.append((end - t) * 1000)
        print(f"  first audio {first[-1]:5.0f} ms total {total[-1]:5.0f} ms")
    summary(f"mouth {model}", first, total)


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("part", choices=["brain", "ears", "mouth"])
    p.add_argument("--model", default="")
    p.add_argument("-n", type=int, default=6)
    p.add_argument("--clips", type=int, default=10)
    p.add_argument("--language", default="hi-IN")
    p.add_argument("--voice", default="Kore")
    p.add_argument("--fallback", default="gemini-3.5-flash-lite")
    a = p.parse_args()
    load_repo_env()
    if a.part == "brain":
        asyncio.run(claude(a.model or "haiku", a.n))
        asyncio.run(gemini_text(a.fallback, a.n))
    elif a.part == "ears":
        asyncio.run(ears(a.clips, a.language))
    else:
        asyncio.run(mouth(a.model or "gemini-3.1-flash-tts-preview", a.n, a.voice))


if __name__ == "__main__":
    main()

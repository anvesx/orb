"""Calls the real sketch model N times with the real schema and prints p50 and p90 of the whole call.

    python scripts/sketch_latency.py [-n 20] [--model gemini-3.5-flash-lite] [--model gemini-3.5-flash]

The key comes from the repo .env the way the agent service loads it. Run by hand: it spends real calls."""
from __future__ import annotations

import argparse
import asyncio
import io
import statistics
import sys
import time

from PIL import Image, ImageDraw

from orb_agent import scene, sketch
from orb_agent.providers import google
from orb_core import config

ABOUT = "how a read goes through the cache"
BEATS = ["a request comes in", "the cache answers hits", "misses go to the database"]


def frame() -> bytes:
    img = Image.new("RGB", (1280, 800), "white")
    draw = ImageDraw.Draw(img)
    draw.rectangle((0, 0, 1280, 40), fill="#dddddd")
    for k, line in enumerate(["Caching strategies", "A read first asks the cache for the key.",
                              "On a miss the service reads the database and stores the result.",
                              "Hit rate, latency and eviction policy decide how well it works."]):
        draw.text((60, 90 + k * 60), line, fill="black")
    out = io.BytesIO()
    img.save(out, "JPEG", quality=70)
    return out.getvalue()


def pct(values: list[float], p: float) -> float:
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, round(p * (len(ordered) - 1)))]


async def run(model_name: str, n: int) -> None:
    model = google.make(model_name)
    image = frame()
    body = sketch.SketchIn(about=ABOUT, title="Read path", beats=BEATS, layout="auto")
    times, repaired, failed = [], 0, []
    for _ in range(n):
        t0 = time.perf_counter()
        try:
            _, fixed = await sketch.write(model, body, image)
        except Exception as e:
            failed.append(getattr(e, "detail", str(e)))
            continue
        times.append((time.perf_counter() - t0) * 1000)
        repaired += fixed
    print(f"{model.name}  n={n}  ok={len(times)}  repaired={repaired}  failed={len(failed)}")
    if times:
        print(f"  total ms  p50={pct(times, .5):.0f}  p90={pct(times, .9):.0f}  min={min(times):.0f}  "
              f"max={max(times):.0f}  mean={statistics.mean(times):.0f}")
    for reason in sorted(set(failed)):
        print(f"  failure x{failed.count(reason)}: {reason[:200]}")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("-n", type=int, default=20)
    ap.add_argument("--model", action="append", default=None)
    args = ap.parse_args()
    config.bootstrap()
    if not google.available():
        print(f"{google.KEY} is not set in the environment or the repo .env.", file=sys.stderr)
        return 1
    scene.schema()
    for name in args.model or [google.DEFAULT_MODEL]:
        asyncio.run(run(name, args.n))
    return 0


if __name__ == "__main__":
    sys.exit(main())

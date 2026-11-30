"""Faults on purpose, to prove that a broken call says why and ends (scripts/join_check.py --fault, --expect-failure).

Only a worker started with ORB_FAULTS=1 reads them: the person names one in a data message on the topic `orb.fault`
(a room token can't set its own attributes, rightly), or ORB_FAULT names one for every call (to test the app), and
the call breaks there. Each fault goes through the same
path a real failure takes.
"""
from __future__ import annotations

import asyncio
import os

TOPIC = "orb.fault"
KNOWN = ("service_down", "no_key", "brain_fail", "model_error", "gemini_drop")
current = ""  # this job's fault (one job per process)


def enabled() -> bool:
    return os.environ.get("ORB_FAULTS", "").strip() == "1"


async def read(ctx, wait: float = 2.0) -> str:
    """The fault the person asks for within `wait` seconds of the agent joining, or "" (always "" unless
    ORB_FAULTS=1). The person repeats it until the agent is in: data is not kept for a late joiner."""
    global current
    if not enabled():
        return ""
    heard = asyncio.get_running_loop().create_future()

    def data(packet) -> None:
        if packet.topic == TOPIC and not heard.done():
            heard.set_result(packet.data.decode())

    ctx.room.on("data_received", data)
    await ctx.connect()
    try:
        name = await asyncio.wait_for(heard, wait)
    except TimeoutError:
        name = ""
    finally:
        ctx.room.off("data_received", data)
    name = name or os.environ.get("ORB_FAULT", "").strip()  # every call, for a client that can't name one (the app)
    current = name if name in KNOWN else ""
    return current


async def drop_gemini(model, after: float = 3.0) -> None:
    """Cuts Gemini Live's socket without a goodbye, as a lost connection does (1006): the plugin then resumes, and
    Google may refuse the resume as "already connected"."""
    await asyncio.sleep(after)
    for session in list(model._sessions):
        live = getattr(session, "_active_session", None)
        ws = getattr(live, "_ws", None)
        if ws is not None:
            ws.transport.abort()

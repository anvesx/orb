"""How long each turn took, from the moment the person stopped speaking (docs/design/voice-latency.md, LAT-1).

Every voice mode feeds the same clock from LiveKit's session events, so a speech-to-speech model and a cascaded
STT, LLM and TTS pipeline are compared on one line, `turn timing`, written at each reply:

    wait_ms        the person stopped speaking -> orb's first audio (the number to lower)
    heard_ms       the stop -> the final transcript
    tools          name@start+duration per tool, start after the stop, "!" when it failed
    after_tool_ms  the last tool's answer -> orb's first audio
    in_* / out_tokens  the model's context of the turn by kind, and what it wrote
    brain_ttft_ms, mouth_ttfb_ms  a cascade's brain to its first token and mouth to its first audio (voice-core.md)
    ops, ops_dropped   the drawings the brain wrote in its reply, and the broken ones

The person's stop comes from a VAD event, which fires `silence_s` after the speech ended. A stop while orb speaks
(a barge-in) belongs to the next turn; a tool or transcript that lands after the reply belongs to its own turn, and
is logged apart as `late tool` instead of being counted in the next one.
"""
from __future__ import annotations

import logging

log = logging.getLogger("orb.voice")


def _ms(a: float | None, b: float | None) -> int | None:
    return round((b - a) * 1000) if a is not None and b is not None else None


class TurnClock:
    def __init__(self, sid: str, bench=None, silence_s: float = 0.0):
        self.sid, self.bench, self.silence_s = sid, bench, silence_s
        self.turn = 0
        self.orb_state = "initializing"
        self.stopped: float | None = None
        self.next_stop: float | None = None
        self.began = float("-inf")
        self._reset()

    def _reset(self) -> None:
        self.started: float | None = None
        self.heard_at: float | None = None
        self.first_audio: float | None = None
        self.tools: list[tuple[str, float, int, bool]] = []
        self.pauses = self.overlaps = 0
        self.context: dict = {}
        self.out_tokens = 0
        self.brain_ttft: float | None = None
        self.mouth_ttfb: float | None = None
        self.ops = self.ops_dropped = 0

    def person(self, state: str, at: float) -> None:
        if self.orb_state == "speaking" or self.first_audio is not None:
            # the speakers' echo, a "Mhm" or a barge-in: the model decides; a barge-in's stop starts the next turn
            if state == "speaking":
                self.overlaps += 1
            elif state == "listening":
                self.next_stop = at - self.silence_s
            return
        if state == "speaking":
            if self.stopped is not None and self.first_audio is None:
                self.pauses += 1
            self.started = self.started if self.started is not None else at
            self.stopped = None
        elif state == "listening":
            self.stopped = at - self.silence_s

    def orb(self, state: str, at: float) -> None:
        self.orb_state = state
        if state == "speaking" and self.first_audio is None:
            self.first_audio = at

    def heard(self, at: float) -> None:
        if self.stopped is not None:
            self.heard_at = at

    def tool(self, name: str, started: float, ms: int, ok: bool) -> None:
        if started < self.began:
            log.info("late tool", extra={"session": self.sid, "turn": self.turn, "tool": name, "ms": ms, "ok": ok})
            return
        self.tools.append((name, started, ms, ok))

    def usage(self, m: dict) -> None:
        """One response's metrics (LiveKit's model_dump): a realtime model's or a cascaded LLM's."""
        d = m.get("input_token_details") or {}
        if m.get("type") == "llm_metrics":
            self.context = {"in_tokens": m.get("prompt_tokens"), "in_cached": m.get("prompt_cached_tokens")}
            if self.brain_ttft is None and (m.get("ttft") or 0) > 0:
                self.brain_ttft = m["ttft"]
            self.out_tokens += m.get("completion_tokens") or 0
        else:
            self.context = {"in_tokens": m.get("input_tokens"), "in_audio": d.get("audio_tokens"),
                            "in_image": d.get("image_tokens"), "in_text": d.get("text_tokens"),
                            "in_cached": d.get("cached_tokens")}
            self.out_tokens += m.get("output_tokens") or 0

    def spoke(self, m: dict) -> None:
        """A TTS request's metrics: the first one of the turn is the mouth's first audio."""
        if self.mouth_ttfb is None and (m.get("ttfb") or 0) > 0:
            self.mouth_ttfb = m["ttfb"]

    def drew(self, ops: int, dropped: int) -> None:
        self.ops += ops
        self.ops_dropped += dropped

    def replied(self, interrupted: bool, at: float, e2e_s: float | None = None) -> dict:
        self.turn += 1
        stop = self.stopped
        ends = [s + ms / 1000 for _, s, ms, _ in self.tools if s + ms / 1000 <= (self.first_audio or at)]
        line = {
            "turn": self.turn, "follow_up": stop is None, "interrupted": interrupted,
            "wait_ms": _ms(stop, self.first_audio), "heard_ms": _ms(stop, self.heard_at),
            "speech_ms": _ms(self.started, stop), "reply_ms": _ms(self.first_audio, at),
            "tools": ",".join(f"{n}@{_ms(stop, s) if stop is not None else '?'}+{ms}{'' if ok else '!'}"
                              for n, s, ms, ok in self.tools),
            "after_tool_ms": _ms(max(ends), self.first_audio) if ends else None,
            "pauses": self.pauses, "overlaps": self.overlaps,
            "lk_e2e_ms": round(e2e_s * 1000) if e2e_s is not None else None,
            "in_tokens": None, "in_audio": None, "in_image": None, "in_text": None, "in_cached": None,
            **self.context, "out_tokens": self.out_tokens,
            "brain_ttft_ms": round(self.brain_ttft * 1000) if self.brain_ttft is not None else None,
            "mouth_ttfb_ms": round(self.mouth_ttfb * 1000) if self.mouth_ttfb is not None else None,
            "ops": self.ops, "ops_dropped": self.ops_dropped,
        }
        log.info("turn timing", extra={"session": self.sid, **line})
        if self.bench:
            self.bench.send("turn_timing", **line)
        self.stopped, self.next_stop, self.began = self.next_stop, None, at
        self._reset()
        return line

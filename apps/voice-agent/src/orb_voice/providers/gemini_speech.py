"""Ears and mouth on Gemini (docs/design/voice-core.md section 3).

Ears: Gemini's live transcription with its own silence detection off. The worker says when speech starts and ends:
an activity opens with the first audio after a turn and closes when LiveKit flushes the stream at the turn's end.
Measured: the final words come 0.45 to 0.6 s after the end, against 1.5 s when Gemini waits for silence.
Mouth: Gemini TTS, one request per line, in the voice the person picked.
"""
from __future__ import annotations

import asyncio
import contextlib
import logging
from typing import Any, Callable

from google import genai
from google.genai import types
from livekit import rtc
from livekit.agents import APIConnectionError, APIConnectOptions, LanguageCode, stt, tts
from livekit.agents.types import DEFAULT_API_CONNECT_OPTIONS, NOT_GIVEN, NotGivenOr
from livekit.plugins.google.beta import gemini_tts

from orb_voice.plugins import FirstClauseTokenizer

log = logging.getLogger("orb.voice")
EARS_MODEL = "gemini-3.5-transcribe-live"
MOUTH_MODEL = "gemini-3.8-flash-tts"
RATE = 16000
SETTLE = 1.5  # s: the longest wait for the last activity's words before the next activity starts


def _live_connect(model: str, config: types.LiveConnectConfig):
    return genai.Client().aio.live.connect(model=model, config=config)


class Ears(stt.STT):
    def __init__(self, *, model: str = EARS_MODEL, vocabulary: list[str] | None = None,
                 connect: Callable[..., Any] = _live_connect):
        super().__init__(capabilities=stt.STTCapabilities(streaming=True, interim_results=True,
                                                          offline_recognize=False, manual_flush=True))
        self._model, self._vocabulary, self._connect = model, vocabulary, connect

    @property
    def model(self) -> str:
        return self._model

    @property
    def provider(self) -> str:
        return "Gemini"

    def config(self) -> types.LiveConnectConfig:
        return types.LiveConnectConfig(
            response_modalities=["TEXT"],
            input_audio_transcription=types.AudioTranscriptionConfig(custom_vocabulary=self._vocabulary or None),
            realtime_input_config=types.RealtimeInputConfig(
                automatic_activity_detection=types.AutomaticActivityDetection(disabled=True)))

    def stream(self, *, language: NotGivenOr[str] = NOT_GIVEN,
               conn_options: APIConnectOptions = DEFAULT_API_CONNECT_OPTIONS) -> stt.RecognizeStream:
        return _EarsStream(stt=self, conn_options=conn_options)

    async def _recognize_impl(self, buffer, *, language=NOT_GIVEN, conn_options=DEFAULT_API_CONNECT_OPTIONS):
        raise NotImplementedError("the ears only stream")


class _EarsStream(stt.RecognizeStream):
    def __init__(self, *, stt: Ears, conn_options: APIConnectOptions):
        super().__init__(stt=stt, conn_options=conn_options, sample_rate=RATE)
        self._ears = stt
        self._closing = False  # the input ended: the next completed activity is the last
        # A new activity that starts before the last one's words arrive loses those words (measured), so the next
        # activity waits for them; its audio waits in the input channel meanwhile.
        self._settled = asyncio.Event()
        self._settled.set()

    async def _run(self) -> None:
        """One live session. Any failure, or the provider closing the session while the call goes on, is a retryable
        connection error, so LiveKit opens a new session: a stream that ends quietly would leave the call deaf."""
        self._settled.set()
        try:
            async with self._ears._connect(model=self._ears._model, config=self._ears.config()) as session:
                send = asyncio.create_task(self._send(session))
                receive = asyncio.create_task(self._receive(session))
                try:
                    await asyncio.wait([send, receive], return_when=asyncio.FIRST_COMPLETED)
                    if send.done() and not send.exception() and self._closing and not receive.done():
                        await asyncio.wait([receive], timeout=2.0)  # the last activity's words
                    closed_early = receive.done() and not send.done()
                finally:
                    for t in (send, receive):
                        t.cancel()
                    await asyncio.gather(send, receive, return_exceptions=True)
                for t in (send, receive):
                    if not t.cancelled() and t.exception():
                        raise t.exception()
                if closed_early:
                    raise APIConnectionError("ears: the session closed", retryable=True)
        except (APIConnectionError, asyncio.CancelledError):
            raise
        except Exception as e:
            raise APIConnectionError(f"ears: {type(e).__name__}", retryable=True) from None

    async def _send(self, session) -> None:
        active = False
        async for data in self._input_ch:
            if isinstance(data, rtc.AudioFrame):
                if not active:
                    with contextlib.suppress(asyncio.TimeoutError):
                        await asyncio.wait_for(self._settled.wait(), SETTLE)
                    await session.send_realtime_input(activity_start=types.ActivityStart())
                    active = True
                await session.send_realtime_input(audio=types.Blob(data=data.data.tobytes(),
                                                                   mime_type=f"audio/pcm;rate={RATE}"))
            elif isinstance(data, self._FlushSentinel) and active:
                self._settled.clear()
                await session.send_realtime_input(activity_end=types.ActivityEnd())
                active = False
        self._closing = active
        if active:
            await session.send_realtime_input(activity_end=types.ActivityEnd())

    async def _receive(self, session) -> None:
        while True:
            pending = ""
            async for m in session.receive():
                sc = getattr(m, "server_content", None)
                if not sc:
                    continue
                if (interim := sc.interim_input_transcription) and (text := (interim.text or "").strip()):
                    pending = text
                    self._emit(stt.SpeechEventType.INTERIM_TRANSCRIPT, text, interim.language_code)
                if (final := sc.input_transcription) and (text := (final.text or "").strip()):
                    pending = ""
                    self._emit(stt.SpeechEventType.FINAL_TRANSCRIPT, text, final.language_code)
                if getattr(sc, "generation_complete", None) or getattr(sc, "turn_complete", None):
                    if pending:  # an activity that gave only interims
                        self._emit(stt.SpeechEventType.FINAL_TRANSCRIPT, pending, None)
                        pending = ""
                    self._settled.set()
                    if self._closing:
                        return

    def _emit(self, kind: stt.SpeechEventType, text: str, language: str | None) -> None:
        lang = LanguageCode(language or "en")
        self._event_ch.send_nowait(stt.SpeechEvent(type=kind, alternatives=[
            stt.SpeechData(language=lang, text=text, confidence=1.0)]))


def mouth(voice: str, *, model: str = MOUTH_MODEL, first_clause: int = 30, first_max: int = 60) -> tts.TTS:
    """Gemini TTS, one request per line; the first line is cut short so orb starts speaking sooner."""
    return tts.StreamAdapter(tts=gemini_tts.TTS(model=model, voice_name=voice),
                             sentence_tokenizer=FirstClauseTokenizer(first_clause=first_clause, first_max=first_max))

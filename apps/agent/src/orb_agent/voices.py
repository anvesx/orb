"""The voices the app can offer and a spoken sample of each (docs/design/notch-ui.md section 5).

`VoiceCatalog` is provider-neutral: a list of voices and a way to make one sample. `Samples` keeps each sample as a WAV
file, so a voice is made once. The Gemini adapter is the only part that knows Gemini.
"""
from __future__ import annotations

import asyncio
import io
import logging
import os
import wave
from dataclasses import dataclass
from pathlib import Path
from typing import Protocol

from fastapi import APIRouter, HTTPException
from fastapi.responses import Response

from .providers import ProviderError

log = logging.getLogger("orb.agent")

SENTENCE = "Hi, I'm orb. I can see your screen and talk you through it."
RATE = 24000


@dataclass(frozen=True)
class Voice:
    id: str
    name: str
    tone: str
    gender: str


class NoKey(Exception):
    """The provider has no key, so no sample can be made."""


class VoiceCatalog(Protocol):
    provider: str
    default: str

    def voices(self) -> list[Voice]: ...

    def available(self) -> bool: ...

    async def sample(self, voice_id: str) -> bytes:
        """One WAV of SENTENCE. Raises NoKey, or ProviderError when the model fails."""


def wav(pcm: bytes, rate: int = RATE) -> bytes:
    out = io.BytesIO()
    with wave.open(out, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(pcm)
    return out.getvalue()


# Google's Firebase Live API table: tone and gender of each voice.
GEMINI_VOICES = (
    ("Achernar", "Soft", "female"), ("Aoede", "Breezy", "female"), ("Autonoe", "Bright", "female"),
    ("Callirrhoe", "Easy-going", "female"), ("Despina", "Smooth", "female"), ("Erinome", "Clear", "female"),
    ("Gacrux", "Mature", "female"), ("Kore", "Firm", "female"), ("Laomedeia", "Upbeat", "female"),
    ("Leda", "Youthful", "female"), ("Pulcherrima", "Forward", "female"), ("Sulafat", "Warm", "female"),
    ("Vindemiatrix", "Gentle", "female"), ("Zephyr", "Bright", "female"),
    ("Achird", "Friendly", "male"), ("Algenib", "Gravelly", "male"), ("Algieba", "Smooth", "male"),
    ("Alnilam", "Firm", "male"), ("Charon", "Informative", "male"), ("Enceladus", "Breathy", "male"),
    ("Fenrir", "Excitable", "male"), ("Iapetus", "Clear", "male"), ("Orus", "Firm", "male"),
    ("Puck", "Upbeat", "male"), ("Rasalgethi", "Informative", "male"), ("Sadachbia", "Lively", "male"),
    ("Sadaltager", "Knowledgeable", "male"), ("Schedar", "Even", "male"), ("Umbriel", "Easy-going", "male"),
    ("Zubenelgenubi", "Casual", "male"),
)
GEMINI_KEY = "GOOGLE_API_KEY"
GEMINI_SAMPLE_MODEL = "gemini-3.8-flash-tts"  # the newest flash TTS model that the key lists


class GeminiVoices:
    provider = "gemini"
    default = "Kore"  # orb_core.gemini.DEFAULT_VOICE: the voice a call gets without a choice

    def __init__(self, client=None, env=os.environ):
        self._client = client
        self.env = env

    @property
    def model(self) -> str:
        return self.env.get("ORB_VOICE_SAMPLE_MODEL", "").strip() or GEMINI_SAMPLE_MODEL

    def voices(self) -> list[Voice]:
        return [Voice(name, name, tone, gender) for name, tone, gender in GEMINI_VOICES]

    def available(self) -> bool:
        return self._client is not None or bool(self.env.get(GEMINI_KEY, "").strip())

    async def sample(self, voice_id: str) -> bytes:
        if not self.available():
            raise NoKey()
        from google.genai import types

        if self._client is None:
            from google import genai

            self._client = genai.Client(api_key=self.env[GEMINI_KEY].strip())
        config = types.GenerateContentConfig(
            response_modalities=["AUDIO"],
            speech_config=types.SpeechConfig(voice_config=types.VoiceConfig(
                prebuilt_voice_config=types.PrebuiltVoiceConfig(voice_name=voice_id))))
        try:
            r = await self._client.aio.models.generate_content(model=self.model, contents=SENTENCE, config=config)
            pcm = r.candidates[0].content.parts[0].inline_data.data
        except Exception as e:
            raise ProviderError(f"{type(e).__name__}: {self._clean(str(e))}") from e
        if not pcm:
            raise ProviderError("The speech model returned no audio.")
        return wav(pcm)

    def _clean(self, text: str) -> str:
        key = self.env.get(GEMINI_KEY, "").strip()
        return text.replace(key, "***")[:200] if key else text[:200]


class Samples:
    """A catalog with a folder of WAV files: one sample at a time for each voice, and the file after the first."""

    def __init__(self, catalog: VoiceCatalog, folder: Path):
        self.catalog, self.folder = catalog, Path(folder)
        self.locks: dict[str, asyncio.Lock] = {}

    def path(self, voice_id: str) -> Path:
        return self.folder / f"{self.catalog.provider}-{voice_id}.wav"

    async def get(self, voice_id: str) -> bytes:
        file = self.path(voice_id)
        lock = self.locks.setdefault(voice_id, asyncio.Lock())
        async with lock:
            try:
                return file.read_bytes()
            except OSError:
                pass
            data = await self.catalog.sample(voice_id)
            try:
                self.folder.mkdir(parents=True, exist_ok=True)
                tmp = file.with_suffix(".tmp")
                tmp.write_bytes(data)
                tmp.replace(file)
            except OSError as e:
                log.warning("could not save voice sample %s: %s", file.name, e)
            return data


def router(samples: Samples) -> APIRouter:
    r = APIRouter()
    catalog = samples.catalog

    @r.get("/v1/voices")
    async def voices():
        return {"provider": catalog.provider, "default": catalog.default,
                "voices": [{"id": v.id, "name": v.name, "tone": v.tone, "gender": v.gender,
                            "sample": f"/v1/voices/{v.id}/sample"} for v in catalog.voices()]}

    @r.get("/v1/voices/{voice_id}/sample")
    async def sample(voice_id: str):
        if voice_id not in {v.id for v in catalog.voices()}:
            raise HTTPException(404, f"There is no voice {voice_id[:40]!r}. List them with GET /v1/voices.")
        if not samples.path(voice_id).exists() and not catalog.available():
            raise HTTPException(503, f"No {catalog.provider} key is set, so voice samples cannot be made.")
        try:
            data = await samples.get(voice_id)
        except NoKey:
            raise HTTPException(503, f"No {catalog.provider} key is set, so voice samples cannot be made.")
        except ProviderError as e:
            log.warning("voice sample %s failed: %s", voice_id, e)
            raise HTTPException(502, f"The speech model failed: {e}")
        return Response(data, media_type="audio/wav")

    return r

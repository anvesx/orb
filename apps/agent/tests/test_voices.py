"""The voice catalog and its routes, with a fake speech model. No network."""
import asyncio
from types import SimpleNamespace

import pytest
from fastapi.testclient import TestClient

from orb_core import gemini
from orb_core.agent import SessionStore
from orb_discussion.agent import DiscussionAgent
from orb_agent.providers import ProviderError
from orb_agent.server import create_app
from orb_agent.voices import GeminiVoices, Samples, wav
from test_server import LOCAL, ScriptedReader

PCM = b"\x01\x00" * 2400


class FakeClient:
    def __init__(self, fail=False):
        self.calls, self.fail = [], fail
        self.aio = SimpleNamespace(models=SimpleNamespace(generate_content=self.generate_content))

    async def generate_content(self, model, contents, config):
        self.calls.append((model, config.speech_config.voice_config.prebuilt_voice_config.voice_name))
        await asyncio.sleep(0.05)
        if self.fail:
            raise RuntimeError("boom secret-key-123")
        part = SimpleNamespace(inline_data=SimpleNamespace(data=PCM))
        return SimpleNamespace(candidates=[SimpleNamespace(content=SimpleNamespace(parts=[part]))])


def client(tmp_path, fake=None, env=None):
    catalog = GeminiVoices(client=fake, env={} if env is None else env)
    store = SessionStore({"discussion": DiscussionAgent(ScriptedReader([]))})
    return TestClient(create_app(store, voices=Samples(catalog, tmp_path)), base_url=LOCAL)


def test_catalog():
    voices = GeminiVoices(env={}).voices()
    assert len(voices) == 30
    assert [v.id for v in voices if v.gender == "female"].__len__() == 14
    assert sum(v.gender == "male" for v in voices) == 16
    assert {v.id for v in voices} == set(gemini.VOICES)
    assert GeminiVoices(env={}).default == "Kore"
    assert next(v for v in voices if v.id == "Kore").tone == "Firm"


def test_wav_is_24k_mono():
    data = wav(PCM)
    assert data[:4] == b"RIFF" and data[8:12] == b"WAVE" and len(data) == 44 + len(PCM)


def test_list_route(tmp_path):
    body = client(tmp_path, FakeClient()).get("/v1/voices").json()
    assert set(body) == {"provider", "default", "voices"}
    assert body["provider"] == "gemini" and body["default"] == "Kore" and len(body["voices"]) == 30
    puck = next(v for v in body["voices"] if v["id"] == "Puck")
    assert puck == {"id": "Puck", "name": "Puck", "tone": "Upbeat", "gender": "male", "sample": "/v1/voices/Puck/sample"}


def test_sample_is_made_once_and_cached(tmp_path):
    fake = FakeClient()
    c = client(tmp_path, fake)
    a = c.get("/v1/voices/Puck/sample")
    b = c.get("/v1/voices/Puck/sample")
    assert a.status_code == 200 and a.headers["content-type"] == "audio/wav" and a.content == b.content == wav(PCM)
    assert fake.calls == [("gemini-3.8-flash-tts", "Puck")]
    assert (tmp_path / "gemini-Puck.wav").read_bytes() == wav(PCM)


def test_parallel_requests_make_one_sample(tmp_path):
    fake = FakeClient()
    samples = Samples(GeminiVoices(client=fake, env={}), tmp_path)

    async def both():
        return await asyncio.gather(samples.get("Kore"), samples.get("Kore"))

    a, b = asyncio.run(both())
    assert a == b and len(fake.calls) == 1


def test_model_env_override(tmp_path):
    fake = FakeClient()
    client(tmp_path, fake, {"ORB_VOICE_SAMPLE_MODEL": "other-tts"}).get("/v1/voices/Leda/sample")
    assert fake.calls == [("other-tts", "Leda")]


def test_unknown_voice_404(tmp_path):
    fake = FakeClient()
    r = client(tmp_path, fake).get("/v1/voices/Nobody/sample")
    assert r.status_code == 404 and "error" in r.json() and fake.calls == []


def test_no_key_503(tmp_path):
    r = client(tmp_path).get("/v1/voices/Puck/sample")
    assert r.status_code == 503 and "key" in r.json()["error"]


def test_failure_502_without_the_key(tmp_path):
    c = client(tmp_path, FakeClient(fail=True), {"GOOGLE_API_KEY": "secret-key-123"})
    r = c.get("/v1/voices/Puck/sample")
    assert r.status_code == 502 and "secret-key-123" not in r.text
    assert not list(tmp_path.iterdir())


def test_provider_error_type(tmp_path):
    samples = Samples(GeminiVoices(client=FakeClient(fail=True), env={}), tmp_path)
    with pytest.raises(ProviderError):
        asyncio.run(samples.get("Puck"))

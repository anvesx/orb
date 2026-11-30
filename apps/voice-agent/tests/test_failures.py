"""What goes wrong in a call and what orb says about it (orb_voice/failures.py, contracts/failures.json)."""
import json
from pathlib import Path
from types import SimpleNamespace as NS

import pytest

from orb_voice import failures

CONTRACT = json.loads((Path(__file__).parents[3] / "contracts" / "failures.json").read_text())


def test_the_catalogue_is_the_shared_contract():
    assert failures.FAILURES == {f["code"]: {k: f[k] for k in ("severity", "title", "say", "actions")}
                                 for f in CONTRACT["failures"]}
    assert failures.STATUSES == {s["code"]: s["title"] for s in CONTRACT["statuses"]}
    for f in CONTRACT["failures"]:
        assert len(f["title"].split()) <= 5 and f["severity"] in ("fatal", "degraded")


def err(kind, text):
    return NS(type=kind, error=RuntimeError(text), recoverable=False)


@pytest.mark.parametrize("kind, text, code", [
    ("realtime_model_error", "ValueError: API key is required", "key_missing"),
    ("realtime_model_error", "400 API key not valid. Please pass a valid API key.", "key_rejected"),
    ("realtime_model_error", "1011 RESOURCE_EXHAUSTED: quota", "quota"),
    ("realtime_model_error", "1007 None. context exhausted", "context_full"),
    ("realtime_model_error", "Cannot connect to host: nodename nor servname provided", "network_lost"),
    ("realtime_model_error", "1008 None. BidiGenerateContent session is already connected to an existing client",
     "model_lost"),
    ("realtime_model_error", "1008 policy violation: models/gemini-9 is not found", "model_refused"),
    ("realtime_model_error", "1006 None. abnormal closure [internal]", "model_lost"),
    ("stt_error", "the stream ended", "ears_failed"),
    ("tts_error", "500 internal", "mouth_failed"),
    ("llm_error", "no first token in 5.0 s", "brain_failed"),
    ("stt_error", "429 quota exceeded", "quota"),  # what the person can act on comes first
    (None, "something odd", "voice_failed"),
])
def test_an_error_becomes_the_failure_the_person_can_act_on(kind, text, code):
    assert failures.classify(err(kind, text)) == code


def test_a_failure_goes_to_the_app_with_its_words_and_a_detail_without_the_key():
    sent = []
    bench = NS(send=lambda kind, **data: sent.append((kind, data)))
    failures.send(bench, "key_rejected", "Gemini Live refused the API key.")
    failures.status(bench, "model_reconnecting")
    (kind, data), (skind, sdata) = sent
    assert kind == "failure" and data["code"] == "key_rejected" and data["severity"] == "fatal"
    assert data["say"] == failures.FAILURES["key_rejected"]["say"] and data["actions"] == ["open_settings"]
    assert data["detail"] == "Gemini Live refused the API key."
    assert skind == "status" and sdata == {"code": "model_reconnecting", "title": "Reconnecting…"}
    with pytest.raises(KeyError):
        failures.send(bench, "made_up")

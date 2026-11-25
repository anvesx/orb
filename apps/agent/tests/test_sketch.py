"""POST /v1/sketch and the scene contract (docs/design/drawing-engine.md sections 4.3, 9.3). The model is a fake."""
import base64
import json

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from orb_agent import scene, sketch
from orb_agent.providers import BadAnswer, Jpeg, Text
from orb_core import config

EXAMPLES = json.loads((config.repo_root() / "contracts" / "scene-examples.json").read_text())
SCHEMA = scene.schema()
JPEG = base64.b64encode(b"\xff\xd8\xff\xe0 a frame").decode()
BEATS = ["a request comes in", "the cache answers hits", "misses go to the database"]
CASES = EXAMPLES["valid"]


def spec_of(case) -> scene.DiagramSpec:
    return scene.DiagramSpec.model_validate(case["spec"])


class FakeModel:
    name = "fake:tiny"

    def __init__(self, answer):
        self.answer, self.calls = answer, []

    async def ask(self, parts, schema, *, max_tokens, temperature):
        self.calls.append((parts, schema, max_tokens, temperature))
        if isinstance(self.answer, Exception):
            raise self.answer
        return self.answer


def client(answer):
    model = FakeModel(answer)
    app = FastAPI()
    app.include_router(sketch.router(model))
    return TestClient(app), model


def body(**kw):
    return {"image": JPEG, "about": "how a read goes through the cache", "title": "Read path", "beats": BEATS,
            "layout": "row", "context": "", **kw}


@pytest.mark.parametrize("case", CASES, ids=lambda c: c["name"])
def test_valid_examples_have_no_problems_and_repair_leaves_them_alone(case):
    spec = spec_of(case)
    assert scene.problems(spec, case["beats"]) == []
    assert scene.repair(spec, case["beats"]) == spec


@pytest.mark.parametrize("case", EXAMPLES["invalid"], ids=lambda c: c["name"])
def test_invalid_examples_are_found_and_repaired_as_the_contract_says(case):
    spec = spec_of(case)
    assert scene.problems(spec, case["beats"]), case["why"]
    fixed = scene.repair(spec, case["beats"])
    if case["repaired"] is None:
        assert fixed is None
    else:
        assert fixed == scene.DiagramSpec.model_validate(case["repaired"])
        assert scene.problems(fixed, case["beats"]) == []


def test_the_schema_has_the_shape_every_provider_accepts():
    def walk(node):
        if isinstance(node, dict):
            if node.get("type") == "object":
                assert node["additionalProperties"] is False
                assert set(node["required"]) == set(node["properties"])
            assert not {"minimum", "maximum", "minItems", "maxItems", "minLength", "maxLength", "pattern", "$ref"} & set(node)
            for v in node.values():
                walk(v)
        elif isinstance(node, list):
            for v in node:
                walk(v)

    walk({k: v for k, v in SCHEMA.items() if k != "$schema"})
    assert SCHEMA["properties"]["layout"]["enum"] == list(scene.LAYOUTS)


def test_the_wire_form_uses_from_not_from_underscore():
    wire = spec_of(CASES[0]).wire()
    assert wire == CASES[0]["spec"]


def test_a_valid_answer_comes_back_with_the_model_and_the_timing():
    c, model = client(CASES[0]["spec"])
    r = c.post("/v1/sketch", json=body())
    assert r.status_code == 200
    out = r.json()
    assert out["spec"] == CASES[0]["spec"] and out["provider"] == "fake" and out["model"] == "tiny"
    assert out["repaired"] is False and out["ms"] >= 0
    parts, schema, _, _ = model.calls[0]
    assert isinstance(parts[0], Jpeg) and isinstance(parts[-1], Text)
    assert schema == SCHEMA and "how a read goes through the cache" in parts[-1].text and BEATS[1] in parts[-1].text


def test_no_image_and_a_context_still_make_a_call():
    c, model = client(CASES[0]["spec"])
    assert c.post("/v1/sketch", json=body(image=None, context="Price Total")).status_code == 200
    parts = model.calls[0][0]
    assert len(parts) == 1 and "Price Total" in parts[0].text


@pytest.mark.parametrize("case", EXAMPLES["invalid"], ids=lambda c: c["name"])
def test_every_repairable_answer_is_repaired_and_the_rest_are_422(case):
    c, _ = client(case["spec"])
    r = c.post("/v1/sketch", json=body(beats=BEATS[: case["beats"]] if case["beats"] >= 2 else BEATS))
    if case["repaired"] is None:
        assert r.status_code == 422 and "nodes" in r.json()["detail"]
    else:
        assert r.status_code == 200 and r.json()["spec"] == case["repaired"] and r.json()["repaired"] is True


def test_revise_sends_the_current_spec_and_the_change():
    c, model = client(CASES[0]["spec"])
    r = c.post("/v1/sketch", json=body(previous=CASES[0]["spec"], change="put a CDN before the cache"))
    assert r.status_code == 200
    text = model.calls[0][0][-1].text
    assert "put a CDN before the cache" in text and '"id":"cache"' in text


def test_a_revision_needs_both_halves():
    c, _ = client(CASES[0]["spec"])
    assert c.post("/v1/sketch", json=body(change="x")).status_code == 422
    assert c.post("/v1/sketch", json=body(previous=CASES[0]["spec"])).status_code == 422


def test_no_provider_is_503():
    app = FastAPI()
    app.include_router(sketch.router(None))
    assert TestClient(app).post("/v1/sketch", json=body()).status_code == 503


@pytest.mark.parametrize("failure", [RuntimeError("quota"), BadAnswer("not JSON: 'x'")])
def test_a_provider_failure_is_502_with_the_reason(failure):
    r = client(failure)[0].post("/v1/sketch", json=body())
    assert r.status_code == 502 and str(failure).split(":")[0] in r.json()["detail"]


def test_an_answer_off_the_schema_is_502():
    r = client({"layout": "spiral", "nodes": [], "edges": [], "beats": []})[0].post("/v1/sketch", json=body())
    assert r.status_code == 502


@pytest.mark.parametrize("change", [
    {"about": ""}, {"about": "x" * 301}, {"beats": ["one"]}, {"beats": ["a"] * 7}, {"context": "x" * 6145},
    {"layout": "spiral"}])
def test_input_limits_are_422(change):
    assert client(CASES[0]["spec"])[0].post("/v1/sketch", json=body(**change)).status_code == 422


@pytest.mark.parametrize("image", ["not base64!", base64.b64encode(b"GIF89a").decode(),
                                   base64.b64encode(b"\xff\xd8" + b"0" * 2_000_000).decode()])
def test_a_bad_image_is_400(image):
    assert client(CASES[0]["spec"])[0].post("/v1/sketch", json=body(image=image)).status_code == 400

"""Providers: the JSON model behind locate, picked by keys. Fake models and fake clients; nothing calls a network."""
import asyncio
import base64
import io

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient
from PIL import Image

from orb_agent import ground, prompts
from orb_agent.providers import BadAnswer, Jpeg, ProviderError, Text, pick
from orb_agent.providers.google import GoogleJsonModel, parse_json


class FakeModel:
    name = "fake:model"

    def __init__(self, *answers):
        self.answers, self.calls = list(answers), []

    async def ask(self, parts, schema, *, max_tokens, temperature):
        self.calls.append((parts, schema, max_tokens, temperature))
        answer = self.answers.pop(0)
        if isinstance(answer, Exception):
            raise answer
        return answer


def frame() -> bytes:
    out = io.BytesIO()
    Image.new("RGB", (1000, 600), "white").save(out, "JPEG")
    return out.getvalue()


def locate_client(model):
    app = FastAPI()
    app.include_router(ground.router(*ground.locator(model)))
    return TestClient(app)


def post(c, strict=False):
    return c.post("/v1/ground", json={"image": base64.b64encode(frame()).decode(), "query": "the robot", "strict": strict})


def test_the_locator_sends_the_frame_and_the_locate_prompt_and_returns_boxes():
    m = FakeModel([{"found": True, "box_2d": [100, 100, 200, 300], "label": "robot", "confidence": 0.95}])
    r = post(locate_client(m))
    assert r.json()["boxes"] == [{"box": [100, 100, 200, 300], "label": "robot", "confidence": 0.95}]
    (parts, schema, _, temperature), = m.calls
    assert parts[0] == Jpeg(frame()) and parts[1] == Text(prompts.LOCATE.format(query="the robot"))
    assert schema["type"] == "array" and temperature == 0


def test_a_low_confidence_box_is_checked_on_its_crop_and_dropped_when_it_is_not_it():
    m = FakeModel([{"box_2d": [100, 100, 200, 300], "confidence": 0.5}], {"yes": False})
    assert post(locate_client(m)).json()["boxes"] == []
    parts, schema, *_ = m.calls[1]
    assert parts[1] == Text(prompts.CONFIRM.format(query="the robot")) and "yes" in schema["properties"]


def test_an_answer_that_is_not_json_is_no_box_and_a_failing_model_is_a_502():
    assert post(locate_client(FakeModel(BadAnswer("x")))).json()["boxes"] == []
    assert post(locate_client(FakeModel(RuntimeError("down")))).status_code == 502


def test_a_confirm_answer_that_is_not_json_does_not_keep_the_box():
    m = FakeModel([{"box_2d": [100, 100, 200, 300], "confidence": 0.5}], BadAnswer("x"))
    assert post(locate_client(m)).json()["boxes"] == []


def test_no_model_means_no_locator():
    assert ground.locator(None) is None


@pytest.mark.parametrize("env, expected", [
    ({}, None),
    ({"GOOGLE_API_KEY": " "}, None),
    ({"GOOGLE_API_KEY": "k"}, "google:gemini-3.5-flash-lite"),
    ({"GOOGLE_API_KEY": "k", "ORB_LOCATE_PROVIDER": "google", "ORB_GROUND_MODEL": "gemini-x"}, "google:gemini-x"),
    ({"GOOGLE_API_KEY": "k", "ORB_LOCATE_PROVIDER": "auto"}, "google:gemini-3.5-flash-lite"),
    ({"ORB_LOCATE_PROVIDER": "google"}, None),
])
def test_locate_provider_is_picked_by_the_keys_that_exist(env, expected, monkeypatch):
    monkeypatch.setattr("orb_agent.providers.google.GoogleJsonModel.__init__",
                        lambda self, model: setattr(self, "name", f"google:{model}"))
    chosen = pick("locate", env)
    assert (chosen.name if chosen else None) == expected


def test_sketch_has_its_own_provider_and_model_variables(monkeypatch):
    monkeypatch.setattr("orb_agent.providers.google.GoogleJsonModel.__init__",
                        lambda self, model: setattr(self, "name", f"google:{model}"))
    env = {"GOOGLE_API_KEY": "k", "ORB_SKETCH_MODEL": "gemini-s", "ORB_GROUND_MODEL": "gemini-g"}
    assert pick("sketch", env).name == "google:gemini-s" and pick("locate", env).name == "google:gemini-g"


def test_an_unknown_provider_name_is_an_error():
    with pytest.raises(ValueError, match="ORB_SKETCH_PROVIDER"):
        pick("sketch", {"ORB_SKETCH_PROVIDER": "nope", "GOOGLE_API_KEY": "k"})


def test_json_may_come_in_a_code_fence_and_anything_else_is_a_bad_answer():
    assert parse_json('```json\n{"yes": true}\n```') == {"yes": True}
    with pytest.raises(BadAnswer):
        parse_json("sorry")


class FakeClient:
    def __init__(self, text):
        self.calls = []
        self.aio = self
        self.models = self
        self.text = text

    async def generate_content(self, *, model, contents, config):
        self.calls.append((model, contents, config))

        class R:
            text = self.text
        return R


def test_the_google_adapter_asks_for_json_with_the_schema_and_no_thinking():
    client = FakeClient('{"yes": true}')
    model = GoogleJsonModel("gemini-x", client=client)
    schema = {"type": "object"}
    answer = asyncio.run(model.ask([Jpeg(b"\xff\xd8"), Text("hi")], schema, max_tokens=50, temperature=0))
    assert answer == {"yes": True} and model.name == "google:gemini-x"
    name, contents, config = client.calls[0]
    assert name == "gemini-x" and contents[1] == "hi"
    assert config.response_mime_type == "application/json" and config.response_json_schema == schema
    assert config.max_output_tokens == 50 and config.thinking_config.thinking_budget == 0


def test_a_model_that_refuses_a_zero_thinking_budget_is_asked_again_with_the_minimal_level():
    from google.genai import errors

    class Refusing(FakeClient):
        async def generate_content(self, *, model, contents, config):
            if config.thinking_config is not None and config.thinking_config.thinking_budget == 0:
                self.calls.append(config)
                raise errors.ClientError(400, {"error": {"message": "Request contains an invalid argument."}})
            return await super().generate_content(model=model, contents=contents, config=config)

    client = Refusing('{"yes": true}')
    model = GoogleJsonModel("gemini-x", client=client)
    assert asyncio.run(model.ask([Text("hi")], {"type": "object"}, max_tokens=50, temperature=0)) == {"yes": True}
    assert client.calls[-1][2].thinking_config.thinking_level.name == "MINIMAL" and model.thinking == 1


def test_the_capabilities_are_listed_with_their_chosen_model():
    from orb_agent.server import create_app
    from orb_core.agent import SessionStore
    import tempfile
    from orb_discussion.agent import DiscussionAgent
    from test_server import LOCAL, FakeLLM, ScriptedReader

    app = create_app(SessionStore({"discussion": DiscussionAgent(ScriptedReader([]), FakeLLM(), load_source=lambda u: {})}, save_dir=tempfile.mkdtemp()),
                     capabilities={"locate": "fake:model", "sketch": None})
    assert TestClient(app, base_url=LOCAL).get("/v1/models").json()["capabilities"] == {"locate": "fake:model", "sketch": None}


from orb_agent.providers import anthropic as claude  # noqa: E402


class FakeMessages:
    def __init__(self, text, stop_reason="end_turn", fail=None):
        self.calls, self.text, self.stop_reason, self.fail = [], text, stop_reason, fail
        self.messages = self

    async def create(self, **kw):
        self.calls.append(kw)
        if self.fail:
            raise self.fail

        class Block:
            type, text = "text", self.text

        class R:
            content, stop_reason = [Block], self.stop_reason
        return R


def test_the_claude_adapter_sends_the_frame_as_base64_jpeg_and_asks_for_the_schema():
    client = FakeMessages('{"yes": true}')
    model = claude.AnthropicJsonModel("claude-x", client=client)
    schema = {"type": "object", "properties": {"yes": {"type": "boolean"}}, "required": ["yes"]}
    answer = asyncio.run(model.ask([Jpeg(b"\xff\xd8"), Text("hi")], schema, max_tokens=50, temperature=0))
    assert answer == {"yes": True} and model.name == "anthropic:claude-x"
    kw, = client.calls
    image, text = kw["messages"][0]["content"]
    assert image["source"] == {"type": "base64", "media_type": "image/jpeg", "data": base64.b64encode(b"\xff\xd8").decode()}
    assert text == {"type": "text", "text": "hi"} and kw["model"] == "claude-x" and kw["max_tokens"] == 50
    sent = kw["extra_body"]["output_config"]["format"]
    assert sent["type"] == "json_schema" and sent["schema"]["additionalProperties"] is False


def test_a_list_answer_is_asked_inside_an_object_and_comes_back_as_the_list():
    client = FakeMessages('{"result": [{"box_2d": [1, 2, 3, 4]}]}')
    answer = asyncio.run(claude.AnthropicJsonModel("c", client=client).ask(
        [Text("x")], {"type": "array", "items": {"type": "object", "properties": {"n": {"type": "number", "minimum": 0}}}},
        max_tokens=9, temperature=0))
    assert answer == [{"box_2d": [1, 2, 3, 4]}]
    root = client.calls[0]["extra_body"]["output_config"]["format"]["schema"]
    assert root["required"] == ["result"] and root["properties"]["result"]["items"]["additionalProperties"] is False
    assert "minimum" not in root["properties"]["result"]["items"]["properties"]["n"]


def test_the_claude_adapter_turns_a_non_json_answer_into_a_bad_answer_and_a_failure_into_a_provider_error():
    with pytest.raises(BadAnswer):
        asyncio.run(claude.AnthropicJsonModel("c", client=FakeMessages("sorry", "refusal")).ask(
            [Text("x")], {"type": "object"}, max_tokens=9, temperature=0))
    with pytest.raises(ProviderError):
        asyncio.run(claude.AnthropicJsonModel("c", client=FakeMessages("", fail=RuntimeError("down"))).ask(
            [Text("x")], {"type": "object"}, max_tokens=9, temperature=0))


@pytest.mark.parametrize("env, sdk, provider, expected", [
    ({"ANTHROPIC_API_KEY": "k"}, True, "auto", "anthropic:claude-haiku-5-5"),
    ({"ANTHROPIC_API_KEY": "k"}, False, "auto", None),
    ({"ANTHROPIC_API_KEY": "k"}, True, "google", None),
    ({"GOOGLE_API_KEY": "g", "ANTHROPIC_API_KEY": "k"}, True, "auto", "google:gemini-3.5-flash-lite"),
    ({"GOOGLE_API_KEY": "g", "ANTHROPIC_API_KEY": "k"}, True, "anthropic", "anthropic:claude-haiku-5-5"),
    ({"GOOGLE_API_KEY": "g"}, True, "anthropic", None),
    ({"ANTHROPIC_API_KEY": "k", "ORB_GROUND_MODEL": "claude-y"}, True, "anthropic", "anthropic:claude-y"),
])
def test_claude_is_picked_when_asked_for_or_when_it_is_the_only_key_and_the_sdk_is_there(env, sdk, provider, expected, monkeypatch):
    monkeypatch.setattr("orb_agent.providers.anthropic.importlib.util.find_spec", lambda name: object() if sdk else None)
    monkeypatch.setattr("orb_agent.providers.google.GoogleJsonModel.__init__",
                        lambda self, model: setattr(self, "name", f"google:{model}"))
    monkeypatch.setattr("orb_agent.providers.anthropic.AnthropicJsonModel.__init__",
                        lambda self, model: setattr(self, "name", f"anthropic:{model}"))
    chosen = pick("locate", {**env, "ORB_LOCATE_PROVIDER": provider})
    assert (chosen.name if chosen else None) == expected

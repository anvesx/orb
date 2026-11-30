"""The screen tools (docs/design/mac-screen.md section 4, 5): each one is an RPC to the person's app; failures are
sentences for Gemini. No room connects."""
import asyncio
import json
from pathlib import Path
from typing import get_args

from livekit import rtc

from orb_voice import screen_tools
from orb_voice.screen_tools import ScreenTools

CONTRACT = json.loads((Path(__file__).parents[3] / "contracts" / "canvas-ops.json").read_text())


class Participant:
    def __init__(self, identity, kind):
        self.identity, self.kind = identity, kind


class Local:
    def __init__(self, answer='{"started": true}', error=None):  # the app always answers JSON
        self.calls, self.answer, self.error = [], answer, error

    async def perform_rpc(self, *, destination_identity, method, payload, response_timeout):
        self.calls.append((destination_identity, method, json.loads(payload), response_timeout))
        if self.error:
            raise self.error
        return self.answer


class Room:
    def __init__(self, local, people=True):
        self.local_participant = local
        agent = Participant("agent-1", rtc.ParticipantKind.PARTICIPANT_KIND_AGENT)
        app = Participant("mac-7", rtc.ParticipantKind.PARTICIPANT_KIND_STANDARD)
        self.remote_participants = {p.identity: p for p in ([agent, app] if people else [agent])}


class SlowLocal(Local):
    """An app that answers each RPC after `delay` seconds."""

    def __init__(self, delay, answer='{"found": true}'):
        super().__init__(answer=answer)
        self.delay, self.done = delay, []

    async def perform_rpc(self, **kw):
        out = await super().perform_rpc(**kw)
        await asyncio.sleep(self.delay)
        self.done.append(json.loads(kw["payload"])["op"])
        return out


def tool(tools, name):
    return next(t for t in tools.tools() if t.id == name)


def run(coro):
    """Runs a tool call, then the drawings it left running."""
    async def go():
        out = await coro
        others = [t for t in asyncio.all_tasks() if t is not asyncio.current_task()]
        if others:
            await asyncio.wait(others)
        return out

    return asyncio.run(go())


def test_the_tools_are_gemini_function_tools():
    tools = ScreenTools(Room(Local()), "s1")
    assert [t.id for t in tools.tools()] == ["read_screen", "mark", "explain", "revise", "erase", "undo"]


def test_read_screen_asks_the_app_and_returns_its_answer():
    local = Local(answer='{"app": "Preview"}')
    out = run(tool(ScreenTools(Room(local), "s1"), "read_screen")())
    assert out == '{"app": "Preview"}'
    assert local.calls == [("mac-7", screen_tools.READ, {}, screen_tools.TIMEOUT)]  # the app, never the agent


def test_every_tool_sends_the_op_of_the_shared_fixture():
    local = Local(answer='{"found": true}')
    tools = ScreenTools(Room(local), "s1")
    run(tool(tools, "mark")(target="2 Related Work", kind="text", style="box", note="section"))
    run(tool(tools, "mark")(target="the blue robot", kind="visual", style="circle"))
    run(tool(tools, "mark")(target="the Export button", kind="ui", style="underline", note="here"))
    run(tool(tools, "mark")(target="Price", kind="text", style="connect", to="Total", to_kind="text"))
    run(tool(tools, "explain")(about="how a read goes through the cache", title="Read path",
                               beats=["a request comes in", "the cache answers hits", "misses go to the database"],
                               layout="row"))
    run(tool(tools, "explain")(about="the whole order pipeline", title="Order pipeline",
                               beats=["the cart", "payment", "the warehouse", "delivery"], layout="row", size="full"))
    run(tool(tools, "revise")(id="c1", change="put a CDN before the cache"))
    run(tool(tools, "erase")(id="m2"))
    run(tool(tools, "erase")(id="all"))
    run(tool(tools, "undo")())
    sent = [c[2] for c in local.calls]
    assert {c[1] for c in local.calls} == {screen_tools.CANVAS}
    assert [{k: v for k, v in op.items() if k != "opId"} for op in sent] == \
        [{k: v for k, v in op.items() if k != "opId"} for op in CONTRACT["ops"]]
    assert len({op["opId"] for op in sent}) == len(sent)  # each op its own id: a retry draws once


def test_the_contract_fixture_has_the_shapes_the_tools_send():
    fields = {"v", "op", "opId", "target", "kind", "style", "to", "toKind", "note", "about", "title", "beats",
              "layout", "id", "change", "size"}
    for op in CONTRACT["ops"]:
        assert set(op) <= fields and op["v"] == 2
        if op["op"] == "mark":
            assert op["kind"] in get_args(screen_tools.Kind) and op["style"] in get_args(screen_tools.Style)
            assert ("to" in op) == (op["style"] == "connect")
            assert op.get("toKind", "text") in get_args(screen_tools.Kind)
    assert {op["op"] for op in CONTRACT["ops"]} == {"mark", "explain", "revise", "erase", "undo"}
    assert len(get_args(screen_tools.Style)) == 12


def test_a_drawing_answers_at_once_with_its_id_and_a_failure_is_told_later():
    told = []

    async def go(answer):
        local = SlowLocal(0.05, answer=answer)
        tools = ScreenTools(Room(local), "s1")
        tools.on_failure = lambda tool, out: told.append((tool, json.loads(out)))
        out = await tool(tools, "explain")(about="a read", title="Read", beats=["a request comes in", "the cache"])
        assert local.done == []  # the app has not answered yet
        await tools.drain()
        return out, local.calls[0][2]["opId"]

    out, op_id = run(go('{"started": true, "id": "x", "beats": 2}'))
    assert json.loads(out.output) == {"drawing": True, "id": op_id} and out.reply_required is True and told == []
    run(go('{"found": false, "why": "Nothing like it."}'))
    run(go('{"error": "Explanations need a model key in the agent service."}'))
    assert [t for t, _ in told] == ["explain", "explain"] and told[0][1]["why"] == "Nothing like it."


def test_a_drawing_asks_for_words_unless_orb_is_already_speaking():
    """A tool answer that wants no reply goes to Gemini as SILENT: a model that ended its turn on the call then never
    speaks (2026-11-29: 24 s of silence after `explain`). So a drawing wants a reply unless orb is talking now."""
    from types import SimpleNamespace as NS

    async def go(state, name, **args):
        tools = ScreenTools(Room(Local(answer='{"started": true}')), "s1", clock=NS(orb_state=state, tool=lambda *a: None))
        out = await tool(tools, name)(**args)
        await tools.drain()
        return out.reply_required

    card = {"about": "tea", "title": "Tea", "beats": ["boil", "steep"]}
    assert run(go("listening", "explain", **card)) is True
    assert run(go("thinking", "explain", **card)) is True
    assert run(go("speaking", "explain", **card)) is False
    assert run(go("thinking", "mark", target="Tea", kind="text")) is True
    assert run(go("thinking", "erase", id="last")) is False  # an edit needs no words


def test_a_big_or_full_screen_diagram_is_asked_for_by_size():
    async def go(**size):
        local = Local(answer='{"started": true}')
        tools = ScreenTools(Room(local), "s1")
        await tool(tools, "explain")(about="tea", title="Tea", beats=["boil", "steep"], **size)
        await tools.drain()
        return local.calls[0][2]

    assert "size" not in run(go())  # the app's default
    assert run(go(size="full"))["size"] == "full"


def test_explain_asks_for_natural_speech_not_the_beats_word_for_word():
    from orb_core.gemini import SCREEN_RULES
    doc = tool(ScreenTools(Room(Local()), "s1"), "explain").info.description
    assert "own natural sentences" in doc and "in those words" not in doc
    assert "in those words" not in SCREEN_RULES and "own words" in SCREEN_RULES


def test_drawings_reach_the_app_in_the_order_the_model_asked():
    local = SlowLocal(0.03)
    tools = ScreenTools(Room(local), "s1")

    async def go():
        await tool(tools, "mark")(target="Price", kind="text", style="box")
        await tool(tools, "erase")(id="last")
        await tools.drain()

    run(go())
    assert [c[2]["op"] for c in local.calls] == ["mark", "erase"] and local.done == ["mark", "erase"]


def test_each_tool_is_placed_on_the_turn_clock():
    seen = []
    clock = type("C", (), {"orb_state": "listening",
                           "tool": lambda self, name, started, ms, ok: seen.append((name, ok))})()
    run(tool(ScreenTools(Room(Local(answer='{"app": "Preview"}')), "s1", clock=clock), "read_screen")())
    async def drawn(tools, call):
        await call
        await tools.drain()

    tools = ScreenTools(Room(Local(answer='{"found": false, "why": "no"}')), "s1", clock=clock)
    run(drawn(tools, tool(tools, "mark")(target="Price", kind="text", style="box")))
    failing = ScreenTools(Room(Local(error=rtc.RpcError(rtc.RpcError.ErrorCode.RESPONSE_TIMEOUT, "t"))), "s1",
                          clock=clock)
    run(drawn(failing, tool(failing, "undo")()))
    assert seen == [("read_screen", True), ("mark", False), ("undo", False)]


def test_bad_arguments_are_a_sentence_and_send_nothing():
    local = Local(answer="{}")
    tools = ScreenTools(Room(local), "s1")
    for out in (run(tool(tools, "mark")(target="Price", kind="text", style="connect")),
                run(tool(tools, "explain")(about="a read", title="Read", beats=["only one"])),
                run(tool(tools, "explain")(about="a read", title="Read", beats=[f"beat {i}" for i in range(7)]))):
        assert json.loads(out)["error"]
    assert local.calls == []


def test_to_is_sent_only_for_connect():
    local = Local(answer="{}")
    run(tool(ScreenTools(Room(local), "s1"), "mark")(target="Price", kind="text", style="box", to="Total"))
    assert "to" not in local.calls[0][2] and "toKind" not in local.calls[0][2]


def test_no_app_in_the_room_is_a_sentence_not_an_error():
    local = Local()
    out = json.loads(run(tool(ScreenTools(Room(local, people=False), "s1"), "read_screen")()))
    assert out == {"error": screen_tools.NOT_SHARED} and local.calls == []


def test_rpc_failures_become_short_reasons():
    cases = [(rtc.RpcError(rtc.RpcError.ErrorCode.RESPONSE_TIMEOUT, "timeout"), "did not answer in time"),
             (rtc.RpcError(rtc.RpcError.ErrorCode.UNSUPPORTED_METHOD, "no"), "can't do that yet"),
             (rtc.RpcError(rtc.RpcError.ErrorCode.RESPONSE_PAYLOAD_TOO_LARGE, "big"), "too long"),
             (rtc.RpcError(rtc.RpcError.ErrorCode.APPLICATION_ERROR, "Screen Recording is off"), "Screen Recording")]
    for error, says in cases:
        out = json.loads(run(tool(ScreenTools(Room(Local(error=error)), "s1"), "read_screen")()))
        assert says in out["error"]


def test_each_answer_is_reported_to_the_bench():
    sent = []
    bench = type("B", (), {"send": lambda self, kind, **d: sent.append((kind, d["method"]))})()
    run(tool(ScreenTools(Room(Local(answer="{}")), "s1", bench), "read_screen")())
    assert sent == [("screen_tool", screen_tools.READ)]  # the method; the tool's name and outcome ride along


def test_screen_rules_name_the_tools_and_the_beat_discipline():
    from orb_core.gemini import SCREEN_RULES
    for word in ("explain", "revise", "erase", "undo", "in order", "mark"):
        assert word in SCREEN_RULES
    assert "clear_marks" not in SCREEN_RULES

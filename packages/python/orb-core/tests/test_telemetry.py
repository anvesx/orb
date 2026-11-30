import asyncio

from opentelemetry.sdk.trace import TracerProvider
from opentelemetry.sdk.trace.export import SimpleSpanProcessor
from opentelemetry.sdk.trace.export.in_memory_span_exporter import InMemorySpanExporter
from opentelemetry.trace import StatusCode

from orb_core import telemetry
from orb_core.agent import Event

TURN = [
    Event("read", {"claim": True}),
    Event("decision", {"persona": "rival", "debt": "D1", "kind": "option", "stage": "open", "note": "Argue for Redis."}),
    Event("token", "Redis "),
    Event("reply", {"text": "Redis is faster.", "timing": {"wait": 0.0, "read_human": 0.5, "llm_first_token": 0.1,
                                                          "llm_total": 0.3}}),
    Event("check", {"debt": "D1", "done": True}),
    Event("state", {"id": "s1"}),
]


async def _events(items):
    for ev in items:
        yield ev


def run(items, provider=None):
    async def go():
        return [ev async for ev in telemetry.traced(_events(items), "s1", "voice", "Use a cache?", provider)]
    return asyncio.run(go())


def memory():
    exporter = InMemorySpanExporter()
    provider = TracerProvider()
    provider.add_span_processor(SimpleSpanProcessor(exporter))
    return provider, exporter


def test_off_without_a_key(monkeypatch):
    monkeypatch.delenv(telemetry.KEY, raising=False)
    assert telemetry.start("orb-test") is None
    assert run(TURN) == TURN


def test_a_turn_is_one_span_with_the_read_and_the_llm_inside(monkeypatch):
    monkeypatch.setenv("ORB_LOG_TEXT", "1")
    provider, exporter = memory()
    assert run(TURN, provider) == TURN
    spans = {s.name: s for s in exporter.get_finished_spans()}
    assert set(spans) == {"orb.turn", "jev.read", "llm", "jev.read_ai"}
    turn = spans["orb.turn"]
    assert {spans[n].parent.span_id for n in ("jev.read", "llm", "jev.read_ai")} == {turn.context.span_id}
    assert abs((spans["jev.read"].end_time - spans["jev.read"].start_time) / 1e9 - 0.5) < 1e-6
    assert abs((spans["llm"].end_time - spans["llm"].start_time) / 1e9 - 0.3) < 1e-6
    a = turn.attributes
    assert (a["orb.session"], a["orb.channel"], a["orb.persona"], a["orb.debt"]) == ("s1", "voice", "rival", "D1")
    assert a["orb.timing.read_human"] == 0.5 and a["orb.check_done"] is True and a["orb.reply_chars"] == 16
    assert (a["orb.text"], a["orb.reply"], a["orb.note"]) == ("Use a cache?", "Redis is faster.", "Argue for Redis.")


def test_no_words_without_orb_log_text(monkeypatch):
    monkeypatch.setenv("ORB_LOG_TEXT", "0")
    provider, exporter = memory()
    run(TURN, provider)
    turn = next(s for s in exporter.get_finished_spans() if s.name == "orb.turn")
    assert not {"orb.text", "orb.reply", "orb.note"} & set(turn.attributes)
    assert turn.attributes["orb.persona"] == "rival"


def test_an_error_event_marks_the_turn(monkeypatch):
    for flag, description in (("1", "The LLM failed: down"), ("0", "error")):
        monkeypatch.setenv("ORB_LOG_TEXT", flag)
        provider, exporter = memory()
        run([Event("error", "The LLM failed: down")], provider)
        (turn,) = exporter.get_finished_spans()
        assert (turn.status.status_code, turn.status.description) == (StatusCode.ERROR, description)


def test_each_log_line_goes_once_and_the_logger_provider_stays_private(monkeypatch):
    import logging

    from opentelemetry._logs import get_logger_provider
    from opentelemetry.sdk._logs import LoggerProvider, LoggingHandler

    monkeypatch.setenv(telemetry.KEY, "test-key")
    monkeypatch.setenv("OTEL_EXPORTER_OTLP_ENDPOINT", "http://127.0.0.1:9")  # nothing listens: no data leaves
    monkeypatch.setattr(telemetry, "_providers", [])
    root, orb = logging.getLogger(), logging.getLogger("orb")
    before = (list(root.handlers), list(orb.handlers))
    try:
        assert telemetry.start("orb-test") is not None
        assert not isinstance(get_logger_provider(), LoggerProvider)  # LiveKit cannot adopt it
        (mine,) = [h for h in orb.handlers if isinstance(h, LoggingHandler)]
        (others,) = [h for h in root.handlers if isinstance(h, LoggingHandler)]
        record = lambda name: logging.LogRecord(name, logging.WARNING, "", 0, "x", None, None)
        assert others.level == logging.WARNING
        assert not others.filter(record("orb.voice")) and others.filter(record("livekit.agents"))
    finally:
        root.handlers[:], orb.handlers[:] = before
        for p in telemetry._providers:
            p.shutdown()


def test_orb_lines_skip_the_otel_handlers_on_the_root_logger_and_keep_the_console():
    import logging

    from opentelemetry.sdk._logs import LoggerProvider, LoggingHandler

    class Cloud(LoggingHandler):  # as LiveKit's handler for LiveKit Cloud
        pass

    class Buffer(logging.Handler):  # as LiveKit's buffer of the lines before the call, replayed to LiveKit Cloud
        __module__ = "livekit.agents.telemetry.traces"

    root, orb = logging.getLogger(), logging.getLogger("orb")
    console, cloud = logging.StreamHandler(), Cloud(logger_provider=LoggerProvider())
    before = (list(root.handlers), list(orb.handlers), orb.propagate)
    try:
        root.handlers[:] = [console, cloud, Buffer()]
        telemetry.keep_local()
        telemetry.keep_local()
        assert orb.handlers == before[1] + [console] and orb.propagate is False
    finally:
        root.handlers[:], orb.handlers[:], orb.propagate = before


def test_a_flush_waits_for_all_providers_at_once_and_never_past_its_budget(monkeypatch):
    """A call's process has 10 s to end before LiveKit kills it; three providers flushed one after another with 5 s
    each took up to 15 s when New Relic was slow, and every call's process was killed (2026-11-30)."""
    import time as clock

    class Slow:
        def __init__(self, s):
            self.s = s

        def force_flush(self, timeout_millis):
            clock.sleep(min(self.s, timeout_millis / 1000))

    monkeypatch.setattr(telemetry, "_providers", [Slow(0.3), Slow(0.3), Slow(0.3)])
    t0 = clock.perf_counter()
    telemetry.flush()
    assert clock.perf_counter() - t0 < 0.6  # at once, not 0.9 s one after another
    monkeypatch.setattr(telemetry, "_providers", [Slow(30), Slow(30)])
    t0 = clock.perf_counter()
    telemetry.flush(budget_s=0.2)
    assert clock.perf_counter() - t0 < 0.5

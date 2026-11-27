"""The turn clock (docs/design/voice-latency.md, LAT-1): one `turn timing` line per reply, timed from the moment the
person stopped speaking. Times are given, nothing sleeps."""
import logging

from orb_voice.turn_clock import TurnClock


class Bench:
    def __init__(self):
        self.sent = []

    def send(self, kind, **data):
        self.sent.append((kind, data))


def clock(silence=0.5):
    bench = Bench()
    return TurnClock("s1", bench, silence_s=silence), bench


def test_wait_is_from_the_end_of_speech_to_orbs_first_audio(caplog):
    c, bench = clock()
    c.person("speaking", 10.0)
    c.person("listening", 12.5)  # the VAD fires after its silence window: speech ended at 12.0
    c.heard(12.3)
    c.orb("thinking", 12.4)
    c.orb("speaking", 13.1)
    with caplog.at_level(logging.INFO, logger="orb.voice"):
        line = c.replied(interrupted=False, at=15.0)
    assert line["wait_ms"] == 1100 and line["heard_ms"] == 300 and line["speech_ms"] == 2000
    assert line["turn"] == 1 and line["interrupted"] is False and line["follow_up"] is False
    assert [r.getMessage() for r in caplog.records] == ["turn timing"] and caplog.records[0].wait_ms == 1100
    assert bench.sent == [("turn_timing", line)]


def test_tools_are_placed_on_the_turns_timeline():
    c, _ = clock(silence=0.0)
    c.person("speaking", 1.0)
    c.person("listening", 2.0)
    c.tool("read_screen", started=2.6, ms=790, ok=True)
    c.tool("mark", started=3.5, ms=640, ok=False)
    c.orb("speaking", 4.5)
    line = c.replied(interrupted=False, at=6.0)
    assert line["tools"] == "read_screen@600+790,mark@1500+640!"
    assert line["after_tool_ms"] == 360  # the last answer (4.14) to the first audio (4.5)
    assert line["wait_ms"] == 2500


def test_a_tool_still_running_when_orb_speaks_has_no_after_tool_time():
    c, _ = clock(silence=0.0)
    c.person("listening", 2.0)
    c.tool("explain", started=2.5, ms=3000, ok=True)
    c.orb("speaking", 3.0)
    assert c.replied(interrupted=False, at=4.0)["after_tool_ms"] is None


def test_speaking_again_before_the_reply_moves_the_end():
    c, _ = clock(silence=0.0)
    c.person("speaking", 1.0)
    c.person("listening", 2.0)
    c.person("speaking", 2.3)  # a pause mid-thought
    c.person("listening", 4.0)
    c.orb("speaking", 4.8)
    line = c.replied(interrupted=False, at=6.0)
    assert line["wait_ms"] == 800 and line["pauses"] == 1


def test_sound_while_orb_speaks_is_an_overlap_not_a_new_turn():
    c, _ = clock(silence=0.0)
    c.person("speaking", 1.0)
    c.person("listening", 2.0)
    c.orb("speaking", 3.0)
    c.person("speaking", 3.5)  # echo or a "Mhm"
    c.person("listening", 3.9)
    line = c.replied(interrupted=False, at=5.0)
    assert line["wait_ms"] == 1000 and line["overlaps"] == 1


def test_a_barge_in_ends_the_reply_and_starts_the_next_turn():
    c, _ = clock(silence=0.0)
    c.person("listening", 2.0)
    c.orb("speaking", 3.0)
    c.person("speaking", 3.5)
    c.orb("listening", 3.7)  # the model stopped for the person
    assert c.replied(interrupted=True, at=3.7)["interrupted"] is True
    c.person("listening", 5.0)
    c.orb("speaking", 5.9)
    line = c.replied(interrupted=False, at=7.0)
    assert line["turn"] == 2 and line["wait_ms"] == 900


def test_a_barge_in_that_stops_before_the_model_does_still_times_the_next_turn():
    c, _ = clock(silence=0.0)
    c.person("listening", 2.0)
    c.orb("speaking", 3.0)
    c.person("speaking", 3.5)
    c.person("listening", 4.0)  # the person is done before the model stops for them
    c.orb("listening", 4.2)
    c.replied(interrupted=True, at=4.2)
    c.orb("speaking", 5.0)
    line = c.replied(interrupted=False, at=6.0)
    assert line["follow_up"] is False and line["wait_ms"] == 1000


def test_a_tool_that_lands_after_the_reply_is_not_counted_in_the_next_turn(caplog):
    c, _ = clock(silence=0.0)
    c.person("listening", 2.0)
    c.orb("speaking", 2.5)
    c.replied(interrupted=False, at=4.0)
    with caplog.at_level(logging.INFO, logger="orb.voice"):
        c.tool("mark", started=2.4, ms=2000, ok=True)
    c.person("speaking", 5.0)
    c.person("listening", 6.0)
    c.heard(6.2)
    c.orb("speaking", 7.0)
    line = c.replied(interrupted=False, at=8.0)
    assert line["tools"] == "" and [r.getMessage() for r in caplog.records] == ["late tool"]


def test_a_transcript_after_the_reply_is_not_the_next_turns():
    c, _ = clock(silence=0.0)
    c.person("listening", 2.0)
    c.orb("speaking", 2.5)
    c.replied(interrupted=False, at=4.0)
    c.heard(4.1)  # Gemini sends the final transcript when its reply ends
    c.person("speaking", 5.0)
    c.person("listening", 6.0)
    c.orb("speaking", 7.0)
    assert c.replied(interrupted=False, at=8.0)["heard_ms"] is None


def test_a_second_reply_without_new_speech_is_a_follow_up():
    c, _ = clock(silence=0.0)
    c.person("listening", 2.0)
    c.orb("speaking", 3.0)
    c.replied(interrupted=False, at=4.0)
    c.orb("speaking", 6.0)  # the model speaks again: a tool's late answer
    line = c.replied(interrupted=False, at=7.0)
    assert line["follow_up"] is True and line["wait_ms"] is None


def test_tokens_are_the_last_responses_context_by_kind():
    c, _ = clock()
    c.usage({"type": "realtime_model_metrics", "input_tokens": 5000, "output_tokens": 40,
             "input_token_details": {"audio_tokens": 900, "image_tokens": 3800, "text_tokens": 300,
                                     "cached_tokens": 2000}})
    c.usage({"type": "realtime_model_metrics", "input_tokens": 5400, "output_tokens": 60,
             "input_token_details": {"audio_tokens": 1000, "image_tokens": 4000, "text_tokens": 400,
                                     "cached_tokens": 4800}})
    line = c.replied(interrupted=False, at=1.0)
    assert (line["in_tokens"], line["in_audio"], line["in_image"], line["in_text"], line["in_cached"]) == \
        (5400, 1000, 4000, 400, 4800)
    assert line["out_tokens"] == 100


def test_a_cascaded_llms_metrics_count_too():
    c, _ = clock()
    c.usage({"type": "llm_metrics", "prompt_tokens": 1200, "prompt_cached_tokens": 1000, "completion_tokens": 30})
    line = c.replied(interrupted=False, at=1.0)
    assert (line["in_tokens"], line["in_cached"], line["out_tokens"]) == (1200, 1000, 30)


def test_livekits_own_latency_is_kept_beside_ours():
    c, _ = clock()
    assert c.replied(interrupted=False, at=1.0, e2e_s=1.234)["lk_e2e_ms"] == 1234


def test_a_cascade_turn_logs_each_parts_time_and_its_drawings():
    """The voice core (voice-core.md section 7): the brain's first token, the mouth's first audio, the drawings."""
    c, _ = clock(silence=0.0)
    c.person("speaking", 1.0)
    c.person("listening", 2.0)
    c.usage({"type": "llm_metrics", "ttft": 0.81, "prompt_tokens": 3000, "prompt_cached_tokens": 2900,
             "completion_tokens": 40})
    c.spoke({"type": "tts_metrics", "ttfb": 0.77})
    c.spoke({"type": "tts_metrics", "ttfb": 0.5})  # the second line of the reply: not the first audio
    c.drew(ops=3, dropped=1)
    c.orb("speaking", 3.9)
    line = c.replied(interrupted=False, at=6.0)
    assert line["brain_ttft_ms"] == 810 and line["mouth_ttfb_ms"] == 770
    assert line["ops"] == 3 and line["ops_dropped"] == 1 and line["in_cached"] == 2900
    nxt = c.replied(interrupted=False, at=7.0)
    assert nxt["brain_ttft_ms"] is None and nxt["ops"] == 0

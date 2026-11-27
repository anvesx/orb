"""The script parser (docs/design/voice-core.md section 4): the brain's one stream becomes speech and canvas ops."""
import random
from typing import get_args

from orb_voice import script
from orb_voice.screen_tools import Kind, Style
from orb_voice.script import Script, words

MANGO = """Mango and apple are quite different.
<explain id="c1" title="Mango vs apple" layout="row">
mango: Mango | stone fruit
apple: Apple [ellipse, accent] | pome
mango -> apple: both sweet
</explain>
<beat show="mango"/>A mango is a stone fruit, with one big seed.
<beat show="apple, mango>apple"/>An apple is a pome: the seeds sit in a core.
<mark id="m1" kind="text" style="underline" target="seven grams of fibre"/>And look here, seven grams of fibre."""


def run(text: str, chunks: list[int] | None = None, reply: str = "r1"):
    s = Script(reply)
    speech, ops = "", []
    pieces = [text] if chunks is None else _cut(text, chunks)
    for piece in pieces:
        said, made = s.feed(piece)
        speech += said
        ops += made
    said, made = s.end()
    return speech + said, ops + made, s


def _cut(text, sizes):
    out, i = [], 0
    while i < len(text):
        n = sizes[len(out) % len(sizes)]
        out.append(text[i:i + n])
        i += n
    return out


def test_tags_leave_the_speech_and_become_ops():
    speech, ops, s = run(MANGO)
    assert speech == ("Mango and apple are quite different.\nA mango is a stone fruit, with one big seed.\n"
                      "An apple is a pome: the seeds sit in a core.\nAnd look here, seven grams of fibre.")
    assert [o["op"] for o in ops] == ["explain", "beat", "beat", "mark"]
    assert s.dropped == []


def test_any_chunking_gives_the_same_result():
    whole = run(MANGO)[:2]
    for seed in range(30):
        rng = random.Random(seed)
        sizes = [rng.randint(1, 9) for _ in range(7)]
        assert run(MANGO, sizes)[:2] == whole, sizes


def test_explain_carries_the_compact_spec_as_a_diagram_spec():
    explain = run(MANGO)[1][0]
    assert explain["opId"] == "c1" and explain["title"] == "Mango vs apple" and explain["layout"] == "row"
    assert explain["spec"] == {
        "layout": "row",
        "nodes": [{"id": "mango", "label": "Mango", "shape": "box", "tone": "plain", "detail": "stone fruit"},
                  {"id": "apple", "label": "Apple", "shape": "ellipse", "tone": "accent", "detail": "pome"}],
        "edges": [{"from": "mango", "to": "apple", "label": "both sweet"}],
        "beats": [],
    }


def test_each_op_says_its_reply_and_how_many_words_come_before_it():
    _, ops, _ = run(MANGO, reply="r7")
    assert all(o["reply"] == "r7" and o["v"] == 2 for o in ops)
    assert [o["atWord"] for o in ops] == [6, 6, 16, 27]
    assert words("Mango and apple are quite different.") == 6


def test_beats_point_at_the_last_card():
    beats = [o for o in run(MANGO)[1] if o["op"] == "beat"]
    assert [(b["id"], b["show"]) for b in beats] == [("c1", ["mango"]), ("c1", ["apple", "mango>apple"])]
    assert beats[0]["opId"] != beats[1]["opId"]


def test_mark_fields_match_the_tool():
    mark = run(MANGO)[1][-1]
    assert {k: mark[k] for k in ("opId", "target", "kind", "style", "note")} == {
        "opId": "m1", "target": "seven grams of fibre", "kind": "text", "style": "underline", "note": ""}
    connect = run('<mark id="m2" kind="ui" style="connect" target="Price" to="Total" to_kind="text"/>See.')[1][0]
    assert connect["to"] == "Total" and connect["toKind"] == "text"


def test_marks_take_only_the_tools_kinds_and_styles():
    for kind in get_args(Kind):
        for style in get_args(Style):
            extra = ' to="b"' if style == "connect" else ""
            assert run(f'<mark kind="{kind}" style="{style}" target="a"{extra}/>x')[1], (kind, style)
    speech, ops, s = run('<mark kind="text" style="glitter" target="a"/>Still said.')
    assert ops == [] and speech == "Still said." and len(s.dropped) == 1


def test_a_mark_without_an_id_gets_one_and_ids_stay_unique():
    _, ops, _ = run('<mark kind="text" target="a"/>One. <mark id="m1" kind="text" target="b"/>Two. '
                    '<mark id="m1" kind="text" target="c"/>Three.')
    ids = [o["opId"] for o in ops]
    assert len(set(ids)) == 3 and ids[1] == "m1"


def test_other_angle_brackets_are_speech():
    speech, ops, s = run("A Vec<String> holds text, and 3 < 4 is true. Use <b>bold</b> rarely.")
    assert speech == "A Vec<String> holds text, and 3 < 4 is true. Use <b>bold</b> rarely."
    assert ops == [] and s.dropped == []


def test_a_tag_between_words_keeps_them_apart():
    assert run('look<mark kind="text" target="x"/>here')[0] == "look here"


def test_erase_undo_revise():
    _, ops, _ = run('<erase id="m1"/>Gone. <undo/>Back. <revise id="c1">put a CDN before the cache</revise>Done.')
    assert [(o["op"], o.get("id"), o.get("change")) for o in ops] == [
        ("erase", "m1", None), ("undo", None, None), ("revise", "c1", "put a CDN before the cache")]


def test_broken_tags_are_dropped_and_speech_goes_on():
    cases = [
        '<explain id="c1" title="Empty"></explain>After.',          # no nodes
        '<beat show="x"/>After.',                                    # no card yet
        '<mark kind="text"/>After.',                                 # no target
        '<mark kind="text" style="connect" target="a"/>After.',     # connect without `to`
        '<erase/>After.',                                            # no id
        'After.<revise id="c1">put a CDN first',                     # revise never closed
        '<mark kind="text" target="unclosed After.',                 # never closed
    ]
    for text in cases:
        speech, ops, s = run(text)
        assert ops == [] and len(s.dropped) == 1, text
        assert "After." in speech or text.endswith("unclosed After."), text


def test_an_unclosed_explain_ends_at_its_cap_and_speech_resumes():
    body = "a: A\nb: B\n" + "c: C\n" * 600
    speech, ops, s = run(f'<explain id="c1" title="Big">{body}')
    assert len(s.dropped) == 1 and ops == []
    assert len(speech) < len(body)


def test_an_explain_without_its_closing_tag_ends_at_the_first_line_of_prose():
    speech, ops, s = run('<explain id="c1" title="T">\na: A\nb: B\nNow the prose starts.')
    assert speech == "Now the prose starts."
    assert [n["id"] for n in ops[0]["spec"]["nodes"]] == ["a", "b"] and s.dropped == []


def test_a_late_closing_tag_is_not_spoken():
    text = '<explain id="c1" title="T">\na: A\nb: B\nNow the prose.\n</explain>And more. Tags like </b> stay.'
    for sizes in (None, [1], [3, 5]):
        assert run(text, sizes)[0] == "Now the prose.\nAnd more. Tags like </b> stay.", sizes


def test_held_text_is_released_at_the_end():
    assert run("Is 3 <")[0] == "Is 3 <"
    assert run("trailing <ma")[0] == "trailing <ma"


def test_the_cap_on_a_tag_head():
    long = '<mark target="' + "x" * 600
    speech, ops, s = run(long + '"/>after')
    assert ops == [] and len(s.dropped) == 1


def test_words_counts_tokens_with_a_letter_or_digit():
    assert words("Hi - there, 42 apples!") == 4
    assert words("") == 0
    assert script.words("नमस्ते दुनिया") == 2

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
    assert [o["op"] for o in ops] == ["mark", "explain"]  # a card goes once its beats are known
    assert s.dropped == []


def test_any_chunking_gives_the_same_result():
    whole = run(MANGO)[:2]
    for seed in range(30):
        rng = random.Random(seed)
        sizes = [rng.randint(1, 9) for _ in range(7)]
        assert run(MANGO, sizes)[:2] == whole, sizes


def test_explain_carries_the_compact_spec_as_a_diagram_spec():
    explain = run(MANGO)[1][1]
    assert explain["opId"] == "c1" and explain["title"] == "Mango vs apple" and explain["layout"] == "row"
    assert explain["spec"] == {
        "layout": "row",
        "nodes": [{"id": "mango", "label": "Mango", "shape": "box", "tone": "plain", "detail": "stone fruit"},
                  {"id": "apple", "label": "Apple", "shape": "ellipse", "tone": "accent", "detail": "pome"}],
        "edges": [{"from": "mango", "to": "apple", "label": "both sweet"}],
        "beats": [{"reveals": ["mango"]}, {"reveals": ["apple", "mango>apple"]}],
    }


def test_a_card_without_a_layout_gets_one_the_app_knows():
    small = run('<explain id="c1" title="T">\na: A\nb: B\n</explain>x')[1][0]
    big = run('<explain id="c2" title="T">\n' + "".join(f"n{i}: N{i}\n" for i in range(6)) + '</explain>x')[1][0]
    assert (small["layout"], small["spec"]["layout"], big["spec"]["layout"]) == ("auto", "row", "grid")


def test_each_op_says_its_reply_and_how_many_words_come_before_it():
    _, ops, _ = run(MANGO, reply="r7")
    assert all(o["reply"] == "r7" and o["v"] == 2 for o in ops)
    assert [(o["op"], o["atWord"]) for o in ops] == [("mark", 27), ("explain", 6)]
    assert ops[1]["beatWords"] == [6, 16]
    assert words("Mango and apple are quite different.") == 6


def test_beats_go_with_the_last_card_and_a_new_card_sends_the_one_before():
    text = ('<explain id="c1" title="A">\na: A\nb: B\n</explain><beat show="a"/>One. '
            '<explain id="c2" title="B">\nc: C\nd: D\n</explain>Two. <beat show="c, d"/>Three.')
    ops = run(text)[1]
    assert [(o["opId"], [b["reveals"] for b in o["spec"]["beats"]], o["beatWords"]) for o in ops] == [
        ("c1", [["a"]], [0]), ("c2", [["c", "d"]], [2])]


def test_mark_fields_match_the_tool():
    mark = run(MANGO)[1][0]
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


def strip_ids(ops):
    return [{k: v for k, v in o.items() if k != "opId"} for o in ops]


def same_for_any_chunking(text):
    whole = run(text)
    for sizes in ([1], [7], [2, 9, 4]):
        cut = run(text, sizes)
        assert (cut[0], strip_ids(cut[1]), cut[2].dropped) == (whole[0], strip_ids(whole[1]), whole[2].dropped), sizes
    return whole


def test_an_over_long_revise_is_dropped_and_never_spoken():
    speech, ops, s = same_for_any_chunking('<revise id="a">' + "x" * 3000 + "</revise>tail")
    assert speech == "tail" and ops == [] and len(s.dropped) == 1


def test_an_over_long_explain_is_dropped_the_same_way_however_it_arrives():
    speech, ops, s = same_for_any_chunking("<explain>\n" + "a: b\n" * 700 + "</explain>tail")
    assert speech == "tail" and ops == [] and len(s.dropped) == 1


def test_an_explain_line_without_an_end_does_not_hold_speech_forever():
    s = Script("r1")
    s.feed('<explain id="c1" title="T">\na: A\nb: B\n' + "word " * 1000)
    assert len(s._buf) <= 2048
    speech, ops, s = same_for_any_chunking('<explain id="c1" title="T">\na: A\nb: B\n' + "word " * 1000)
    assert speech.startswith("word word") and ops[0]["op"] == "explain"


def test_one_over_long_line_in_an_explain_is_prose_however_it_arrives():
    speech, ops, s = same_for_any_chunking("<explain>\na: " + "x" * 3000 + "</explain>tail")
    assert speech == "a: " + "x" * 3000 + " tail" and ops == []


def test_a_long_tag_with_a_quoted_angle_bracket_ends_where_its_quote_ends():
    speech, ops, s = same_for_any_chunking('<mark target="' + "a" * 600 + '>b" />tail words here')
    assert speech == "tail words here" and ops == []


def test_a_tag_name_must_end_at_a_space_slash_or_angle_bracket():
    for text in ('<mark2 target="a"/>x', "<mark-up>x", "<explain_x>x", "<undone/>x"):
        speech, ops, s = run(text)
        assert speech == text and ops == [] and s.dropped == [], text


def test_crlf_after_a_tag_is_taken_with_it():
    assert run('Hi.\r\n<undo/>\r\nThere.')[0] == "Hi.\r\nThere."


def test_the_shared_contract_is_what_the_parser_makes():
    """contracts/canvas-ops.json "voice_core": the app decodes the same ops (CanvasContractTests)."""
    import json
    from pathlib import Path
    contract = json.loads((Path(__file__).parents[3] / "contracts" / "canvas-ops.json").read_text())
    ops = run(contract["voice_core_script"], reply="speech_a")[1]
    assert ops == [o for o in contract["voice_core"] if o["op"] not in ("play", "cut")]
